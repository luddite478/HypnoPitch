#pragma once
#include "ios_mic_neural.h"

// Mono 44.1 kHz in/out, same sample count. Worker only; no playback reference.
int mic_vocals_process(const float* mic, uint32_t frames, float* output,
    uint32_t generation, bool (*cancelled)(uint32_t), void (*progress)(int),
    char* error, size_t error_size);
