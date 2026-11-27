#pragma once
#include <cmath>
#include <cstdint>

inline bool mic_speaker_db_supported(int db) {
    return db == 0 || db == -6 || db == -12 || db == -18;
}

inline float mic_speaker_gain_for_db(int db) {
    return std::pow(10.f, db / 20.f);
}

// Owned by the output callback. Recording begins with the transport stopped,
// so its first note can use the reduced level immediately. At the capture end,
// restore normal output over 50 ms, including when the backing keeps looping.
struct MicSpeakerEnvelope {
    float current = 1.f, target = 1.f, increment = 0.f;
    uint32_t remaining = 0;

    void reset(float gain) {
        current = target = gain;
        increment = 0;
        remaining = 0;
    }

    void set_target(float gain, uint32_t ramp_frames) {
        if (gain == target) return;
        if (!ramp_frames) { reset(gain); return; }
        target = gain;
        remaining = ramp_frames;
        increment = (target - current) / remaining;
    }

    float next() {
        if (remaining && --remaining == 0) current = target;
        else if (remaining) current += increment;
        return current;
    }
};
