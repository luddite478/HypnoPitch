#import <CoreML/CoreML.h>
#import <Accelerate/Accelerate.h>
#import <TargetConditionals.h>
#include "ios_mic_dtln.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

namespace {
constexpr uint32_t kFft = 512, kHop = 128, kDelay = kFft - kHop;
using Frame = std::array<float, kFft>;
static MLModel *s_part1, *s_part2; // Only the recording worker uses these.
struct Transform {
    vDSP_DFT_Setup forward, inverse;
    explicit Transform(uint32_t size) {
        forward = vDSP_DFT_zop_CreateSetup(nullptr, size, vDSP_DFT_FORWARD);
        inverse = vDSP_DFT_zop_CreateSetup(nullptr, size, vDSP_DFT_INVERSE);
    }
    ~Transform() {
        if (forward) vDSP_DFT_DestroySetup(forward);
        if (inverse) vDSP_DFT_DestroySetup(inverse);
    }
    bool valid() const { return forward && inverse; }
};
int fail(NSString* message, char* error, size_t size) {
    snprintf(error, size, "%s", message.UTF8String ?: "DTLN echo cancellation failed.");
    return -1;
}
NSURL* model_url(NSString* name) {
#if !TARGET_OS_IPHONE
    if (const char* root = getenv("HP_MIC_DTLN_MODEL_DIR"))
        return [[NSURL fileURLWithPath:[NSString stringWithUTF8String:root]] URLByAppendingPathComponent:[name stringByAppendingString:@".mlmodelc"]];
#endif
    return [[NSBundle mainBundle] URLForResource:name withExtension:@"mlmodelc" subdirectory:@"NeuralMicModels"];
}
MLMultiArray* array(NSArray<NSNumber*>* shape, NSError** error) {
    MLMultiArray* value = [[MLMultiArray alloc] initWithShape:shape dataType:MLMultiArrayDataTypeFloat32 error:error];
    if (value) memset(value.dataPointer, 0, value.count * sizeof(float));
    return value;
}

// Whole-take GCC-PHAT, averaged across overlapping windows. Only the reference
// moves: speech keeps its original timeline. Reject weak correlation, support
// either sign, and bound the search to +/-250 ms. No model inference in here.
bool estimate_delay(const float* mic, const float* reference, uint32_t frames,
    uint32_t generation, bool (*cancelled)(uint32_t), int& delay, float& confidence) {
    delay = 0; confidence = 0;
    constexpr uint32_t n = 16384, window = 8192, step = 4096, bound = 4000;
    if (frames < 1024) return true;
    Transform transform(n);
    if (!transform.valid()) return false;
    std::vector<float> input(n), zero(n), mr(n), mi(n), rr(n), ri(n), sum_r(n), sum_i(n), corr(n), imag(n);
    float max_reference_rms = 0;
    for (uint32_t base = 0; base < frames; base += step) {
        const uint32_t count = std::min(window, frames - base);
        double power = 0;
        for (uint32_t i = 0; i < count; ++i) power += reference[base + i] * reference[base + i];
        max_reference_rms = std::max(max_reference_rms, (float)std::sqrt(power / count));
    }
    if (max_reference_rms < 1e-5f) return true;
    for (uint32_t base = 0; base < frames; base += step) {
        if (cancelled(generation)) return false;
        const uint32_t count = std::min(window, frames - base);
        if (count < 1024) break;
        double power = 0;
        for (uint32_t i = 0; i < count; ++i) power += reference[base + i] * reference[base + i];
        if (std::sqrt(power / count) < max_reference_rms * 0.1) continue;
        for (uint32_t i = 0; i < count; ++i)
            input[i] = reference[base + i] * (0.5f - 0.5f * cosf(2.f * 3.14159265358979323846f * i / (count - 1)));
        std::fill(input.begin() + count, input.end(), 0);
        vDSP_DFT_Execute(transform.forward, input.data(), zero.data(), rr.data(), ri.data());
        float max_magnitude = 0;
        for (uint32_t i = 0; i < n; ++i) max_magnitude = std::max(max_magnitude, hypotf(rr[i], ri[i]));
        for (uint32_t i = 0; i < count; ++i)
            input[i] = mic[base + i] * (0.5f - 0.5f * cosf(2.f * 3.14159265358979323846f * i / (count - 1)));
        vDSP_DFT_Execute(transform.forward, input.data(), zero.data(), mr.data(), mi.data());
        for (uint32_t i = 0; i < n; ++i) {
            const uint32_t bin = std::min(i, n - i);
            if (bin < 80 * n / 16000 || bin > 7500 * n / 16000 || hypotf(rr[i], ri[i]) < max_magnitude * 0.001f) continue;
            const float real = mr[i] * rr[i] + mi[i] * ri[i];
            const float imaginary = mi[i] * rr[i] - mr[i] * ri[i];
            const float magnitude = hypotf(real, imaginary) + 1e-12f;
            sum_r[i] += real / magnitude; sum_i[i] += imaginary / magnitude;
        }
    }
    vDSP_DFT_Execute(transform.inverse, sum_r.data(), sum_i.data(), corr.data(), imag.data());
    float peak = 0; double absolute_sum = 0;
    for (int lag = -(int)bound; lag <= (int)bound; ++lag) {
        const float value = fabsf(corr[lag < 0 ? n + lag : lag]);
        absolute_sum += value;
        if (value > peak) { peak = value; delay = lag; }
    }
    confidence = peak / (float)(absolute_sum / (2 * bound + 1) + 1e-12);
    if (confidence < 8) delay = 0;
    return true;
}
}

int mic_dtln_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), int* reference_delay, float* delay_confidence,
    char* error, size_t error_size) {
    @autoreleasepool {
        if (!frames || !mic || !reference || !output) return fail(@"Empty DTLN input.", error, error_size);
        if (cancelled(generation)) return -2;
        for (uint32_t i = 0; i < frames; ++i)
            if (!std::isfinite(mic[i]) || !std::isfinite(reference[i])) return fail(@"Nonfinite DTLN input.", error, error_size);
        NSError* failure = nil;
        if (!s_part1 || !s_part2) {
            MLModelConfiguration* config = [MLModelConfiguration new];
            config.computeUnits = MLComputeUnitsAll;
            NSURL* first = model_url(@"DTLN_AEC_512_Part1"), *second = model_url(@"DTLN_AEC_512_Part2");
            if (!first || !second) return fail(@"DTLN 512 model is missing from this build.", error, error_size);
            s_part1 = [MLModel modelWithContentsOfURL:first configuration:config error:&failure];
            s_part2 = s_part1 ? [MLModel modelWithContentsOfURL:second configuration:config error:&failure] : nil;
            if (!s_part1 || !s_part2) return fail(failure.localizedDescription, error, error_size);
        }
        int delay = 0; float confidence = 0;
        if (!estimate_delay(mic, reference, frames, generation, cancelled, delay, confidence))
            return cancelled(generation) ? -2 : fail(@"DTLN reference alignment failed.", error, error_size);
        if (reference_delay) *reference_delay = delay;
        if (delay_confidence) *delay_confidence = confidence;
        Transform transform(kFft);
        if (!transform.valid()) return fail(@"DTLN audio transform setup failed.", error, error_size);
        MLMultiArray *mm = array(@[@1, @1, @257], &failure), *rm = array(@[@1, @1, @257], &failure);
        MLMultiArray *estimated = array(@[@1, @1, @512], &failure), *rt = array(@[@1, @1, @512], &failure);
        MLMultiArray *state1 = array(@[@1, @2, @512, @2], &failure), *state2 = array(@[@1, @2, @512, @2], &failure);
        if (!mm || !rm || !estimated || !rt || !state1 || !state2) return fail(failure.localizedDescription, error, error_size);
        Frame mb{}, rb{}, overlap{}, zero{}, mr{}, mi{}, rr{}, ri{}, inverse_real{}, inverse_imag{};
        const uint32_t padded = ((frames + kDelay + kHop - 1) / kHop) * kHop;
        for (uint32_t base = 0; base < padded; base += kHop) {
            @autoreleasepool {
                if (cancelled(generation)) return -2;
                std::move(mb.begin() + kHop, mb.end(), mb.begin());
                std::move(rb.begin() + kHop, rb.end(), rb.begin());
                for (uint32_t i = 0; i < kHop; ++i) {
                    const int64_t j = (int64_t)base + i;
                    const int64_t ref_j = j - delay;
                    mb[i + kDelay] = j < frames ? mic[j] : 0;
                    rb[i + kDelay] = j < frames && ref_j >= 0 && ref_j < frames ? reference[ref_j] : 0;
                }
                vDSP_DFT_Execute(transform.forward, mb.data(), zero.data(), mr.data(), mi.data());
                vDSP_DFT_Execute(transform.forward, rb.data(), zero.data(), rr.data(), ri.data());
                float* mp = (float*)mm.dataPointer; float* rp = (float*)rm.dataPointer;
                for (uint32_t i = 0; i < 257; ++i) { mp[i] = hypotf(mr[i], mi[i]); rp[i] = hypotf(rr[i], ri[i]); }
                MLDictionaryFeatureProvider* p1 = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{
                    @"mic_magnitude": mm, @"lpb_magnitude": rm, @"states_in": state1
                } error:&failure];
                id<MLFeatureProvider> a = p1 ? [s_part1 predictionFromFeatures:p1 error:&failure] : nil;
                MLMultiArray* mask = [a featureValueForName:@"Identity"].multiArrayValue;
                state1 = [a featureValueForName:@"Identity_1"].multiArrayValue;
                if (!mask || mask.count != 257 || !state1 || state1.count != 2048)
                    return fail(failure.localizedDescription ?: @"DTLN part 1 returned an invalid tensor.", error, error_size);
                for (uint32_t i = 0; i < kFft; ++i) {
                    const float gain = mask[i <= 256 ? i : kFft - i].floatValue;
                    mr[i] *= gain; mi[i] *= gain;
                }
                vDSP_DFT_Execute(transform.inverse, mr.data(), mi.data(), inverse_real.data(), inverse_imag.data());
                float* ep = (float*)estimated.dataPointer; float* tp = (float*)rt.dataPointer;
                for (uint32_t i = 0; i < kFft; ++i) { ep[i] = inverse_real[i] / kFft; tp[i] = rb[i]; }
                MLDictionaryFeatureProvider* p2 = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{
                    @"estimated_frame": estimated, @"lpb_time": rt, @"states_in": state2
                } error:&failure];
                id<MLFeatureProvider> b = p2 ? [s_part2 predictionFromFeatures:p2 error:&failure] : nil;
                MLMultiArray* frame = [b featureValueForName:@"Identity"].multiArrayValue;
                state2 = [b featureValueForName:@"Identity_1"].multiArrayValue;
                if (!frame || frame.count != kFft || !state2 || state2.count != 2048)
                    return fail(failure.localizedDescription ?: @"DTLN part 2 returned an invalid tensor.", error, error_size);
                for (uint32_t i = 0; i < kFft; ++i) {
                    const float value = frame[i].floatValue;
                    if (!std::isfinite(value)) return fail(@"DTLN returned nonfinite audio.", error, error_size);
                    overlap[i] += value;
                }
                for (uint32_t i = 0; i < kHop; ++i) {
                    const uint32_t j = base + i;
                    if (!std::isfinite(overlap[i])) return fail(@"DTLN overlap buffer became nonfinite.", error, error_size);
                    if (j >= kDelay && j < frames + kDelay) output[j - kDelay] = overlap[i];
                }
                std::move(overlap.begin() + kHop, overlap.end(), overlap.begin());
                std::fill(overlap.begin() + kDelay, overlap.end(), 0);
                if (progress) progress((int)(100ull * (base + kHop) / padded));
            }
        }
        return cancelled(generation) ? -2 : 0;
    }
}
