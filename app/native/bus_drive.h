#pragma once
#include <math.h>

typedef struct {
    float gain_db;
    float distortion;
} BusDriveSettings;

static inline float bus_gain_db(float value) {
    if (!isfinite(value)) return 0.f;
    return fmaxf(-12.f, fminf(12.f, value));
}
static inline float bus_distortion(float value) {
    if (!isfinite(value)) return 0.f;
    return fmaxf(0.f, fminf(1.f, value));
}
static inline int bus_distortion_controller(float amount) {
    // Reach fully wet saturation before the hard-clip stage engages.
    return (int)lroundf(256.f * fminf(1.f, 2.f * bus_distortion(amount)));
}
// Power blends the SunVox saturator but does not drive it. Add up to 12 dB
// internally so the upper half of DIST has a more pronounced clipped tone.
static inline int bus_distortion_drive_controller(float amount) {
    const float d = bus_distortion(amount);
    return (int)lroundf(256.f * (1.f + 3.f * d * d));
}
// Upper half: lower the hard-clip threshold from unity to 1/256.
// The squared progression keeps the onset gentle, with extreme fuzz near 100%.
static inline int bus_distortion_clip_controller(float amount) {
    const float t = fmaxf(0.f, 2.f * bus_distortion(amount) - 1.f);
    return (int)lroundf(256.f * (1.f - powf(256.f, -t * t)));
}
