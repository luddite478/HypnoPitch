#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

// Stereo-linked sample peak limiter for the 48 kHz live renderer. Immediate
// attack avoids adding latency to the transport or microphone reference.
class PlaybackLimiter {
public:
    static constexpr float ceiling = 0.8912509381f; // -1 dBFS

    void reset() { gain_ = 1.f; }

    void process(float* stereo, uint32_t frames) {
        // 50 ms exponential release at 48 kHz.
        constexpr float release = 0.00041658f;
        for (uint32_t frame = 0; frame < frames; ++frame, stereo += 2) {
            const float peak = std::max(std::abs(stereo[0]), std::abs(stereo[1]));
            const float allowed = peak > ceiling ? ceiling / peak : 1.f;
            const float released = gain_ + (1.f - gain_) * release;
            gain_ = std::min(allowed, released > 0.9999f ? 1.f : released);
            stereo[0] *= gain_;
            stereo[1] *= gain_;
        }
    }

private:
    float gain_ = 1.f;
};
