#include "android_mic_dtln.h"
#include "third_party/kissfft/kiss_fftr.h"
#include "android_mic_tflite_c.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {
constexpr uint32_t kFft = 512, kHop = 128, kDelay = kFft - kHop;
constexpr uint32_t kBins = kFft / 2 + 1;
constexpr size_t kStateBytes = 2 * 512 * 2 * sizeof(float);

bool cancelled(std::atomic<uint32_t>* generation, uint32_t token) {
    return generation->load(std::memory_order_acquire) != token;
}
bool fail(char* error, size_t capacity, const char* message) {
    snprintf(error, capacity, "%s", message);
    return false;
}
struct Transform {
    kiss_fftr_cfg forward = kiss_fftr_alloc(kFft, 0, nullptr, nullptr);
    kiss_fftr_cfg inverse = kiss_fftr_alloc(kFft, 1, nullptr, nullptr);
    ~Transform() { free(forward); free(inverse); }
};
struct Runtime {
    TfLiteModel* model = nullptr;
    TfLiteInterpreter* interpreter = nullptr;
    Runtime(const char* path) {
        model = TfLiteModelCreateFromFile(path);
        if (!model) return;
        TfLiteInterpreterOptions* options = TfLiteInterpreterOptionsCreate();
        TfLiteInterpreterOptionsSetNumThreads(options, 2);
        interpreter = TfLiteInterpreterCreate(model, options);
        TfLiteInterpreterOptionsDelete(options);
        if (interpreter && TfLiteInterpreterAllocateTensors(interpreter) != kTfLiteOk) {
            TfLiteInterpreterDelete(interpreter);
            interpreter = nullptr;
        }
    }
    ~Runtime() {
        if (interpreter) TfLiteInterpreterDelete(interpreter);
        if (model) TfLiteModelDelete(model);
    }
    bool valid(bool first) const {
        if (!interpreter || TfLiteInterpreterGetInputTensorCount(interpreter) != 3 ||
            TfLiteInterpreterGetOutputTensorCount(interpreter) != 2) return false;
        const size_t bins = (first ? kBins : kFft) * sizeof(float);
        return TfLiteTensorByteSize(TfLiteInterpreterGetInputTensor(interpreter, 0)) == bins &&
            TfLiteTensorByteSize(TfLiteInterpreterGetInputTensor(interpreter, 1)) == kStateBytes &&
            TfLiteTensorByteSize(TfLiteInterpreterGetInputTensor(interpreter, 2)) == bins &&
            TfLiteTensorByteSize(TfLiteInterpreterGetOutputTensor(interpreter, 0)) == bins &&
            TfLiteTensorByteSize(TfLiteInterpreterGetOutputTensor(interpreter, 1)) == kStateBytes;
    }
    bool run(const float* first, size_t first_bytes, const float* second,
             const float* state, float* out, float* next) const {
        return TfLiteTensorCopyFromBuffer(TfLiteInterpreterGetInputTensor(interpreter, 0), first, first_bytes) == kTfLiteOk &&
            TfLiteTensorCopyFromBuffer(TfLiteInterpreterGetInputTensor(interpreter, 1), state, kStateBytes) == kTfLiteOk &&
            TfLiteTensorCopyFromBuffer(TfLiteInterpreterGetInputTensor(interpreter, 2), second, first_bytes) == kTfLiteOk &&
            TfLiteInterpreterInvoke(interpreter) == kTfLiteOk &&
            TfLiteTensorCopyToBuffer(TfLiteInterpreterGetOutputTensor(interpreter, 0), out, first_bytes) == kTfLiteOk &&
            TfLiteTensorCopyToBuffer(TfLiteInterpreterGetOutputTensor(interpreter, 1), next, kStateBytes) == kTfLiteOk;
    }
};

bool estimate_delay(const float* mic, const float* reference, uint32_t frames,
                    std::atomic<uint32_t>* generation, uint32_t token, int& delay) {
    delay = 0;
    if (frames < 1024) return true;
    constexpr int n = 16384, window = 8192, step = 4096, bound = 4000;
    kiss_fftr_cfg forward = kiss_fftr_alloc(n, 0, nullptr, nullptr);
    kiss_fftr_cfg inverse = kiss_fftr_alloc(n, 1, nullptr, nullptr);
    if (!forward || !inverse) { free(forward); free(inverse); return false; }
    std::vector<float> input(n), correlation(n);
    std::vector<kiss_fft_cpx> mic_spectrum(n / 2 + 1), ref_spectrum(n / 2 + 1), sum(n / 2 + 1);
    float strongest = 0;
    for (uint32_t base = 0; base < frames; base += step) {
        const uint32_t count = std::min<uint32_t>(window, frames - base);
        double energy = 0;
        for (uint32_t i = 0; i < count; ++i) energy += reference[base + i] * reference[base + i];
        strongest = std::max(strongest, (float)std::sqrt(energy / count));
    }
    if (strongest >= 1e-5f) {
        for (uint32_t base = 0; base < frames; base += step) {
            if (cancelled(generation, token)) break;
            const uint32_t count = std::min<uint32_t>(window, frames - base);
            if (count < 1024) break;
            double energy = 0;
            for (uint32_t i = 0; i < count; ++i) energy += reference[base + i] * reference[base + i];
            if (std::sqrt(energy / count) < strongest * .1) continue;
            std::fill(input.begin(), input.end(), 0);
            for (uint32_t i = 0; i < count; ++i)
                input[i] = reference[base + i] * (.5f - .5f * cosf(2.f * 3.14159265358979323846f * i / (count - 1)));
            kiss_fftr(forward, input.data(), ref_spectrum.data());
            float maximum = 0;
            for (const auto& value : ref_spectrum)
                maximum = std::max(maximum, std::hypot(value.r, value.i));
            for (uint32_t i = 0; i < count; ++i)
                input[i] = mic[base + i] * (.5f - .5f * cosf(2.f * 3.14159265358979323846f * i / (count - 1)));
            std::fill(input.begin() + count, input.end(), 0);
            kiss_fftr(forward, input.data(), mic_spectrum.data());
            for (size_t i = 0; i < sum.size(); ++i) {
                if (i < 80 * n / 16000 || i > 7500 * n / 16000 ||
                    std::hypot(ref_spectrum[i].r, ref_spectrum[i].i) < maximum * .001f) continue;
                const float real = mic_spectrum[i].r * ref_spectrum[i].r + mic_spectrum[i].i * ref_spectrum[i].i;
                const float imag = mic_spectrum[i].i * ref_spectrum[i].r - mic_spectrum[i].r * ref_spectrum[i].i;
                const float magnitude = std::hypot(real, imag) + 1e-12f;
                sum[i].r += real / magnitude;
                sum[i].i += imag / magnitude;
            }
        }
        kiss_fftri(inverse, sum.data(), correlation.data());
        float peak = 0;
        double absolute_sum = 0;
        for (int lag = -bound; lag <= bound; ++lag) {
            const float value = std::fabs(correlation[lag < 0 ? n + lag : lag]);
            absolute_sum += value;
            if (value > peak) { peak = value; delay = lag; }
        }
        if (peak / (absolute_sum / (2 * bound + 1) + 1e-12) < 8) delay = 0;
    }
    free(forward);
    free(inverse);
    return !cancelled(generation, token);
}
} // namespace

bool android_mic_dtln_process(const float* mic, const float* reference,
    uint32_t frames, float* output, const char* model_directory,
    std::atomic<uint32_t>* generation, uint32_t token,
    void (*progress)(int), char* error, size_t error_size) {
    if (!mic || !reference || !output || !frames || !model_directory || !model_directory[0])
        return fail(error, error_size, "DTLN model or audio is missing.");
    char first_path[1200], second_path[1200];
    snprintf(first_path, sizeof(first_path), "%s/dtln_aec_512_1.tflite", model_directory);
    snprintf(second_path, sizeof(second_path), "%s/dtln_aec_512_2.tflite", model_directory);
    Runtime first(first_path), second(second_path);
    if (!first.valid(true) || !second.valid(false))
        return fail(error, error_size, "DTLN 512 could not initialize its bundled models.");
    Transform fft;
    if (!fft.forward || !fft.inverse)
        return fail(error, error_size, "DTLN audio transform setup failed.");
    int delay = 0;
    if (!estimate_delay(mic, reference, frames, generation, token, delay))
        return fail(error, error_size, "DTLN reference alignment failed or was cancelled.");
    std::array<float, kFft> mic_block{}, ref_block{}, estimated{}, frame{}, overlap{};
    std::array<kiss_fft_cpx, kBins> mic_spectrum{}, ref_spectrum{};
    std::array<float, kBins> mic_magnitude{}, ref_magnitude{}, mask{};
    std::array<float, 2048> state1{}, next1{}, state2{}, next2{};
    const uint32_t padded = ((frames + kDelay + kHop - 1) / kHop) * kHop;
    int last_progress = -1;
    for (uint32_t base = 0; base < padded; base += kHop) {
        if (cancelled(generation, token)) return fail(error, error_size, "DTLN processing cancelled.");
        std::move(mic_block.begin() + kHop, mic_block.end(), mic_block.begin());
        std::move(ref_block.begin() + kHop, ref_block.end(), ref_block.begin());
        for (uint32_t i = 0; i < kHop; ++i) {
            const uint32_t j = base + i;
            const int64_t ref_j = (int64_t)j - delay;
            mic_block[i + kDelay] = j < frames ? mic[j] : 0.f;
            ref_block[i + kDelay] = j < frames && ref_j >= 0 && ref_j < frames ? reference[ref_j] : 0.f;
        }
        kiss_fftr(fft.forward, mic_block.data(), mic_spectrum.data());
        kiss_fftr(fft.forward, ref_block.data(), ref_spectrum.data());
        for (uint32_t i = 0; i < kBins; ++i) {
            mic_magnitude[i] = std::hypot(mic_spectrum[i].r, mic_spectrum[i].i);
            ref_magnitude[i] = std::hypot(ref_spectrum[i].r, ref_spectrum[i].i);
        }
        if (!first.run(mic_magnitude.data(), sizeof(mic_magnitude), ref_magnitude.data(),
                       state1.data(), mask.data(), next1.data()))
            return fail(error, error_size, "DTLN 512 first stage failed.");
        state1.swap(next1);
        for (uint32_t i = 0; i < kBins; ++i) {
            mic_spectrum[i].r *= mask[i];
            mic_spectrum[i].i *= mask[i];
        }
        kiss_fftri(fft.inverse, mic_spectrum.data(), estimated.data());
        for (float& value : estimated) value /= kFft;
        if (!second.run(estimated.data(), sizeof(estimated), ref_block.data(),
                        state2.data(), frame.data(), next2.data()))
            return fail(error, error_size, "DTLN 512 second stage failed.");
        state2.swap(next2);
        for (uint32_t i = 0; i < kFft; ++i) overlap[i] += frame[i];
        for (uint32_t i = 0; i < kHop; ++i) {
            const uint32_t at = base + i;
            if (at >= kDelay && at - kDelay < frames) {
                const float value = overlap[i];
                if (!std::isfinite(value)) return fail(error, error_size, "DTLN returned nonfinite audio.");
                output[at - kDelay] = value;
            }
        }
        std::move(overlap.begin() + kHop, overlap.end(), overlap.begin());
        std::fill(overlap.end() - kHop, overlap.end(), 0.f);
        const int percent = (int)(100ull * std::min<uint32_t>(base + kHop, padded) / padded);
        if (progress && percent != last_progress) {
            progress(percent);
            last_progress = percent;
        }
    }
    return true;
}
