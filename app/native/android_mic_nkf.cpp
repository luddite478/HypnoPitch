#include "mic_audio_buffer.h"
#include "android_mic_nkf.h"
#include "third_party/kissfft/kiss_fftr.h"
#include "onnxruntime_cxx_api.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

namespace {
constexpr uint32_t kFft = 1024, kHop = 256, kBins = 513, kTaps = 4;
constexpr float kScale = .1f, kPi = 3.14159265358979323846f;
using Complex = std::complex<float>;

bool fail(char* error, size_t size, const char* message) {
    if (error && size) snprintf(error, size, "%s", message);
    return false;
}
bool cancelled(std::atomic<uint32_t>* generation, uint32_t token) {
    return generation->load(std::memory_order_acquire) != token;
}
int64_t reflect(int64_t index, uint32_t frames) {
    const int64_t period = 2 * ((int64_t)frames - 1);
    index %= period;
    if (index < 0) index += period;
    return index < frames ? index : period - index;
}
struct Transform {
    kiss_fftr_cfg forward = kiss_fftr_alloc(kFft, 0, nullptr, nullptr);
    kiss_fftr_cfg inverse = kiss_fftr_alloc(kFft, 1, nullptr, nullptr);
    ~Transform() { free(forward); free(inverse); }
};

// The iPhone implementation's full-clip GCC-PHAT alignment, with KissFFT's
// unnormalized inverse (the common scale cancels in the peak/mean ratio).
bool estimate_delay(const float* mic, const float* reference, uint32_t frames,
    std::atomic<uint32_t>* generation, uint32_t token, int& delay) {
    delay = 0;
    // Alignment analysis is bounded; recurrent processing still covers the entire take.
    frames = std::min<uint32_t>(frames, 31 * 16000);
    uint32_t count = 1;
    while (count < frames * 2) count *= 2;
    kiss_fftr_cfg forward = kiss_fftr_alloc(count, 0, nullptr, nullptr);
    kiss_fftr_cfg inverse = kiss_fftr_alloc(count, 1, nullptr, nullptr);
    if (!forward || !inverse) { free(forward); free(inverse); return false; }
    std::vector<float> input(count), correlation(count);
    std::vector<kiss_fft_cpx> mic_fft(count / 2 + 1), ref_fft(count / 2 + 1);
    std::copy_n(reference, frames, input.data());
    kiss_fftr(forward, input.data(), ref_fft.data());
    std::copy_n(mic, frames, input.data());
    kiss_fftr(forward, input.data(), mic_fft.data());
    for (size_t i = 0; i < ref_fft.size(); ++i) {
        if ((i & 4095) == 0 && cancelled(generation, token)) {
            free(forward); free(inverse); return false;
        }
        const float real = mic_fft[i].r * ref_fft[i].r + mic_fft[i].i * ref_fft[i].i;
        const float imag = mic_fft[i].i * ref_fft[i].r - mic_fft[i].r * ref_fft[i].i;
        const float magnitude = std::hypot(real, imag) + 1e-15f;
        ref_fft[i].r = real / magnitude;
        ref_fft[i].i = imag / magnitude;
    }
    kiss_fftri(inverse, ref_fft.data(), correlation.data());
    const int bound = std::min<int>(4000, count / 2);
    double peak = -1, sum = 0;
    int lag = 0;
    for (int i = -bound; i <= bound; ++i) {
        const double value = std::abs(correlation[i < 0 ? count + i : i]);
        sum += value;
        if (value > peak) { peak = value; lag = i; }
    }
    delay = std::max(0, lag - 16);
    free(forward);
    free(inverse);
    return !cancelled(generation, token);
}
} // namespace

bool android_mic_nkf_process(const float* mic, const float* reference,
    uint32_t frames, float* output, const char* model_directory,
    std::atomic<uint32_t>* generation, uint32_t token,
    void (*progress)(int), char* error, size_t error_size) {
    if (!mic || !reference || !output || frames < kFft ||
        !model_directory || !model_directory[0])
        return fail(error, error_size, "NKF needs at least 64 ms of paired audio and its bundled model.");
    if (cancelled(generation, token)) return false;
    for (uint32_t i = 0; i < frames; ++i)
        if (!std::isfinite(mic[i]) || !std::isfinite(reference[i]))
            return fail(error, error_size, "NKF input contains nonfinite audio.");
    int delay = 0;
    if (!estimate_delay(mic, reference, frames, generation, token, delay))
        return fail(error, error_size, "NKF reference alignment failed or was cancelled.");
    char model_path[1200];
    snprintf(model_path, sizeof(model_path), "%s/nkf_gain.onnx", model_directory);
    try {
        static Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "HypnoPitchMicNKF");
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        Ort::Session session(env, model_path, options);
        constexpr size_t kInputCount = 6;
        if (session.GetInputCount() != kInputCount || session.GetOutputCount() != kInputCount)
            return fail(error, error_size, "NKF model tensor count is unexpected.");
        const char* input_names[] = {"feature_real", "feature_imag", "state_rr", "state_ir", "state_ri", "state_ii"};
        const char* output_names[] = {"gain_real", "gain_imag", "next_rr", "next_ir", "next_ri", "next_ii"};
        std::array<std::vector<float>, kInputCount> buffers;
        buffers[0].resize(kBins * 9); buffers[1].resize(kBins * 9);
        for (size_t i = 2; i < kInputCount; ++i) buffers[i].resize(kBins * 18);
        std::array<int64_t, 2> feature_shape{kBins, 9}, state_shape{kBins, 18};
        auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        std::vector<Ort::Value> tensors;
        tensors.reserve(kInputCount);
        for (size_t i = 0; i < kInputCount; ++i) {
            auto& shape = i < 2 ? feature_shape : state_shape;
            tensors.push_back(Ort::Value::CreateTensor<float>(memory,
                buffers[i].data(), buffers[i].size(), shape.data(), shape.size()));
        }
        Transform fft;
        if (!fft.forward || !fft.inverse)
            return fail(error, error_size, "NKF audio transform setup failed.");
        const uint32_t padded = ((frames + kHop - 1) / kHop) * kHop;
        const uint32_t steps = padded / kHop + 1;
        MicAudioBuffer sum(padded + kFft), weights(sum.size());
        std::array<float, kFft> window{}, input{}, inverse{};
        std::array<kiss_fft_cpx, kBins> reference_fft{}, mic_fft{}, residual_fft{};
        std::array<std::array<Complex, kBins>, kTaps> history{};
        std::array<std::array<Complex, kTaps>, kBins> coefficients{}, delta{};
        for (uint32_t k = 0; k < kFft; ++k)
            window[k] = .5f - .5f * cosf(2.f * kPi * k / kFft);
        int last_progress = -1;
        for (uint32_t t = 0; t < steps; ++t) {
            if (cancelled(generation, token)) return false;
            for (uint32_t k = 0; k < kFft; ++k) {
                const int64_t source = reflect((int64_t)t * kHop + k - kFft / 2, padded);
                const int64_t ref_source = source - delay;
                input[k] = source < frames && ref_source >= 0
                    ? reference[ref_source] * kScale * window[k] : 0.f;
            }
            kiss_fftr(fft.forward, input.data(), reference_fft.data());
            for (uint32_t k = 0; k < kFft; ++k) {
                const int64_t source = reflect((int64_t)t * kHop + k - kFft / 2, padded);
                input[k] = source < frames ? mic[source] * kScale * window[k] : 0.f;
            }
            kiss_fftr(fft.forward, input.data(), mic_fft.data());
            for (uint32_t f = 0; f < kBins; ++f)
                history[t % kTaps][f] = Complex(reference_fft[f].r, reference_fft[f].i);
            std::array<std::array<Complex, kTaps>, kBins> xt{};
            std::array<Complex, kBins> residual{};
            double mean = 0;
            for (uint32_t f = 0; f < kBins; ++f) {
                Complex echo{};
                for (uint32_t k = 0; k < kTaps; ++k) {
                    const int64_t frame = (int64_t)t - kTaps + 1 + k;
                    xt[f][k] = frame >= 0 ? history[frame % kTaps][f] : Complex{};
                    echo += xt[f][k] * coefficients[f][k];
                    mean += std::abs(xt[f][k]);
                }
                residual[f] = Complex(mic_fft[f].r, mic_fft[f].i) - echo;
                for (uint32_t k = 0; k < 9; ++k) {
                    const Complex value = k < kTaps ? xt[f][k] : k == kTaps ? residual[f] : delta[f][k - kTaps - 1];
                    buffers[0][f * 9 + k] = value.real();
                    buffers[1][f * 9 + k] = value.imag();
                }
            }
            std::array<Complex, kBins> echo{};
            if (mean / (kBins * kTaps) >= 1e-5) {
                auto prediction = session.Run(Ort::RunOptions{nullptr}, input_names,
                    tensors.data(), tensors.size(), output_names, kInputCount);
                if (prediction.size() != kInputCount)
                    return fail(error, error_size, "NKF returned an invalid tensor count.");
                for (size_t i = 0; i < kInputCount; ++i) {
                    const size_t expected = i < 2 ? kBins * kTaps : kBins * 18;
                    if (!prediction[i].IsTensor() ||
                        prediction[i].GetTensorTypeAndShapeInfo().GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
                        prediction[i].GetTensorTypeAndShapeInfo().GetElementCount() != expected)
                        return fail(error, error_size, "NKF returned an invalid tensor shape.");
                }
                const float* gr = prediction[0].GetTensorData<float>();
                const float* gi = prediction[1].GetTensorData<float>();
                for (size_t i = 2; i < kInputCount; ++i)
                    memcpy(buffers[i].data(), prediction[i].GetTensorData<float>(), buffers[i].size() * sizeof(float));
                for (uint32_t f = 0; f < kBins; ++f) {
                    for (uint32_t k = 0; k < kTaps; ++k) {
                        delta[f][k] = Complex(gr[f * kTaps + k], gi[f * kTaps + k]) * residual[f];
                        coefficients[f][k] += delta[f][k];
                        echo[f] += xt[f][k] * coefficients[f][k];
                    }
                }
            }
            for (uint32_t f = 0; f < kBins; ++f) {
                const Complex value = Complex(mic_fft[f].r, mic_fft[f].i) - echo[f];
                if (!std::isfinite(value.real()) || !std::isfinite(value.imag()) || std::abs(value) > 1e8f)
                    return fail(error, error_size, "NKF became unstable. Try another cleanup mode.");
                residual_fft[f].r = value.real();
                residual_fft[f].i = f == 0 || f == kFft / 2 ? 0.f : value.imag();
            }
            kiss_fftri(fft.inverse, residual_fft.data(), inverse.data());
            for (uint32_t k = 0; k < kFft; ++k) {
                sum[t * kHop + k] += inverse[k] * window[k] / kFft;
                weights[t * kHop + k] += window[k] * window[k];
            }
            const int percent = (int)(100ull * (t + 1) / steps);
            if (progress && percent != last_progress) {
                progress(percent);
                last_progress = percent;
            }
        }
        double input_energy = 0, output_energy = 0;
        float peak = 0;
        for (uint32_t i = 0; i < frames; ++i) {
            output[i] = sum[kFft / 2 + i] / std::max(weights[kFft / 2 + i], 1e-12f) / kScale;
            if (!std::isfinite(output[i]))
                return fail(error, error_size, "NKF returned nonfinite audio.");
            input_energy += (double)mic[i] * mic[i];
            output_energy += (double)output[i] * output[i];
            peak = std::max(peak, std::abs(output[i]));
        }
        if (peak > 8 || output_energy > std::max(1e-12, input_energy) * 16)
            return fail(error, error_size, "NKF became unstable. Try another cleanup mode.");
        return !cancelled(generation, token);
    } catch (const Ort::Exception& problem) {
        return fail(error, error_size, problem.what());
    } catch (const std::exception& problem) {
        return fail(error, error_size, problem.what());
    }
}
