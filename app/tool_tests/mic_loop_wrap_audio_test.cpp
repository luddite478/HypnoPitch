// Render actual one-shot Sampler boundaries at every microphone output rate.
#define SUNVOX_STATIC_LIB
#include "../native/sunvox_lib/sunvox_lib/headers/sunvox.h"
#include "../native/sunvox_sample_timing.h"
#include "../native/mic_recording_timing.h"
#include <cassert>
#include <cstdio>
#include <unistd.h>
#include <vector>
extern "C" int hypnopitch_mic_overwrite_column() { return -1; }
extern "C" int hypnopitch_cell_should_trigger(int, int, int, int, int) { return 1; }
extern "C" int hypnopitch_cell_should_sustain(int, int, int, int) { return 1; }
static constexpr int output_rate = 48000;
static void wav(const char* path, const std::vector<float>& audio, uint32_t rate) {
    FILE* file = fopen(path, "wb"); assert(file);
    const uint32_t bytes = (uint32_t)audio.size() * 2, riff = bytes + 36, fmt = 16, byte_rate = rate * 2;
    const uint16_t pcm = 1, mono = 1, align = 2, bits = 16;
    auto put = [&](const void* p, size_t n) { assert(fwrite(p, 1, n, file) == n); };
    put("RIFF", 4); put(&riff, 4); put("WAVEfmt ", 8); put(&fmt, 4);
    put(&pcm, 2); put(&mono, 2); put(&rate, 4); put(&byte_rate, 4);
    put(&align, 2); put(&bits, 2); put("data", 4); put(&bytes, 4);
    for (float value : audio) { const int16_t sample = (int16_t)lround(value * 32767); put(&sample, 2); }
    assert(fclose(file) == 0);
}

static std::vector<float> render_short_loop(const char* path) {
    assert(sv_open_slot(0) == 0);
    sv_volume(0, 256);
    const int sampler = sv_new_module(0, "Sampler", "Loop take", 0, 0, 0);
    assert(sampler >= 0 && sunvox_load_timed_sample(0, sampler, path, -1) == 0);
    assert(sv_connect_module(0, sampler, 0) == 0);
    const int pattern = sv_new_pattern(0, -1, 0, 0, 1, 16, 0, "Loop");
    assert(sv_set_pattern_event(0, pattern, 0, 0, 61, 128, sampler + 1, 0x1F, 120) == 0);
    assert(sv_set_pattern_loop(0, pattern) == 0);
    float warm[960]{}; sv_audio_callback(warm, 480, 0, sv_get_ticks());
    assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
    std::vector<float> audio(output_rate * 6 * 2);
    for (int frame = 0; frame < output_rate * 6;) {
        const int n = std::min(257, output_rate * 6 - frame);
        assert(sv_audio_callback(audio.data() + frame * 2, n, 0, sv_get_ticks()) >= 0);
        frame += n;
    }
    sv_close_slot(0);
    return audio;
}

static float boundary_jump(const std::vector<float>& audio) {
    float jump = 0;
    for (int pass = 1; pass <= 2; ++pass)
        for (int frame = pass * output_rate * 2 - 200; frame < pass * output_rate * 2 + 400; ++frame)
            jump = std::max(jump, std::abs(audio[frame * 2] - audio[(frame - 1) * 2]));
    return jump;
}

int main() {
    assert(sv_init(nullptr, output_rate, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
        SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_ONE_THREAD | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
#ifdef __ANDROID__
    const char* path = "mic-wrap-test.wav";
#else
    const char* path = "/tmp/hypnopitch-mic-wrap-test.wav";
#endif
    for (uint32_t rate : {16000u, 44100u, 48000u}) {
        const uint32_t frames = rate * 2, context = rate / 10;
        std::vector<float> source(frames + context * 2), take(frames);
        for (size_t i = 0; i < source.size(); ++i)
            source[i] = .3f + .1f * std::sin(i * 6.283185307179586 * 183.7 / rate);
        for (uint32_t rotation : {0u, rate * 7 / 10}) {
            assert(mic_cassette_rotate(take.data(), source.data(), source.size(), context,
                frames, rotation, rate / 200));
            wav(path, take, rate);
            const float old_jump = boundary_jump(render_short_loop(path));
            auto faded = take;
            for (uint32_t i = 0; i < frames; ++i) faded[i] *= mic_edge_gain(i, frames, rate);
            wav(path, faded, rate);
            const float fixed_jump = boundary_jump(render_short_loop(path));
            printf("%u Hz rotation %u: waveform join %.6f, one-shot wrap %.6f, faded wrap %.6f\n",
                rate, rotation, std::abs(take.back() - take.front()), old_jump, fixed_jump);
            if (rate != 48000) assert(old_jump > .1f); // Reproduces the audible regression.
            assert(fixed_jump < .003f);
            assert(faded.size() == frames && faded.front() == 0 && faded.back() == 0);
            for (uint32_t i = rate / 200; i + rate / 200 < frames; ++i)
                assert(faded[i] == take[i]);
        }
    }
    unlink(path); sv_deinit();
}
