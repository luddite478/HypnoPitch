#pragma once
#include <algorithm>
#include <cmath>

// Include the SunVox API before this header. Audio import sets a zero-based
// root note of 60, but public pattern/send_event notes are ONE-based (0 means
// no note). Using 60 here slows every neutral sample by one semitone.
inline int sunvox_sample_note(float ratio) {
    if (!std::isfinite(ratio) || ratio <= 0) ratio = 1;
    return std::max(1, std::min(127, 61 + (int)std::round(12.f * std::log2(ratio))));
}

inline int sunvox_load_timed_sample(int slot, int module, const char* path, int sample) {
    const int result = sv_sampler_load(slot, module, path, sample);
    if (result < 0) return result;
    // Sampler controller 121: use the sample rate at its root note instead of
    // the quantized pitch table. Queue before any note using the loaded sample;
    // applies to worker publication, project reload, layer clones and previews.
    return sv_send_event(slot, 0, 0, 0, module + 1, 0x7900, 1);
}
