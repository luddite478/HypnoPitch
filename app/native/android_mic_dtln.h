#pragma once
#include <atomic>
#include <cstddef>
#include <cstdint>

bool android_mic_dtln_process(const float* mic, const float* reference,
    uint32_t frames, float* output, const char* model_directory,
    std::atomic<uint32_t>* generation, uint32_t token,
    void (*progress)(int), char* error, size_t error_size);
