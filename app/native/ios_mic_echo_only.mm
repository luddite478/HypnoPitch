#import <CoreML/CoreML.h>
#import <Accelerate/Accelerate.h>
#import <TargetConditionals.h>
#include "ios_mic_echo_only.h"
#include "third_party/localvqe_aec/LocalVQEAECFrontend.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>

// Matched 512/256 sqrt-Hann codec. Layout/scaling follows speech-swift's
// LocalVQEAECCodec (see third_party/localvqe_aec/NOTICE.md). Keep the complete
// adaptive frontend: the residual-mask model cannot process raw mic/reference.
namespace {
constexpr uint32_t kHop = 256, kFft = 512;
using Frame = std::array<float, kHop>;
using Spectrum = std::array<float, kFft>;
class Codec {
    vDSP_DFT_Setup forward_, inverse_;
    Spectrum window_, overlap_{};
    Frame mic_history_{}, echo_history_{};
public:
    explicit Codec(const float* window) {
        std::copy_n(window, kFft, window_.begin());
        forward_ = vDSP_DFT_zop_CreateSetup(nullptr, kFft, vDSP_DFT_FORWARD);
        inverse_ = vDSP_DFT_zop_CreateSetup(nullptr, kFft, vDSP_DFT_INVERSE);
    }
    ~Codec() {
        if (forward_) vDSP_DFT_DestroySetup(forward_);
        if (inverse_) vDSP_DFT_DestroySetup(inverse_);
    }
    bool valid() const { return forward_ && inverse_; }
    Spectrum analyze(const Frame& frame, bool echo) {
        auto& history = echo ? echo_history_ : mic_history_;
        Spectrum input{}, zero{}, real{}, imag{}, spectrum{};
        for (uint32_t i = 0; i < kHop; ++i) {
            input[i] = history[i] * window_[i];
            input[i + kHop] = frame[i] * window_[i + kHop];
        }
        history = frame;
        vDSP_DFT_Execute(forward_, input.data(), zero.data(), real.data(), imag.data());
        for (uint32_t i = 0; i < kHop; ++i) {
            spectrum[i] = real[i + 1];
            spectrum[i + kHop] = imag[i + 1];
        }
        return spectrum;
    }
    Frame synthesize(const Spectrum& spectrum) {
        Spectrum real{}, imag{}, inverse_real{}, inverse_imag{};
        for (uint32_t bin = 1; bin < kHop; ++bin) {
            real[bin] = spectrum[bin - 1];
            imag[bin] = spectrum[kHop + bin - 1];
            real[kFft - bin] = real[bin];
            imag[kFft - bin] = -imag[bin];
        }
        real[kHop] = 2.f * spectrum[kHop - 1];
        vDSP_DFT_Execute(inverse_, real.data(), imag.data(), inverse_real.data(), inverse_imag.data());
        for (uint32_t i = 0; i < kFft; ++i)
            overlap_[i] += inverse_real[i] * window_[i] / kFft;
        Frame out;
        std::copy_n(overlap_.begin(), kHop, out.begin());
        std::copy(overlap_.begin() + kHop, overlap_.end(), overlap_.begin());
        std::fill(overlap_.begin() + kHop, overlap_.end(), 0);
        return out;
    }
};
static MLModel* s_model; // Single recording worker owns/reuses this model.
int fail(NSString* message, char* error, size_t size) {
    snprintf(error, size, "%s", message.UTF8String ?: "Echo-only model failed.");
    return -1;
}
NSURL* resource(NSString* name, NSString* extension) {
    return [[NSBundle mainBundle] URLForResource:name withExtension:extension subdirectory:@"NeuralMicModels"];
}
}

int mic_echo_only_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), MicEchoOnlyDiagnostics* diagnostics,
    char* error, size_t error_size) {
    @autoreleasepool {
        if (!frames || !mic || !reference || !output)
            return fail(@"Empty echo-only input.", error, error_size);
        if (cancelled(generation)) return -2;
        if (@available(iOS 18.0, macOS 15.0, *)) {
            NSURL* weights_url = resource(@"localvqe14_frontend", @"f32");
            NSURL* model_url = resource(@"LocalVQEAECResidualMask", @"mlmodelc");
#if !TARGET_OS_IPHONE
            const char* directory = getenv("HP_MIC_ECHO_MODEL_DIR");
            if (directory) {
                NSURL* root = [NSURL fileURLWithPath:[NSString stringWithUTF8String:directory]];
                weights_url = [root URLByAppendingPathComponent:@"localvqe14_frontend.f32"];
                model_url = [root URLByAppendingPathComponent:@"LocalVQEAECResidualMask.mlmodelc"];
            }
#endif
            NSError* failure = nil;
            NSData* data = weights_url ? [NSData dataWithContentsOfURL:weights_url options:0 error:&failure] : nil;
            if (data.length != (2742 + kFft) * sizeof(float))
                return fail(@"Echo-only controller/window data missing or invalid.", error, error_size);
            const float* values = (const float*)data.bytes;
            for (size_t i = 0; i < data.length / sizeof(float); ++i)
                if (!std::isfinite(values[i])) return fail(@"Invalid echo-only weights.", error, error_size);
            if (!s_model) {
                if (!model_url) return fail(@"Echo-only model missing from this build.", error, error_size);
                MLModelConfiguration* config = [MLModelConfiguration new];
                config.computeUnits = MLComputeUnitsCPUOnly;
                s_model = [MLModel modelWithContentsOfURL:model_url configuration:config error:&failure];
                if (!s_model) return fail(failure.localizedDescription, error, error_size);
            }
            std::unique_ptr<localvqe_aec_daf, decltype(&localvqe_aec_daf_destroy)> frontend(
                localvqe_aec_daf_create(values, 2742), localvqe_aec_daf_destroy);
            if (!frontend) return fail(@"Could not initialize adaptive echo filter.", error, error_size);
            Codec codec(values + 2742);
            if (!codec.valid()) return fail(@"Could not initialize echo transforms.", error, error_size);
            for (uint32_t i = 0; i < frames; ++i)
                if (!std::isfinite(mic[i]) || !std::isfinite(reference[i]))
                    return fail(@"Nonfinite echo-only input.", error, error_size);
            localvqe_aec_daf_set_prealignment(frontend.get(), true);
            if (!localvqe_aec_daf_prime_delay(frontend.get(), mic, reference, frames))
                return fail(@"Echo delay estimation failed.", error, error_size);
            if (diagnostics) {
                diagnostics->delay_samples = localvqe_aec_daf_current_delay_samples(frontend.get());
                diagnostics->delay_confidence = localvqe_aec_daf_delay_confidence(frontend.get());
            }
            MLState* state = [s_model newState];
            MLMultiArray* m = [[MLMultiArray alloc] initWithShape:@[@1, @2, @1, @256] dataType:MLMultiArrayDataTypeFloat16 error:&failure];
            MLMultiArray* r = [[MLMultiArray alloc] initWithShape:@[@1, @2, @1, @256] dataType:MLMultiArrayDataTypeFloat16 error:&failure];
            if (!m || !r) return fail(failure.localizedDescription, error, error_size);
            MLDictionaryFeatureProvider* provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{
                @"mic_spectrum": [MLFeatureValue featureValueWithMultiArray:m],
                @"reference_spectrum": [MLFeatureValue featureValueWithMultiArray:r]
            } error:&failure];
            if (!provider) return fail(failure.localizedDescription, error, error_size);
            // One hop is codec latency. Drain that hop, then discard it; saved
            // sample i stays aligned with raw microphone sample i.
            const uint32_t padded = ((frames + kHop + kHop - 1) / kHop) * kHop;
            for (uint32_t base = 0; base < padded; base += kHop) {
                @autoreleasepool {
                    if (cancelled(generation)) return -2;
                    Frame mic_frame{}, ref_frame{}, residual{}, estimate{};
                    for (uint32_t i = 0; i < kHop && base + i < frames; ++i) {
                        mic_frame[i] = mic[base + i]; ref_frame[i] = reference[base + i];
                    }
                    if (!localvqe_aec_daf_process(frontend.get(), mic_frame.data(), ref_frame.data(), kHop, residual.data(), estimate.data()))
                        return fail(@"Adaptive echo processing failed.", error, error_size);
                    const auto ms = codec.analyze(residual, false), rs = codec.analyze(estimate, true);
                    auto* mp = (__fp16*)m.dataPointer; auto* rp = (__fp16*)r.dataPointer;
                    for (uint32_t i = 0; i < kFft; ++i) { mp[i] = (__fp16)ms[i]; rp[i] = (__fp16)rs[i]; }
                    id<MLFeatureProvider> prediction = [s_model predictionFromFeatures:provider usingState:state error:&failure];
                    MLMultiArray* enhanced = [prediction featureValueForName:@"enhanced_spectrum"].multiArrayValue;
                    if (!enhanced || enhanced.count != kFft) return fail(failure.localizedDescription ?: @"Invalid echo spectrum.", error, error_size);
                    Spectrum spectrum;
                    for (uint32_t i = 0; i < kFft; ++i) spectrum[i] = enhanced[i].floatValue;
                    const Frame out = codec.synthesize(spectrum);
                    for (uint32_t i = 0; i < kHop; ++i) {
                        if (!std::isfinite(out[i])) return fail(@"Nonfinite echo output.", error, error_size);
                        const uint32_t j = base + i;
                        if (j >= kHop && j < frames + kHop) output[j - kHop] = out[i];
                    }
                    if (progress) progress((int)(100ull * (base + kHop) / padded));
                }
            }
            return cancelled(generation) ? -2 : 0;
        } else return fail(@"Echo-only mic model requires iOS 18 or later.", error, error_size);
    }
}

int mic_echo_filter_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), MicEchoOnlyDiagnostics* diagnostics,
    char* error, size_t error_size) {
    @autoreleasepool {
        if (!frames || !mic || !reference || !output)
            return fail(@"Empty adaptive-filter input.", error, error_size);
        if (cancelled(generation)) return -2;
        for (uint32_t i = 0; i < frames; ++i) {
            if ((i % 4096) == 0 && cancelled(generation)) return -2;
            if (!std::isfinite(mic[i]) || !std::isfinite(reference[i]))
                return fail(@"Nonfinite adaptive-filter input.", error, error_size);
        }
        NSURL* url = resource(@"localvqe14_frontend", @"f32");
#if !TARGET_OS_IPHONE
        if (const char* directory = getenv("HP_MIC_ECHO_MODEL_DIR"))
            url = [[NSURL fileURLWithPath:[NSString stringWithUTF8String:directory]]
                URLByAppendingPathComponent:@"localvqe14_frontend.f32"];
#endif
        NSData* weights = url ? [NSData dataWithContentsOfURL:url] : nil;
        if (weights.length != (2742 + kFft) * sizeof(float))
            return fail(@"Adaptive-filter weights missing or invalid.", error, error_size);
        const float* values = (const float*)weights.bytes;
        for (uint32_t i = 0; i < 2742; ++i)
            if (!std::isfinite(values[i])) return fail(@"Invalid adaptive-filter weights.", error, error_size);
        std::unique_ptr<localvqe_aec_daf, decltype(&localvqe_aec_daf_destroy)> frontend(
            localvqe_aec_daf_create(values, 2742), localvqe_aec_daf_destroy);
        if (!frontend) return fail(@"Could not initialize adaptive filter.", error, error_size);
        localvqe_aec_daf_set_prealignment(frontend.get(), true);
        if (!localvqe_aec_daf_prime_delay(frontend.get(), mic, reference, frames))
            return fail(@"Adaptive-filter alignment failed.", error, error_size);
        if (cancelled(generation)) return -2;
        if (diagnostics) {
            diagnostics->delay_samples = localvqe_aec_daf_current_delay_samples(frontend.get());
            diagnostics->delay_confidence = localvqe_aec_daf_delay_confidence(frontend.get());
        }
        // The frontend returns the current block's residual directly. No STFT
        // synthesis, codec delay, mask, gate, or overlap drain is involved.
        for (uint32_t base = 0; base < frames; base += kHop) {
            if (cancelled(generation)) return -2;
            Frame m{}, r{}, residual{}, estimate{};
            const uint32_t count = std::min(kHop, frames - base);
            std::copy_n(mic + base, count, m.begin());
            std::copy_n(reference + base, count, r.begin());
            if (!localvqe_aec_daf_process(frontend.get(), m.data(), r.data(), kHop,
                    residual.data(), estimate.data()))
                return fail(@"Adaptive-filter processing failed.", error, error_size);
            for (uint32_t i = 0; i < count; ++i) {
                if (!std::isfinite(residual[i])) return fail(@"Nonfinite adaptive-filter output.", error, error_size);
                output[base + i] = residual[i];
            }
            if (progress) progress((int)(100ull * (base + count) / frames));
        }
        return cancelled(generation) ? -2 : 0;
    }
}
