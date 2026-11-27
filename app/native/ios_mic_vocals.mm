#include "mic_audio_buffer.h"
#import <CoreML/CoreML.h>
#import <Accelerate/Accelerate.h>
#import <TargetConditionals.h>
#include "ios_mic_vocals.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>

namespace {
constexpr uint32_t kFft = 6144, kHop = 1024, kBins = 3072, kTime = 256;
constexpr uint32_t kChunk = (kTime - 1) * kHop, kStride = 192 * kHop, kFade = kChunk - kStride;
static MLModel* s_model; // Serial recording worker owns the cached stateless model.
struct Transform {
    vDSP_DFT_Setup forward = vDSP_DFT_zop_CreateSetup(nullptr, kFft, vDSP_DFT_FORWARD);
    vDSP_DFT_Setup inverse = vDSP_DFT_zop_CreateSetup(nullptr, kFft, vDSP_DFT_INVERSE);
    ~Transform() {
        if (forward) vDSP_DFT_DestroySetup(forward);
        if (inverse) vDSP_DFT_DestroySetup(inverse);
    }
};
int fail(NSString* message, char* error, size_t size) {
    snprintf(error, size, "%s", message.UTF8String ?: "Vocal separation failed.");
    return -1;
}
bool wait_for_model(dispatch_semaphore_t ready, uint32_t generation, bool (*cancelled)(uint32_t)) {
    while (dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC)) != 0)
        if (cancelled(generation)) return false;
    return !cancelled(generation);
}
int reflected(int index) {
    if (index < 0) return -index;
    if (index >= (int)kChunk) return 2 * (int)kChunk - 2 - index;
    return index;
}
}

int mic_vocals_process(const float* mic, uint32_t frames, float* output,
    uint32_t generation, bool (*cancelled)(uint32_t), void (*progress)(int),
    char* error, size_t error_size) {
    @autoreleasepool {
        if (!frames || !mic || !output) return fail(@"Empty vocal-separation input.", error, error_size);
        if (cancelled(generation)) return -2;
        for (uint32_t i = 0; i < frames; ++i)
            if (!std::isfinite(mic[i])) return fail(@"Nonfinite vocal-separation input.", error, error_size);
        if (@available(iOS 17.0, macOS 14.0, *)) {
            if (!s_model) {
                NSURL* url = [[NSBundle mainBundle] URLForResource:@"UVR-MDX-NET-Voc_FT" withExtension:@"mlmodelc" subdirectory:@"NeuralMicModels"];
#if !TARGET_OS_IPHONE
                if (const char* directory = getenv("HP_MIC_VOCAL_MODEL_DIR"))
                    url = [[NSURL fileURLWithPath:[NSString stringWithUTF8String:directory]] URLByAppendingPathComponent:@"UVR-MDX-NET-Voc_FT.mlmodelc"];
#endif
                if (!url) return fail(@"Vocal separator model is missing from this build.", error, error_size);
                MLModelConfiguration* config = [MLModelConfiguration new];
                config.computeUnits = MLComputeUnitsCPUAndGPU;
                dispatch_semaphore_t ready = dispatch_semaphore_create(0);
                __block MLModel* loaded; __block NSError* load_error;
                [MLModel loadContentsOfURL:url configuration:config completionHandler:^(MLModel* model, NSError* problem) {
                    loaded = model; load_error = problem; dispatch_semaphore_signal(ready);
                }];
                if (!wait_for_model(ready, generation, cancelled)) return -2;
                if (!loaded) return fail(load_error.localizedDescription, error, error_size);
                s_model = loaded;
            }
            Transform fft;
            if (!fft.forward || !fft.inverse) return fail(@"Vocal separator transform setup failed.", error, error_size);
            std::vector<float> window(kFft), input(kFft), zero(kFft), real(kFft), imag(kFft), inverse_real(kFft), inverse_imag(kFft);
            for (uint32_t i = 0; i < kFft; ++i)
                window[i] = 0.5f - 0.5f * cosf(2.f * 3.14159265358979323846f * i / kFft);
            MicAudioBuffer weights(frames, 0);
            std::fill_n(output, frames, 0);
            const uint32_t chunks = frames <= kChunk ? 1 : 1 + (frames - kChunk + kStride - 1) / kStride;
            uint32_t completed = 0;
            for (uint32_t base = 0; base < frames; base += kStride) {
                @autoreleasepool {
                    if (cancelled(generation)) return -2;
                    NSError* problem = nil;
                    MLMultiArray* tensor = [[MLMultiArray alloc] initWithShape:@[@1, @4, @3072, @256] dataType:MLMultiArrayDataTypeFloat16 error:&problem];
                    if (!tensor) return fail(problem.localizedDescription, error, error_size);
                    auto* packed = (__fp16*)tensor.dataPointer;
                    // Periodic-Hann STFT, center=True/reflect, no normalization.
                    // Duplicate mono to stereo; plane order is Lre,Lim,Rre,Rim.
                    for (uint32_t t = 0; t < kTime; ++t) {
                        if (cancelled(generation)) return -2;
                        for (uint32_t i = 0; i < kFft; ++i) {
                            const uint32_t j = base + reflected((int)(t * kHop + i) - (int)kFft / 2);
                            input[i] = (j < frames ? mic[j] : 0) * window[i];
                        }
                        vDSP_DFT_Execute(fft.forward, input.data(), zero.data(), real.data(), imag.data());
                        for (uint32_t f = 0; f < kBins; ++f) {
                            const uint32_t j = f * kTime + t;
                            if (!std::isfinite(real[f]) || !std::isfinite(imag[f]) || fabsf(real[f]) > 65000 || fabsf(imag[f]) > 65000)
                                return fail(@"Vocal separator spectrum exceeds fp16 range.", error, error_size);
                            packed[j] = packed[2 * kBins * kTime + j] = (__fp16)real[f];
                            packed[kBins * kTime + j] = packed[3 * kBins * kTime + j] = (__fp16)imag[f];
                        }
                    }
                    MLDictionaryFeatureProvider* provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"input": tensor} error:&problem];
                    if (!provider) return fail(problem.localizedDescription, error, error_size);
                    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
                    __block id<MLFeatureProvider> prediction; __block NSError* prediction_error;
                    [s_model predictionFromFeatures:provider completionHandler:^(id<MLFeatureProvider> result, NSError* failure) {
                        // Keep the provider/tensor alive if cancellation detaches
                        // this stateless prediction. The callback touches no take
                        // buffers, progress, or global model/capture state.
                        (void)[provider featureValueForName:@"input"];
                        prediction = result; prediction_error = failure; dispatch_semaphore_signal(ready);
                    }];
                    if (!wait_for_model(ready, generation, cancelled)) return -2;
                    MLMultiArray* stem = [prediction featureValueForName:@"output"].multiArrayValue;
                    if (!stem || ![stem.shape isEqual:@[@1, @4, @3072, @256]] ||
                        (stem.dataType != MLMultiArrayDataTypeFloat16 && stem.dataType != MLMultiArrayDataTypeFloat32))
                        return fail(prediction_error.localizedDescription ?: @"Invalid vocal-separator output.", error, error_size);
                    const auto strides = stem.strides;
                    auto sample = [&](uint32_t plane, uint32_t f, uint32_t t) {
                        const size_t j = plane * strides[1].unsignedLongLongValue + f * strides[2].unsignedLongLongValue + t * strides[3].unsignedLongLongValue;
                        return stem.dataType == MLMultiArrayDataTypeFloat16 ? (float)((__fp16*)stem.dataPointer)[j] : ((float*)stem.dataPointer)[j];
                    };
                    std::vector<float> wave(kChunk + kFft, 0), norm(wave.size(), 0);
                    for (uint32_t t = 0; t < kTime; ++t) {
                        if (cancelled(generation)) return -2;
                        std::fill(real.begin(), real.end(), 0); std::fill(imag.begin(), imag.end(), 0);
                        for (uint32_t f = 0; f < kBins; ++f) {
                            const float re = 0.5f * (sample(0, f, t) + sample(2, f, t));
                            const float im = 0.5f * (sample(1, f, t) + sample(3, f, t));
                            if (!std::isfinite(re) || !std::isfinite(im)) return fail(@"Nonfinite vocal stem.", error, error_size);
                            real[f] = re; imag[f] = f ? im : 0;
                            if (f) { real[kFft - f] = re; imag[kFft - f] = -im; }
                        }
                        vDSP_DFT_Execute(fft.inverse, real.data(), imag.data(), inverse_real.data(), inverse_imag.data());
                        for (uint32_t i = 0; i < kFft; ++i) {
                            wave[t * kHop + i] += inverse_real[i] * window[i] / kFft;
                            norm[t * kHop + i] += window[i] * window[i];
                        }
                    }
                    const uint32_t valid = std::min(kChunk, frames - base);
                    for (uint32_t i = 0; i < valid; ++i) {
                        float weight = 1;
                        if (base && i < kFade) weight = (float)(i + 1) / kFade;
                        if (base + kChunk < frames && i >= kChunk - kFade) weight = std::min(weight, (float)(kChunk - i) / kFade);
                        const uint32_t j = i + kFft / 2;
                        output[base + i] += wave[j] / std::max(norm[j], 1e-9f) * weight;
                        weights[base + i] += weight;
                    }
                    if (progress) progress((int)(100ull * ++completed / chunks));
                    if (base + kChunk >= frames) break;
                }
            }
            for (uint32_t i = 0; i < frames; ++i) {
                output[i] /= std::max(weights[i], 1e-9f);
                if (!std::isfinite(output[i])) return fail(@"Invalid reconstructed vocal audio.", error, error_size);
            }
            return cancelled(generation) ? -2 : 0;
        } else return fail(@"Vocal-separation test requires iOS 17 or later.", error, error_size);
    }
}
