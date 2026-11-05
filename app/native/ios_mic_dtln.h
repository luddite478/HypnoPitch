#pragma once
#include "ios_mic_neural.h"

int mic_dtln_process(const float* mic, const float* reference, uint32_t frames,
    float* output, uint32_t generation, bool (*cancelled)(uint32_t),
    void (*progress)(int), int* reference_delay, float* delay_confidence,
    char* error, size_t error_size);
