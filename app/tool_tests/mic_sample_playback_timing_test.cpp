// Render the actual SunVox engine, not a mocked frequency formula.
// Link with the host SunVox static library and Apple audio frameworks.
#define SUNVOX_STATIC_LIB
#include "../native/sunvox_lib/sunvox_lib/headers/sunvox.h"
#include "../native/sunvox_sample_timing.h"
#include "../native/mic_neural_audio.h"
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <unistd.h>

extern "C" int sv_set_pattern_loop(int, int);
extern "C" int hypnopitch_mic_overwrite_column() { return -1; }
extern "C" int hypnopitch_cell_should_trigger(int, int, int, int, int) { return 1; }
extern "C" int hypnopitch_cell_should_sustain(int, int, int, int) { return 1; }

static constexpr int output_rate = 48000;
static constexpr double markers[] = {.25, 2, 10, 25};

static void wav(const char* path, const std::vector<float>& audio, uint32_t rate) {
    FILE* f = fopen(path, "wb"); assert(f);
    const uint32_t bytes = (uint32_t)audio.size() * 2, riff = bytes + 36, fmt = 16, byte_rate = rate * 2;
    const uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    auto put = [&](const void* p, size_t n) { assert(fwrite(p, 1, n, f) == n); };
    put("RIFF", 4); put(&riff, 4); put("WAVEfmt ", 8); put(&fmt, 4);
    put(&pcm, 2); put(&channels, 2); put(&rate, 4); put(&byte_rate, 4);
    put(&align, 2); put(&bits, 2); put("data", 4); put(&bytes, 4);
    for (float v : audio) { const int16_t sample = (int16_t)std::lround(v * 32767); put(&sample, 2); }
    assert(fclose(f) == 0);
}

enum Mode { Preview, Loop, Song };
static std::vector<float> render(const char* path, Mode mode, bool legacy = false, float pitch = 1) {
    assert(sv_open_slot(0) == 0);
    sv_volume(0, 256);
    const int module = sv_new_module(0, "Sampler", "Recorded WAV", 0, 0, 0);
    assert(module >= 0);
    assert((legacy ? sv_sampler_load(0, module, path, -1)
                   : sunvox_load_timed_sample(0, module, path, -1)) == 0);
    assert(sv_connect_module(0, module, 0) == 0);
    const int note = legacy ? 60 : sunvox_sample_note(pitch);
    if (mode != Preview) {
        // 256 sixteenth-note rows at 120 BPM = 32 s. Song's second section
        // starts there; Loop retriggers the same take at the same boundary.
        const int pattern = sv_new_pattern(0, -1, 0, 0, 1, 256, 0, "Section 1");
        assert(pattern >= 0);
        assert(sv_set_pattern_event(0, pattern, 0, 0, note, 128, module + 1, 0x1F, 120) == 0);
        if (mode == Loop) assert(sv_set_pattern_loop(0, pattern) == 0);
        else {
            const int next = sv_new_pattern(0, -1, 256, 0, 1, 256, 0, "Section 2");
            assert(next >= 0);
            assert(sv_set_pattern_event(0, next, 0, 0, note, 128, module + 1, 0, 0) == 0);
        }
    }
    float warm[960]{};
    assert(sv_audio_callback(warm, 480, 0, sv_get_ticks()) >= 0);
    if (mode == Preview) assert(sv_send_event(0, 0, note, 128, module + 1, 0, 0) == 0);
    else { assert(sv_rewind(0, 0) == 0); assert(sv_play(0) == 0); }
    std::vector<float> audio(output_rate * 64 * 2);
    // Variable subdivisions exercise scheduling independently of sample speed.
    int frame = 0;
    for (int block = 0; frame < output_rate * 64; ++block) {
        const int sizes[] = {128, 480, 1024, 257};
        const int n = std::min(sizes[block % 4], output_rate * 64 - frame);
        assert(sv_audio_callback(audio.data() + frame * 2, n, 0, sv_get_ticks()) >= 0);
        frame += n;
    }
    assert(sv_close_slot(0) == 0);
    return audio;
}

static double onset(const std::vector<float>& audio, double expected) {
    const int begin = std::max(0, (int)((expected - .05) * output_rate));
    const int end = std::min((int)audio.size() / 2, (int)((expected + 2) * output_rate));
    for (int i = begin; i < end; ++i)
        if (std::abs(audio[i * 2]) > .05f) return (double)i / output_rate;
    assert(false && "missing recorded marker"); return 0;
}

int main() {
    assert(sunvox_sample_note(1) == 61);
    assert(sunvox_sample_note(.5) == 49 && sunvox_sample_note(2) == 73);
    assert(sunvox_sample_note(0) == 61);
    assert(sv_init(nullptr, output_rate, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
        SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_ONE_THREAD | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    char directory[] = "/tmp/hypnopitch-mic-timing-XXXXXX";
    assert(mkdtemp(directory));
    const std::string path = std::string(directory) + "/take.wav";
    std::vector<float> capture(output_rate * 30);
    for (double t : markers)
        std::fill_n(capture.begin() + (int)(t * output_rate), output_rate / 100, .5f);
    const auto model16 = mic_neural_downsample(capture.data(), (uint32_t)capture.size());
    for (uint32_t rate : {16000u, 44100u, 48000u}) {
        // DTLN output rate, NKF -> Vocals conversion, and wideband output.
        const auto audio = rate == 48000 ? capture : mic_neural_resample(
            model16.data(), (uint32_t)model16.size(), 16000, rate);
        assert(audio.size() == rate * 30);
        wav(path.c_str(), audio, rate);
        const auto old = render(path.c_str(), Preview, true);
        const double early = onset(old, .25) - .25, late = onset(old, 25) - 25;
        printf("%u Hz legacy: offset at .25s=%+.3fms; 25s=%+.3fms; growth=%+.3fms\n",
            rate, early * 1000, late * 1000, (late - early) * 1000);
        assert(early > .010 && early < .020 && late > 1.4 && late < 1.6);
        for (Mode mode : {Preview, Loop, Song}) {
            const auto fixed = render(path.c_str(), mode);
            double worst = 0;
            for (int pass = 0; pass < (mode == Preview ? 1 : 2); ++pass)
                for (double t : markers) {
                    const double expected = pass * 32 + t;
                    const double error = onset(fixed, expected) - expected;
                    worst = std::max(worst, std::abs(error));
                    assert(std::abs(error) < .0006); // <0.6ms even at 25s, including SRC/engine rounding.
                }
            printf("%u Hz %s: worst marker offset %.3fms\n", rate,
                mode == Preview ? "preview" : mode == Loop ? "Loop (2 passes)" : "Song (2 sections)", worst * 1000);
        }
        for (float pitch : {.5f, 2.f}) {
            const auto pitched = render(path.c_str(), Preview, false, pitch);
            // At half speed 16kHz, fixed-point playback accumulates up to 3ms over 50s.
            for (double t : markers) assert(std::abs(onset(pitched, t / pitch) - t / pitch) < .004);
        }
    }
    assert(sv_deinit() == 0);
    assert(remove(path.c_str()) == 0 && rmdir(directory) == 0);
    puts("Recorded WAV timing: legacy drift reproduced; native pitch/load policy passes.");
}
