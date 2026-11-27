#pragma once
#include "ios_mic_neural.h"

// Offline worker only. Fresh adaptive state per take; 16 kHz mono in/out.
int mic_nkf_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), int* reference_delay, float* delay_confidence,
    char* error, size_t error_size);
