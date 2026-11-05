#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

// Half-open interval in one host clock; input/output sample counters may differ.
struct MicFrameRange { uint32_t begin; uint32_t end; };

// Check sample continuity, not callback arrival time: callbacks can be delivered
// in bursts while still containing perfectly contiguous audio. Host time remains
// the clock used to crop the take against the output loop boundary.
struct MicInputContinuity {
    bool anchored = false;
    double next_sample = 0;

    double observe(double sample_time, uint32_t frames, bool valid) {
        if (!valid || !std::isfinite(sample_time)) {
            anchored = false;
            return 0;
        }
        const double gap = anchored ? sample_time - next_sample : 0;
        next_sample = sample_time + frames;
        anchored = true;
        return std::abs(gap) > 0.5 ? gap : 0;
    }
};

// A smooth five-millisecond edge, evaluated in take coordinates so a file-write
// block boundary never restarts the fade. Does not shift or trim the recording.
inline float mic_edge_gain(uint32_t frame, uint32_t frames, double rate) {
    if (frames < 2) return 0;
    const uint32_t fade = std::min<uint32_t>(frames / 2, (uint32_t)(rate * 0.005));
    const uint32_t distance = std::min(frame, frames - 1 - frame);
    if (!fade || distance >= fade) return 1;
    return (float)(0.5 - 0.5 * std::cos(3.14159265358979323846 * distance / fade));
}
inline MicFrameRange mic_frame_range(uint64_t buffer_host, uint32_t frames,
                                    double ticks_per_frame, uint64_t start,
                                    uint64_t end) {
    auto index = [&](uint64_t marker) -> uint32_t {
        if (marker <= buffer_host) return 0;
        const double value = (marker - buffer_host) / ticks_per_frame;
        return static_cast<uint32_t>(std::min<double>(frames, std::ceil(value)));
    };
    const uint32_t first = index(start);
    const uint32_t last = end ? index(end) : frames;
    return {first, std::max(first, last)};
}
