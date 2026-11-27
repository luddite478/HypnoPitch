#define SUNVOX_STATIC_LIB
#include "../native/sunvox_lib/sunvox_lib/headers/sunvox.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <vector>

static int recording_column = -1;
extern "C" int hypnopitch_mic_overwrite_column() { return recording_column; }
extern "C" int hypnopitch_cell_should_sustain(int, int, int, int) { return 1; }
extern "C" int hypnopitch_cell_should_trigger(int, int track, int, int, int) {
    return track != recording_column;
}

static void fixture(const char* path) {
    FILE* file = fopen(path, "wb"); assert(file);
    const uint32_t frames = 96000, bytes = frames * 2, riff = 36 + bytes, fmt = 16, rate = 48000, byte_rate = rate * 2;
    const uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    fwrite("RIFF", 1, 4, file); fwrite(&riff, 4, 1, file); fwrite("WAVEfmt ", 1, 8, file);
    fwrite(&fmt, 4, 1, file); fwrite(&pcm, 2, 1, file); fwrite(&channels, 2, 1, file);
    fwrite(&rate, 4, 1, file); fwrite(&byte_rate, 4, 1, file); fwrite(&align, 2, 1, file); fwrite(&bits, 2, 1, file);
    fwrite("data", 1, 4, file); fwrite(&bytes, 4, 1, file);
    for (uint32_t i = 0; i < frames; ++i) {
        const int16_t sample = (int16_t)lround(8000 * sin(i * 6.283185307179586 * 440 / rate));
        fwrite(&sample, 2, 1, file);
    }
    fclose(file);
}

static std::vector<float> render(const char* path, bool with_old_take) {
    recording_column = -1;
    assert(sv_open_slot(0) == 0);
    sv_volume(0, 256);
    const int sampler = sv_new_module(0, "Sampler", "Shared sample", 0, 0, 0);
    assert(sampler >= 0 && sv_sampler_load(0, sampler, path, -1) == 0);
    assert(sv_connect_module(0, sampler, 0) == 0);
    const int pattern = sv_new_pattern(0, -1, 0, 0, 2, 16, 0, "Recording column");
    assert(pattern >= 0);
    assert(sv_set_pattern_event(0, pattern, 1, 0, 61, 80, sampler + 1, 0, 0) == 0);
    if (with_old_take) {
        for (int line : {0, 2, 4, 6})
            assert(sv_set_pattern_event(0, pattern, 0, line, 61, 80, sampler + 1, 0, 0) == 0);
    }
    float warm[1024 * 2]{};
    sv_audio_callback(warm, 1024, 0, sv_get_ticks());
    assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
    std::vector<float> audio(48000 * 2);
    for (int frame = 0; frame < 48000; frame += 480) {
        if (frame == 4800) recording_column = 0; // Live REC with an old voice still playing.
        if (frame == 31200) recording_column = -1; // REC off: ordinary later triggers resume.
        assert(sv_audio_callback(audio.data() + frame * 2, 480, 0, sv_get_ticks()) >= 0);
    }
    assert(sv_close_slot(0) == 0);
    return audio;
}

int main() {
    const char* path = "/tmp/hypnopitch-overwrite-voice.wav";
    fixture(path);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK | SV_INIT_FLAG_AUDIO_FLOAT32 |
        SV_INIT_FLAG_ONE_THREAD | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    const auto other_column = render(path, false);
    const auto overwritten = render(path, true);
    double during_error = 0, other_energy = 0, resumed_difference = 0;
    for (int frame = 9600; frame < 28800; ++frame) {
        during_error += std::abs(overwritten[frame * 2] - other_column[frame * 2]);
        other_energy += other_column[frame * 2] * other_column[frame * 2];
    }
    for (int frame = 40000; frame < 45000; ++frame)
        resumed_difference += std::abs(overwritten[frame * 2] - other_column[frame * 2]);
    assert(other_energy > 1);
    assert(during_error < .001); // Shared sampler remains audible in the other column.
    assert(resumed_difference > 1);
    assert(sv_deinit() == 0);
    remove(path);
    puts("Mic audio: old tail stops, recording-column retriggers stay silent, shared samples in other columns survive, REC-off restores triggers");
}
