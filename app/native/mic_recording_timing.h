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

struct MicLoopWindow {
    uint64_t start = 0, end = 0, rotation = 0;
    bool full = false;
};

// Audio callback owns markers; the worker reads after capture ends. The latest
// chronological loop contains the newest value at every tape position. Rotate
// it after cleanup to retain the original punch-in anchor, even after wrapping.
struct MicLoopTape {
    uint64_t first = 0, current = 0, period = 0;
    bool complete_from_start = false;
    void reset(bool at_boundary, uint64_t expected_period) {
        first = current = 0; period = expected_period;
        complete_from_start = at_boundary;
    }
    void start(uint64_t host) { first = current = host; }
    void boundary(uint64_t host) {
        if (!current || host < current) return;
        if (complete_from_start && host > current) period = host - current;
        current = host;
        complete_from_start = true;
    }
    MicLoopWindow saved(uint64_t stop) const {
        MicLoopWindow result;
        if (!first || stop <= first || !period) return result;
        result.full = stop - first >= period;
        result.start = result.full ? stop - period : first;
        result.end = stop;
        if (result.full) result.rotation = (period - (stop - first) % period) % period;
        return result;
    }
};

// Overdub retains the complete REC interval for offline accumulation. Overwrite
// still keeps only the newest pass. Both platform loaders use this selection.
inline MicLoopWindow mic_loop_capture_window(const MicLoopTape& tape,
                                             uint64_t stop, bool overdub) {
    if (!overdub) return tape.saved(stop);
    MicLoopWindow result;
    if (!tape.first || stop <= tape.first || !tape.period) return result;
    result.start = tape.first;
    result.end = stop;
    result.full = stop - tape.first >= tape.period;
    return result;
}

// Duration-preserving rotation and a 5 ms raised-cosine crossfade at the tape
// overwrite seam. Real captured model context supplies both sides of the blend;
// this creates neither a silence notch nor invented repeated audio.
inline bool mic_cassette_rotate(float* output, const float* source,
                                uint32_t available, uint32_t begin,
                                uint32_t frames, uint32_t rotation,
                                uint32_t crossfade_frames) {
    if (!frames || begin > available || frames > available - begin) return false;
    rotation %= frames;
    for (uint32_t i = 0; i < frames; ++i)
        output[i] = source[begin + (i + rotation) % frames];
    const uint32_t tail = available - begin - frames;
    const uint32_t half = std::min({crossfade_frames / 2, begin,
        tail ? tail - 1 : 0, frames / 4});
    if (!half) return true;
    const uint32_t seam = (frames - rotation) % frames;
    for (int64_t j = -(int64_t)half; j <= (int64_t)half; ++j) {
        const double phase = (j + half) / (2.0 * half);
        const float mix = (float)(0.5 - 0.5 * std::cos(3.14159265358979323846 * phase));
        const uint32_t index = (uint32_t)((seam + frames + j) % frames);
        output[index] = source[begin + frames + j] * (1.f - mix) + source[begin + j] * mix;
    }
    return true;
}

// Copy a retained chronological window out of a circular raw-audio buffer.
// Caller supplies a separate destination; no allocations occur here.
inline bool mic_copy_rolling_window(const float* ring, uint32_t capacity,
                                    uint64_t written, uint64_t offset,
                                    uint32_t frames, float* destination) {
    if (!capacity || offset > written || frames > written - offset ||
        (written > capacity && offset < written - capacity)) return false;
    for (uint32_t i = 0; i < frames; ++i)
        destination[i] = ring[(offset + i) % capacity];
    return true;
}
