#pragma once
#include "ios_mic_neural.h"

struct MicEchoOnlyDiagnostics {
    int delay_samples = 0;
    float delay_confidence = 0;
};

int mic_echo_only_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), MicEchoOnlyDiagnostics* diagnostics,
    char* error, size_t error_size);

// Adaptive subtraction only: no residual spectral mask or speech enhancement.
int mic_echo_filter_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), MicEchoOnlyDiagnostics* diagnostics,
    char* error, size_t error_size);
