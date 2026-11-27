#define SUNVOX_STATIC_LIB
#include "../native/sunvox_lib/sunvox_lib/headers/sunvox.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <vector>

static bool cells[16][2], loaded = true;
extern "C" int hypnopitch_mic_overwrite_column() { return -1; }
extern "C" int hypnopitch_cell_should_trigger(int, int track, int line, int, int) {
    if (track < 0 || track >= 2 || line < 0 || line >= 16) return 1;
    return loaded && cells[line][track];
}
extern "C" int hypnopitch_cell_should_sustain(int, int track, int line, int) {
    if (track < 0 || track >= 2) return 1;
    return loaded && line >= 0 && line < 16 && cells[line][track];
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
        const int16_t value = (int16_t)lround(8000 * sin(i * 6.283185307179586 * 440 / rate));
        fwrite(&value, 2, 1, file);
    }
    fclose(file);
}

// 0: both voices, 1: delete playing cell, 2: only other column,
// 3: delete an unrelated/inactive row, 4: unload the shared bank slot.
static std::vector<float> render(const char* path, int scenario) {
    loaded = true;
    for (auto& row : cells) for (auto& cell : row) cell = false;
    cells[0][0] = scenario != 2; cells[0][1] = true;
    cells[4][0] = scenario == 3;
    assert(sv_open_slot(0) == 0);
    sv_volume(0, 256);
    const int sampler = sv_new_module(0, "Sampler", "Shared", 0, 0, 0);
    assert(sampler >= 0 && sv_sampler_load(0, sampler, path, -1) == 0);
    assert(sv_connect_module(0, sampler, 0) == 0);
    const int pattern = sv_new_pattern(0, -1, 0, 0, 2, 16, 0, "Delete live cell");
    assert(pattern >= 0);
    for (int col = 0; col < 2; ++col)
        assert(sv_set_pattern_event(0, pattern, col, 0, 61, 80, sampler + 1, 0, 0) == 0);
    if (scenario == 3)
        assert(sv_set_pattern_event(0, pattern, 0, 4, 61, 80, sampler + 1, 0, 0) == 0);
    float warm[2048]{};
    sv_audio_callback(warm, 1024, 0, sv_get_ticks());
    assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
    std::vector<float> audio(48000 * 2);
    for (int frame = 0; frame < 48000; frame += 480) {
        if (frame == 4800) {
            if (scenario == 1) cells[0][0] = false;
            if (scenario == 3) cells[4][0] = false;
            if (scenario == 4) loaded = false;
        }
        assert(sv_audio_callback(audio.data() + frame * 2, 480, 0, sv_get_ticks()) >= 0);
    }
    assert(sv_close_slot(0) == 0);
    return audio;
}

int main() {
    const char* path = "/tmp/hypnopitch-delete-playing-cell.wav";
    fixture(path);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK | SV_INIT_FLAG_AUDIO_FLOAT32 |
        SV_INIT_FLAG_ONE_THREAD | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    const auto both = render(path, 0);
    const auto deleted = render(path, 1);
    const auto other = render(path, 2);
    const auto inactive = render(path, 3);
    const auto unloaded = render(path, 4);
    double surviving_energy = 0;
    for (int frame = 9600; frame < 48000; ++frame) {
        assert(std::abs(deleted[frame * 2] - other[frame * 2]) < 1e-7);
        assert(inactive[frame * 2] == both[frame * 2]);
        assert(std::abs(unloaded[frame * 2]) < 1e-7);
        surviving_energy += other[frame * 2] * other[frame * 2];
    }
    assert(surviving_energy > 1);
    assert(sv_deinit() == 0);
    remove(path);
    puts("Delete audio: playing cell stops; shared sample elsewhere survives; inactive deletion is inaudible; bank unload silences its voices");
}
