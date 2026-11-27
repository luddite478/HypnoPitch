#include "mic_audio_buffer.h"
// NKF-AEC architecture: Tencent (BSD-3-Clause), see NeuralMicModels/NKF-LICENSE.
// HypnoPitch: native STFT/adaptation and real-valued Core ML gain-network host.
#import <CoreML/CoreML.h>
#import <Accelerate/Accelerate.h>
#import <TargetConditionals.h>
#include "ios_mic_nkf.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

namespace {
constexpr uint32_t N = 1024, Hop = 256, Bins = 513, L = 4;
constexpr float InputScale = .1f;
using Complex = std::complex<float>;
static MLModel* model; // Serial recording worker only; no per-take state cached.

int fail(NSString* message, char* error, size_t size) {
    snprintf(error, size, "%s", message.UTF8String ?: "NKF processing failed.");
    return -1;
}
struct FFT {
    vDSP_DFT_Setup forward = vDSP_DFT_zop_CreateSetup(nullptr, N, vDSP_DFT_FORWARD);
    vDSP_DFT_Setup inverse = vDSP_DFT_zop_CreateSetup(nullptr, N, vDSP_DFT_INVERSE);
    ~FFT() { if (forward) vDSP_DFT_DestroySetup(forward); if (inverse) vDSP_DFT_DestroySetup(inverse); }
};
struct DoubleFFT {
    vDSP_DFT_SetupD forward, inverse;
    explicit DoubleFFT(uint32_t n) :
        forward(vDSP_DFT_zop_CreateSetupD(nullptr, n, vDSP_DFT_FORWARD)),
        inverse(vDSP_DFT_zop_CreateSetupD(nullptr, n, vDSP_DFT_INVERSE)) {}
    ~DoubleFFT() { if (forward) vDSP_DFT_DestroySetupD(forward); if (inverse) vDSP_DFT_DestroySetupD(inverse); }
};

bool estimate_delay(const float* mic, const float* ref, uint32_t frames,
    uint32_t generation, bool (*cancelled)(uint32_t), int& delay, float& confidence) {
    delay = 0; confidence = 0;
    // Alignment analysis is bounded; recurrent processing still covers the entire take.
    frames = std::min<uint32_t>(frames, 31 * 16000);
    uint32_t count = 1;
    while (count < frames * 2) count *= 2;
    DoubleFFT fft(count);
    if (!fft.forward || !fft.inverse || cancelled(generation)) return false;
    std::vector<double> input(count), zero(count), rr(count), ri(count), mr(count), mi(count);
    for (uint32_t i = 0; i < frames; ++i) input[i] = ref[i];
    vDSP_DFT_ExecuteD(fft.forward, input.data(), zero.data(), rr.data(), ri.data());
    if (cancelled(generation)) return false;
    for (uint32_t i = 0; i < frames; ++i) input[i] = mic[i];
    vDSP_DFT_ExecuteD(fft.forward, input.data(), zero.data(), mr.data(), mi.data());
    for (uint32_t i = 0; i < count; ++i) {
        if ((i % 4096) == 0 && cancelled(generation)) return false;
        const double real = mr[i] * rr[i] + mi[i] * ri[i];
        const double imag = mi[i] * rr[i] - mr[i] * ri[i];
        const double magnitude = std::hypot(real, imag) + 1e-15;
        rr[i] = real / magnitude; ri[i] = imag / magnitude;
    }
    vDSP_DFT_ExecuteD(fft.inverse, rr.data(), ri.data(), mr.data(), mi.data());
    const int bound = std::min<int>(4000, count / 2);
    double peak = -1, sum = 0;
    int lag = 0;
    for (int i = -bound; i <= bound; ++i) {
        const double value = std::abs(mr[i < 0 ? count + i : i]);
        sum += value;
        if (value > peak) { peak = value; lag = i; }
    }
    // Upstream nonnegative shift with a 1 ms allowance. Power-of-two FFT
    // padding differs from Python's arbitrary-length GCC grid, not its timing.
    delay = std::max(0, lag - 16);
    confidence = (float)(peak / (sum / (2 * bound + 1) + 1e-12));
    return !cancelled(generation);
}

MLMultiArray* zeros(uint32_t columns, NSError** error) {
    MLMultiArray* a = [[MLMultiArray alloc] initWithShape:@[@(Bins), @(columns)]
        dataType:MLMultiArrayDataTypeFloat32 error:error];
    if (a) memset(a.dataPointer, 0, a.count * sizeof(float));
    return a;
}
struct Matrix {
    float* data = nullptr;
    size_t row = 0, column = 0;
    Matrix(MLMultiArray* a, uint32_t columns) {
        if (a && a.dataType == MLMultiArrayDataTypeFloat32 && a.shape.count == 2 &&
            a.shape[0].unsignedIntValue == Bins && a.shape[1].unsignedIntValue == columns) {
            data = (float*)a.dataPointer; row = a.strides[0].unsignedLongValue;
            column = a.strides[1].unsignedLongValue;
        }
    }
    float& at(uint32_t r, uint32_t c) { return data[r * row + c * column]; }
};
int64_t reflect(int64_t index, uint32_t frames) {
    const int64_t period = 2 * ((int64_t)frames - 1);
    index %= period;
    if (index < 0) index += period;
    return index < frames ? index : period - index;
}
}

int mic_nkf_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), int* reference_delay, float* delay_confidence,
    char* error, size_t error_size) {
    @autoreleasepool {
        if (!mic || !reference || !output || frames < N)
            return fail(@"Invalid NKF capture length.", error, error_size);
        if (cancelled(generation)) return -2;
        for (uint32_t i = 0; i < frames; ++i) {
            if ((i % 4096) == 0 && cancelled(generation)) return -2;
            if (!std::isfinite(mic[i]) || !std::isfinite(reference[i]))
                return fail(@"Nonfinite NKF input.", error, error_size);
        }
        int delay = 0; float confidence = 0;
        if (!estimate_delay(mic, reference, frames, generation, cancelled, delay, confidence))
            return cancelled(generation) ? -2 : fail(@"NKF alignment failed.", error, error_size);
        if (reference_delay) *reference_delay = delay;
        if (delay_confidence) *delay_confidence = confidence;
        NSError* problem = nil;
        if (!model) {
            NSURL* url = [[NSBundle mainBundle] URLForResource:@"NKFGain" withExtension:@"mlmodelc" subdirectory:@"NeuralMicModels"];
#if !TARGET_OS_IPHONE
            if (const char* root = getenv("HP_MIC_NKF_MODEL_DIR"))
                url = [[NSURL fileURLWithPath:[NSString stringWithUTF8String:root]] URLByAppendingPathComponent:@"NKFGain.mlmodelc"];
#endif
            if (!url) return fail(@"NKF model is missing from this build.", error, error_size);
            MLModelConfiguration* config = [MLModelConfiguration new];
            config.computeUnits = MLComputeUnitsCPUOnly;
            model = [MLModel modelWithContentsOfURL:url configuration:config error:&problem];
            if (!model) return fail(problem.localizedDescription, error, error_size);
        }
        if (cancelled(generation)) return -2;
        MLMultiArray* feature_real = zeros(9, &problem), *feature_imag = zeros(9, &problem);
        NSMutableArray<MLMultiArray*>* states = [NSMutableArray new];
        for (int i = 0; i < 4; ++i) {
            MLMultiArray* a = zeros(18, &problem);
            if (!a) return fail(problem.localizedDescription, error, error_size);
            [states addObject:a];
        }
        Matrix fr(feature_real, 9), fi(feature_imag, 9);
        if (!fr.data || !fi.data) return fail(@"Could not allocate NKF features.", error, error_size);
        FFT fft;
        if (!fft.forward || !fft.inverse) return fail(@"Could not create NKF transforms.", error, error_size);
        const uint32_t padded = ((frames + Hop - 1) / Hop) * Hop;
        const uint32_t steps = padded / Hop + 1;
        MicAudioBuffer sum(padded + N), weights(sum.size());
        std::array<float, N> window, input, zero{}, xr, xi, yr, yi, sr, si;
        std::array<std::array<Complex, Bins>, L> history{};
        std::array<std::array<Complex, L>, Bins> coefficients{}, delta{};
        for (uint32_t k = 0; k < N; ++k)
            window[k] = .5f - .5f * cosf(2.f * 3.14159265358979323846f * k / N);
        for (uint32_t t = 0; t < steps; ++t) {
            @autoreleasepool {
                if (cancelled(generation)) return -2;
                for (uint32_t k = 0; k < N; ++k) {
                    const int64_t source = reflect((int64_t)t * Hop + k - N / 2, padded);
                    const int64_t ref_source = source - delay;
                    input[k] = source < frames && ref_source >= 0
                        ? reference[ref_source] * InputScale * window[k] : 0.f;
                }
                vDSP_DFT_Execute(fft.forward, input.data(), zero.data(), xr.data(), xi.data());
                for (uint32_t k = 0; k < N; ++k) {
                    const int64_t source = reflect((int64_t)t * Hop + k - N / 2, padded);
                    input[k] = source < frames ? mic[source] * InputScale * window[k] : 0.f;
                }
                vDSP_DFT_Execute(fft.forward, input.data(), zero.data(), yr.data(), yi.data());
                for (uint32_t f = 0; f < Bins; ++f) history[t % L][f] = {xr[f], xi[f]};
                std::array<std::array<Complex, L>, Bins> xt{};
                std::array<Complex, Bins> residual{};
                double mean = 0;
                for (uint32_t f = 0; f < Bins; ++f) {
                    Complex echo = 0;
                    for (uint32_t k = 0; k < L; ++k) {
                        const int64_t frame = (int64_t)t - L + 1 + k;
                        xt[f][k] = frame >= 0 ? history[frame % L][f] : Complex{};
                        echo += xt[f][k] * coefficients[f][k];
                        mean += std::abs(xt[f][k]);
                    }
                    residual[f] = Complex(yr[f], yi[f]) - echo;
                    for (uint32_t k = 0; k < 9; ++k) {
                        const Complex value = k < L ? xt[f][k] : k == L ? residual[f] : delta[f][k - L - 1];
                        fr.at(f, k) = value.real(); fi.at(f, k) = value.imag();
                    }
                }
                std::array<Complex, Bins> echo{};
                if (mean / (Bins * L) >= 1e-5) {
                    NSDictionary* values = @{@"feature_real": feature_real, @"feature_imag": feature_imag,
                        @"state_rr": states[0], @"state_ir": states[1], @"state_ri": states[2], @"state_ii": states[3]};
                    MLDictionaryFeatureProvider* provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:values error:&problem];
                    id<MLFeatureProvider> prediction = provider ? [model predictionFromFeatures:provider error:&problem] : nil;
                    if (!prediction) return fail(problem.localizedDescription, error, error_size);
                    Matrix gr([prediction featureValueForName:@"gain_real"].multiArrayValue, L);
                    Matrix gi([prediction featureValueForName:@"gain_imag"].multiArrayValue, L);
                    if (!gr.data || !gi.data) return fail(@"NKF model output shape mismatch.", error, error_size);
                    NSArray<NSString*>* names = @[@"next_rr", @"next_ir", @"next_ri", @"next_ii"];
                    for (int k = 0; k < 4; ++k) {
                        MLMultiArray* a = [prediction featureValueForName:names[k]].multiArrayValue;
                        if (!Matrix(a, 18).data) return fail(@"NKF state shape mismatch.", error, error_size);
                        states[k] = a;
                    }
                    for (uint32_t f = 0; f < Bins; ++f) {
                        for (uint32_t k = 0; k < L; ++k) {
                            delta[f][k] = Complex(gr.at(f, k), gi.at(f, k)) * residual[f];
                            coefficients[f][k] += delta[f][k];
                            echo[f] += xt[f][k] * coefficients[f][k];
                        }
                    }
                }
                for (uint32_t f = 0; f < Bins; ++f) {
                    const Complex result = Complex(yr[f], yi[f]) - echo[f];
                    if (!std::isfinite(result.real()) || !std::isfinite(result.imag()) || std::abs(result) > 1e8)
                        return fail(@"NKF became unstable. Try another cleanup mode.", error, error_size);
                    sr[f] = result.real(); si[f] = (f == 0 || f == N / 2) ? 0.f : result.imag();
                }
                for (uint32_t f = Bins; f < N; ++f) { sr[f] = sr[N - f]; si[f] = -si[N - f]; }
                vDSP_DFT_Execute(fft.inverse, sr.data(), si.data(), yr.data(), yi.data());
                for (uint32_t k = 0; k < N; ++k) {
                    sum[t * Hop + k] += yr[k] * window[k] / N;
                    weights[t * Hop + k] += window[k] * window[k];
                }
                if (progress) progress((int)((t + 1) * 100 / steps));
            }
        }
        double input_energy = 0, output_energy = 0;
        float peak = 0;
        for (uint32_t i = 0; i < frames; ++i) {
            if ((i % 4096) == 0 && cancelled(generation)) return -2;
            output[i] = sum[N / 2 + i] / std::max(weights[N / 2 + i], 1e-12f) / InputScale;
            if (!std::isfinite(output[i])) return fail(@"Nonfinite NKF output.", error, error_size);
            input_energy += (double)mic[i] * mic[i]; output_energy += (double)output[i] * output[i];
            peak = std::max(peak, std::abs(output[i]));
        }
        if (peak > 8 || output_energy > std::max(1e-12, input_energy) * 16)
            return fail(@"NKF became unstable. Try another cleanup mode.", error, error_size);
        return cancelled(generation) ? -2 : 0;
    }
}
