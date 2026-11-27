#define SUNVOX_STATIC_LIB
#include "../native/sunvox_lib/sunvox_lib/headers/sunvox.h"
#include "../native/bus_drive.h"
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <vector>

// Host render fixture: no microphone capture or sequencer mute/solo state.
extern "C" int hypnopitch_mic_overwrite_column() { return -1; }
extern "C" int hypnopitch_cell_should_trigger(int, int, int, int, int) { return 1; }
extern "C" int hypnopitch_cell_should_sustain(int, int, int, int) { return 1; }
extern "C" int hypnopitch_cell_is_audible(int, int) { return 1; }

static void fixture(const char* path, int amplitude = 16000) {
    FILE* f = fopen(path, "wb"); assert(f);
    uint32_t frames = 48000, bytes = frames * 2, riff = 36 + bytes, fmt = 16, rate = 48000, byteRate = rate * 2;
    uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    fwrite("RIFF", 1, 4, f); fwrite(&riff, 4, 1, f); fwrite("WAVEfmt ", 1, 8, f);
    fwrite(&fmt, 4, 1, f); fwrite(&pcm, 2, 1, f); fwrite(&channels, 2, 1, f);
    fwrite(&rate, 4, 1, f); fwrite(&byteRate, 4, 1, f); fwrite(&align, 2, 1, f); fwrite(&bits, 2, 1, f);
    fwrite("data", 1, 4, f); fwrite(&bytes, 4, 1, f);
    for (uint32_t i = 0; i < frames; ++i) {
        const int16_t value = (int16_t)lround(amplitude * sin(i * 6.283185307179586 * 440 / rate));
        fwrite(&value, 2, 1, f);
    }
    fclose(f);
}

static std::vector<float> render(const char* path, bool insert, float layerDist, float masterDist,
                               bool hardClip = true, float outputLevel = 1.f) {
    assert(sv_open_slot(0) == 0);
    sv_set_event_t(0, 1, 0);
    sv_volume(0, (int)lroundf(256 * outputLevel));
    const int sampler = sv_new_module(0, "Sampler", "Source", 0, 0, 0);
    assert(sampler >= 0 && sv_sampler_load(0, sampler, path, -1) == 0);
    int previous = sampler;
    if (insert) {
        for (int bus = 0; bus < 2; ++bus) {
            const int gain = sv_new_module(0, "Amplifier", "Gain", 0, 0, 0);
            const int dist = sv_new_module(0, "Distortion", "Dist", 0, 0, 0);
            assert(gain >= 0 && dist >= 0);
            assert(sv_get_module_ctl_max(0, gain, 0, 0) == 1024);
            assert(sv_get_module_ctl_max(0, dist, 1, 0) >= 9);
            const float amount = bus ? masterDist : layerDist;
            sv_set_module_ctl_value(0, gain, 0, bus_distortion_drive_controller(amount), 0);
            sv_set_module_ctl_value(0, dist, 0, 128, 0);
            sv_set_module_ctl_value(0, dist, 1, 9, 0);
            sv_set_module_ctl_value(0, dist, 2, bus_distortion_controller(amount), 0);
            sv_set_module_ctl_value(0, dist, 3, 16, 0);
            sv_set_module_ctl_value(0, dist, 4, 44100, 0);
            sv_set_module_ctl_value(0, dist, 5, 0, 0);
            assert(sv_connect_module(0, previous, gain) == 0);
            assert(sv_connect_module(0, gain, dist) == 0);
            previous = dist;
            if (hardClip) {
                const int clip = sv_new_module(0, "Distortion", "HardClip", 0, 0, 0);
                assert(clip >= 0);
                sv_set_module_ctl_value(0, clip, 0, 128, 0);
                sv_set_module_ctl_value(0, clip, 1, 0, 0);
                sv_set_module_ctl_value(0, clip, 2, bus_distortion_clip_controller(amount), 0);
                sv_set_module_ctl_value(0, clip, 3, 16, 0);
                sv_set_module_ctl_value(0, clip, 4, 44100, 0);
                sv_set_module_ctl_value(0, clip, 5, 0, 0);
                assert(sv_connect_module(0, dist, clip) == 0);
                previous = clip;
            }
        }
    }
    assert(sv_connect_module(0, previous, 0) == 0);
    std::vector<float> audio(48000 * 2, 0);
    // Drain initialization commands before note-on.
    float warm[1024 * 2]{};
    sv_audio_callback(warm, 1024, 0, sv_get_ticks());
    assert(sv_send_event(0, 0, 61, 128, sampler + 1, 0, 0) == 0);
    for (int offset = 0; offset < 48000; offset += 480) {
        assert(sv_audio_callback(audio.data() + offset * 2, 480, 0, sv_get_ticks()) >= 0);
    }
    assert(sv_close_slot(0) == 0);
    return audio;
}

// Measure how much of each sine cycle is flattened near its peak. This ignores
// loudness, distinguishing square-like fuzz from simply boosting a soft curve.
static double plateau_fraction(const std::vector<float>& audio) {
    float peak = 0;
    for (int frame = 4800; frame < 43200; ++frame) {
        const float value = audio[frame * 2];
        assert(isfinite(value) && fabsf(value) <= 1.00001f);
        peak = std::max(peak, fabsf(value));
    }
    assert(peak > .01f);
    int flat = 0;
    for (int frame = 4800; frame < 43200; ++frame)
        if (fabsf(audio[frame * 2]) > .95f * peak) ++flat;
    return flat / 38400.0;
}

int main() {
    assert(bus_distortion_drive_controller(0) == 256);
    assert(bus_distortion_drive_controller(.5f) == 448);
    assert(bus_distortion_drive_controller(1) == 1024);
    assert(bus_distortion_controller(-1) == 0 && bus_distortion_controller(2) == 256);
    assert(bus_distortion_clip_controller(.5f) == 0);
    assert(bus_distortion_clip_controller(1) == 255);
    const char* path = "/tmp/hypnopitch-bus-drive-fixture.wav";
    fixture(path);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK | SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_ONE_THREAD | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    const auto baseline = render(path, false, 0, 0);
    const auto neutral = render(path, true, 0, 0);
    assert(baseline == neutral); // New neutral buses preserve every output sample.
    const auto layer = render(path, true, 1, 0);
    const auto master = render(path, true, 0, 1);
    assert(layer == master);
    double difference = 0;
    for (size_t i = 4096; i < neutral.size() - 4096; ++i) {
        assert(isfinite(layer[i]));
        difference += fabs(layer[i] - neutral[i]);
    }
    assert(difference > 10);
    const auto previousMax = render(path, true, 1, 0, false);
    const double previousFlat = plateau_fraction(previousMax);
    const double extremeFlat = plateau_fraction(layer);
    assert(extremeFlat > .95 && extremeFlat > previousFlat + .25);
    const auto reduced = render(path, true, 1, 0, true, .25f);
    for (size_t i = 0; i < layer.size(); ++i)
        assert(fabsf(reduced[i] - layer[i] * .25f) < 1e-6f);
    fixture(path, 1000);
    const auto quietExtreme = render(path, true, 1, 0);
    assert(plateau_fraction(quietExtreme) > .85);
    printf("Peak plateau fraction: previous %.3f, extreme %.3f, quiet extreme %.3f\n",
           previousFlat, extremeFlat, plateau_fraction(quietExtreme));
    assert(sv_deinit() == 0);
    remove(path);
    puts("Bus audio: neutral bit-exact; extreme layer/master fuzz; output attenuation passed");
}
