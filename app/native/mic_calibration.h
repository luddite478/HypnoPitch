#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

struct MicCalibrationDiagnostics {
    int shift = 0;
    float correlation = 0, gain = 1;
    bool active = false;
};

// Frozen acoustic template. Alignment and gain use ONLY digital playback, never
// the singer's microphone signal. Template reads are confined to the quiet loop.
// All coordinates are on the same 48 kHz timeline, including pre-roll/context.
template<class Allocator>
inline int mic_calibration_subtract(const std::vector<float, Allocator>& mic,
    const std::vector<float, Allocator>& reference, uint32_t quiet_end, uint32_t period,
    uint32_t voice_end, std::vector<float, Allocator>& output, MicCalibrationDiagnostics& d,
    uint32_t generation, bool (*cancelled)(uint32_t)) {
    d = {};
    if (mic.size() != reference.size() || period < 2400 || quiet_end < period ||
        voice_end <= quiet_end || voice_end > mic.size()) return -1;
    for (size_t i = 0; i < mic.size(); ++i) {
        if ((i % 4096) == 0 && cancelled(generation)) return -2;
        if (!std::isfinite(mic[i]) || !std::isfinite(reference[i])) return -1;
    }
    const uint32_t quiet_begin = quiet_end - period;
    const uint32_t duration = voice_end - quiet_end;
    if (duration > period + 2) return -1;
    auto wrap = [&](int64_t i) -> uint32_t {
        i %= period; if (i < 0) i += period;
        return quiet_begin + (uint32_t)i;
    };
    // Exclude the first 100 ms where reverb may differ between cold/warm loops.
    const uint32_t skip = std::min<uint32_t>(4800, duration / 8);
    const uint32_t points = std::min<uint32_t>(4096, duration - skip);
    double target_energy = 0;
    for (uint32_t j = 0; j < points; ++j) {
        const uint32_t i = skip + (uint64_t)j * (duration - skip) / points;
        const double v = reference[quiet_end + i];
        if (!std::isfinite(v)) return -1;
        target_energy += v * v;
    }
    if (cancelled(generation)) return -2;
    output = mic;
    // An empty backing needs no subtraction; subtracting room noise would add it.
    if (target_energy / points < 1e-10) return 0;
    double best = -1, best_gain = 1;
    int shift = 0;
    for (int lag = -128; lag <= 128; ++lag) {
        if (cancelled(generation)) return -2;
        double cross = 0, energy = 0;
        for (uint32_t j = 0; j < points; ++j) {
            const uint32_t i = skip + (uint64_t)j * (duration - skip) / points;
            const double c = reference[wrap((int64_t)i + lag)];
            if (!std::isfinite(c)) return -1;
            cross += c * reference[quiet_end + i]; energy += c * c;
        }
        const double correlation = energy > 1e-20 ? cross / std::sqrt(energy * target_energy) : 0;
        if (correlation > best) { best = correlation; best_gain = cross / energy; shift = lag; }
    }
    d.shift = shift; d.correlation = (float)best; d.gain = (float)best_gain;
    if (best < .985 || best_gain < .9 || best_gain > 1.1) return -3;
    d.active = true;
    for (size_t i = quiet_end; i < voice_end; ++i) {
        if ((i % 4096) == 0 && cancelled(generation)) return -2;
        const float echo = mic[wrap((int64_t)i - quiet_end + shift)];
        if (!std::isfinite(mic[i]) || !std::isfinite(echo)) return -1;
        output[i] = mic[i] - (float)best_gain * echo;
    }
    return cancelled(generation) ? -2 : 0;
}
