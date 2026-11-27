#pragma once
#include <cstddef>
#include <cstdint>

// Worker thread only. Both inputs are mono 16 kHz on the same time grid.
// Each call starts fresh model state, drains its 256-sample delay and returns
// exactly frames samples. No downloading and no audio-thread inference.
int mic_neural_process(const float* mic, const float* reference, uint32_t frames,
                       float* output, uint32_t generation,
                       bool (*cancelled)(uint32_t), char* error, size_t error_size);
int mic_neural_progress();
