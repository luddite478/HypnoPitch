#pragma once
#include <atomic>
#include <cstddef>
#include <cstdint>

// Tencent NKF-AEC gain network with the same STFT, reference alignment,
// adaptive coefficients and safety bounds as the iPhone mode.
bool android_mic_nkf_process(const float* mic, const float* reference,
    uint32_t frames, float* output, const char* model_directory,
    std::atomic<uint32_t>* generation, uint32_t token,
    void (*progress)(int), char* error, size_t error_size);
