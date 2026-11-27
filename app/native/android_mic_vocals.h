#pragma once
#include <atomic>
#include <cstddef>
#include <cstdint>

// Original UVR-MDX-NET Voc FT ONNX graph with the iOS adapter's mono-to-stereo
// STFT, reflected chunk boundaries, overlap reconstruction and fades.
bool android_mic_vocals_process(const float* input, uint32_t frames, float* output,
    const char* model_directory, std::atomic<uint32_t>* generation,
    uint32_t token, void (*progress)(int), char* error, size_t error_size);
