#include "mic_audio_buffer.h"
#include "android_mic_vocals.h"
#include "third_party/kissfft/kiss_fftr.h"
#include "onnxruntime_cxx_api.h"
#include "nnapi_provider_factory.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <memory>
#include <vector>

namespace {
constexpr uint32_t kFft = 6144, kHop = 1024, kBins = 3072, kTime = 256;
constexpr uint32_t kChunk = (kTime - 1) * kHop;
constexpr uint32_t kStride = 192 * kHop, kFade = kChunk - kStride;
constexpr size_t kTensorSize = 4ull * kBins * kTime;
constexpr float kPi = 3.14159265358979323846f;

bool fail(char* error, size_t size, const char* message) {
    if (error && size) snprintf(error, size, "%s", message);
    return false;
}
bool cancelled(std::atomic<uint32_t>* generation, uint32_t token) {
    return generation->load(std::memory_order_acquire) != token;
}
int reflected(int index) {
    if (index < 0) return -index;
    if (index >= (int)kChunk) return 2 * (int)kChunk - 2 - index;
    return index;
}
struct Transform {
    kiss_fftr_cfg forward = kiss_fftr_alloc(kFft, 0, nullptr, nullptr);
    kiss_fftr_cfg inverse = kiss_fftr_alloc(kFft, 1, nullptr, nullptr);
    ~Transform() { free(forward); free(inverse); }
};
} // namespace

bool android_mic_vocals_process(const float* input_audio, uint32_t frames, float* output,
    const char* model_directory, std::atomic<uint32_t>* generation,
    uint32_t token, void (*progress)(int), char* error, size_t error_size) {
    if (!input_audio || !output || !frames || !model_directory || !model_directory[0])
        return fail(error, error_size, "Vocals model or audio is missing.");
    if (cancelled(generation, token)) return false;
    for (uint32_t i = 0; i < frames; ++i)
        if (!std::isfinite(input_audio[i]))
            return fail(error, error_size, "Vocals input contains nonfinite audio.");
    char model_path[1200];
    snprintf(model_path, sizeof(model_path), "%s/UVR-MDX-NET-Voc_FT.onnx", model_directory);
    try {
        static Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "HypnoPitchMicVocals");
        std::unique_ptr<Ort::Session> session;
        try {
            Ort::SessionOptions accelerated;
            accelerated.SetIntraOpNumThreads(4);
            Ort::ThrowOnError(OrtSessionOptionsAppendExecutionProvider_Nnapi(
                accelerated, NNAPI_FLAG_USE_FP16 | NNAPI_FLAG_CPU_DISABLED));
            session.reset(new Ort::Session(env, model_path, accelerated));
        } catch (const Ort::Exception&) {
            Ort::SessionOptions cpu;
            cpu.SetIntraOpNumThreads(4);
            session.reset(new Ort::Session(env, model_path, cpu));
        }
        if (session->GetInputCount() != 1 || session->GetOutputCount() != 1)
            return fail(error, error_size, "Vocals model input/output count is unexpected.");
        Ort::AllocatorWithDefaultOptions allocator;
        auto input_name = session->GetInputNameAllocated(0, allocator);
        auto output_name = session->GetOutputNameAllocated(0, allocator);
        const char* input_names[] = {input_name.get()};
        const char* output_names[] = {output_name.get()};
        const std::vector<int64_t> expected{-1, 4, kBins, kTime};
        if (session->GetInputTypeInfo(0).GetTensorTypeAndShapeInfo().GetShape() != expected)
            return fail(error, error_size, "Vocals model tensor shape is unexpected.");
        Transform fft;
        if (!fft.forward || !fft.inverse)
            return fail(error, error_size, "Vocals audio transform setup failed.");
        std::array<int64_t, 4> dimensions{1, 4, kBins, kTime};
        std::vector<float> tensor_data(kTensorSize);
        auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        auto tensor = Ort::Value::CreateTensor<float>(memory, tensor_data.data(),
            tensor_data.size(), dimensions.data(), dimensions.size());
        std::vector<float> window(kFft), input(kFft), reconstructed(kFft), wave(kChunk + kFft);
        std::vector<float> norm(wave.size());
        MicAudioBuffer weights(frames);
        std::vector<kiss_fft_cpx> spectrum(kFft / 2 + 1), stem_spectrum(kFft / 2 + 1);
        for (uint32_t i = 0; i < kFft; ++i)
            window[i] = .5f - .5f * cosf(2.f * kPi * i / kFft);
        std::fill_n(output, frames, 0.f);
        const uint32_t chunks = frames <= kChunk ? 1 : 1 + (frames - kChunk + kStride - 1) / kStride;
        uint32_t completed = 0;
        for (uint32_t base = 0; base < frames; base += kStride) {
            if (cancelled(generation, token)) return false;
            std::fill(tensor_data.begin(), tensor_data.end(), 0.f);
            for (uint32_t t = 0; t < kTime; ++t) {
                if (cancelled(generation, token)) return false;
                for (uint32_t i = 0; i < kFft; ++i) {
                    const uint32_t j = base + reflected((int)(t * kHop + i) - (int)kFft / 2);
                    input[i] = (j < frames ? input_audio[j] : 0.f) * window[i];
                }
                kiss_fftr(fft.forward, input.data(), spectrum.data());
                for (uint32_t f = 0; f < kBins; ++f) {
                    const size_t j = f * kTime + t;
                    tensor_data[j] = tensor_data[2 * kBins * kTime + j] = spectrum[f].r;
                    tensor_data[kBins * kTime + j] = tensor_data[3 * kBins * kTime + j] = spectrum[f].i;
                }
            }
            auto prediction = session->Run(Ort::RunOptions{nullptr}, input_names,
                &tensor, 1, output_names, 1);
            if (prediction.size() != 1 || !prediction[0].IsTensor() ||
                prediction[0].GetTensorTypeAndShapeInfo().GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
                prediction[0].GetTensorTypeAndShapeInfo().GetElementCount() != kTensorSize)
                return fail(error, error_size, "Vocals model returned an invalid tensor.");
            const float* stem = prediction[0].GetTensorData<float>();
            std::fill(wave.begin(), wave.end(), 0.f);
            std::fill(norm.begin(), norm.end(), 0.f);
            for (uint32_t t = 0; t < kTime; ++t) {
                if (cancelled(generation, token)) return false;
                std::fill(stem_spectrum.begin(), stem_spectrum.end(), kiss_fft_cpx{});
                for (uint32_t f = 0; f < kBins; ++f) {
                    const size_t j = f * kTime + t;
                    const float re = .5f * (stem[j] + stem[2 * kBins * kTime + j]);
                    const float im = .5f * (stem[kBins * kTime + j] + stem[3 * kBins * kTime + j]);
                    if (!std::isfinite(re) || !std::isfinite(im))
                        return fail(error, error_size, "Vocals model returned nonfinite audio.");
                    stem_spectrum[f].r = re;
                    stem_spectrum[f].i = f ? im : 0.f;
                }
                kiss_fftri(fft.inverse, stem_spectrum.data(), reconstructed.data());
                for (uint32_t i = 0; i < kFft; ++i) {
                    wave[t * kHop + i] += reconstructed[i] * window[i] / kFft;
                    norm[t * kHop + i] += window[i] * window[i];
                }
            }
            const uint32_t valid = std::min(kChunk, frames - base);
            for (uint32_t i = 0; i < valid; ++i) {
                float weight = 1.f;
                if (base && i < kFade) weight = (float)(i + 1) / kFade;
                if (base + kChunk < frames && i >= kChunk - kFade)
                    weight = std::min(weight, (float)(kChunk - i) / kFade);
                const uint32_t j = i + kFft / 2;
                output[base + i] += wave[j] / std::max(norm[j], 1e-9f) * weight;
                weights[base + i] += weight;
            }
            if (progress) progress((int)(100ull * ++completed / chunks));
            if (base + kChunk >= frames) break;
        }
        for (uint32_t i = 0; i < frames; ++i) {
            output[i] /= std::max(weights[i], 1e-9f);
            if (!std::isfinite(output[i]))
                return fail(error, error_size, "Vocals reconstruction returned nonfinite audio.");
        }
        return !cancelled(generation, token);
    } catch (const Ort::Exception& problem) {
        return fail(error, error_size, problem.what());
    } catch (const std::exception& problem) {
        return fail(error, error_size, problem.what());
    }
}
