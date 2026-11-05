#define SUNVOX_STATIC_LIB
#include "../native/sunvox_lib/sunvox_lib/headers/sunvox.h"
#include "../native/bus_drive.h"
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <vector>

static void fixture(const char* path) {
    FILE* f = fopen(path, "wb"); assert(f);
    uint32_t frames = 48000, bytes = frames * 2, riff = 36 + bytes, fmt = 16, rate = 48000, byteRate = rate * 2;
    uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    fwrite("RIFF", 1, 4, f); fwrite(&riff, 4, 1, f); fwrite("WAVEfmt ", 1, 8, f);
    fwrite(&fmt, 4, 1, f); fwrite(&pcm, 2, 1, f); fwrite(&channels, 2, 1, f);
    fwrite(&rate, 4, 1, f); fwrite(&byteRate, 4, 1, f); fwrite(&align, 2, 1, f); fwrite(&bits, 2, 1, f);
    fwrite("data", 1, 4, f); fwrite(&bytes, 4, 1, f);
    for (uint32_t i = 0; i < frames; ++i) {
        const int16_t value = (int16_t)lround(16000 * sin(i * 6.283185307179586 * 440 / rate));
        fwrite(&value, 2, 1, f);
    }
    fclose(f);
}

static std::vector<float> render(const char* path, bool insert, float layerGain, float layerDist, float masterGain, float masterDist) {
    assert(sv_open_slot(0) == 0);
    sv_set_event_t(0, 1, 0);
    sv_volume(0, 256);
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
            sv_set_module_ctl_value(0, gain, 0, bus_gain_controller(bus ? masterGain : layerGain), 0);
            sv_set_module_ctl_value(0, dist, 0, 128, 0);
            sv_set_module_ctl_value(0, dist, 1, 9, 0);
            sv_set_module_ctl_value(0, dist, 2, bus_distortion_controller(bus ? masterDist : layerDist), 0);
            sv_set_module_ctl_value(0, dist, 3, 16, 0);
            sv_set_module_ctl_value(0, dist, 4, 44100, 0);
            sv_set_module_ctl_value(0, dist, 5, 0, 0);
            assert(sv_connect_module(0, previous, gain) == 0);
            assert(sv_connect_module(0, gain, dist) == 0);
            previous = dist;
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

int main() {
    assert(bus_gain_controller(0) == 256);
    assert(bus_gain_controller(INFINITY) == 256);
    assert(bus_gain_db(99) == 12 && bus_gain_db(-99) == -12);
    assert(bus_distortion_controller(-1) == 0 && bus_distortion_controller(2) == 256);
    const char* path = "/tmp/hypnopitch-bus-drive-fixture.wav";
    fixture(path);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK | SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_ONE_THREAD | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    const auto baseline = render(path, false, 0, 0, 0, 0);
    const auto neutral = render(path, true, 0, 0, 0, 0);
    assert(baseline == neutral); // New neutral buses preserve every output sample.
    const auto layer = render(path, true, 6, 0, 0, 0);
    const auto master = render(path, true, 0, 0, 6, 0);
    assert(layer == master);
    double energy = 0, gained = 0;
    for (size_t i = 4096; i < neutral.size() - 4096; ++i) {
        assert(isfinite(layer[i]));
        energy += neutral[i] * neutral[i]; gained += layer[i] * layer[i];
    }
    assert(energy > 0 && fabs(sqrt(gained / energy) - bus_gain_controller(6) / 256.0) < 1e-5);
    const auto driven = render(path, true, 12, 1, 0, 0);
    const auto cleanBoost = render(path, true, 12, 0, 0, 0);
    double difference = 0;
    for (size_t i = 0; i < driven.size(); ++i) {
        assert(isfinite(driven[i]));
        assert(fabs(driven[i]) <= 1.00001f);
        difference += fabs(driven[i] - cleanBoost[i]);
    }
    assert(difference > 10);
    assert(sv_deinit() == 0);
    remove(path);
    puts("Bus audio: neutral bit-exact; layer/master gain and saturation passed");
}
