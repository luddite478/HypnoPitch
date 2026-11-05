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
static inline int bus_gain_controller(float db) {
    return (int)lroundf(256.f * powf(10.f, bus_gain_db(db) / 20.f));
}
static inline int bus_distortion_controller(float amount) {
    return (int)lroundf(256.f * bus_distortion(amount));
}
