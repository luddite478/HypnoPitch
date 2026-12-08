// Device-free export through the production transport and miniaudio WAV writer.
#define HP_REAL_WAV_DECODER
#define main mic_song_regression_main
#include "mic_song_playback_test.cpp"
#undef main

static bool device_started = true;
extern "C" ma_bool32 ma_device_is_started(const ma_device*) { return device_started; }
extern "C" ma_result ma_device_stop(ma_device*) { device_started = false; return MA_SUCCESS; }
extern "C" ma_result ma_device_start(ma_device*) { device_started = true; return MA_SUCCESS; }
extern "C" int recording_is_active() { return 0; }

static std::vector<int16_t> read_wav(const std::string& path, int64_t expected_frames) {
    ma_decoder decoder{};
    assert(ma_decoder_init_file(path.c_str(), nullptr, &decoder) == MA_SUCCESS);
    assert(decoder.outputSampleRate == 48000 && decoder.outputChannels == 2);
    assert(decoder.outputFormat == ma_format_s16);
    ma_uint64 length = 0;
    assert(ma_decoder_get_length_in_pcm_frames(&decoder, &length) == MA_SUCCESS);
    assert(length == (ma_uint64)expected_frames);
    std::vector<int16_t> samples(length * 2);
    ma_uint64 count = 0;
    assert(ma_decoder_read_pcm_frames(&decoder, samples.data(), length, &count) == MA_SUCCESS);
    assert(count == length);
    ma_decoder_uninit(&decoder);
    return samples;
}

int main() {
    char directory[] = "/tmp/hp-offline-render-test.XXXXXX";
    assert(mkdtemp(directory));
    const std::string root = directory;
    const auto first = root + "/first.wav", second = root + "/second.wav";
    const auto output = root + "/output.wav";
    wav(first.c_str(), 192000, 440);
    wav(second.c_str(), 192000, 660);
    {
        Song song(first.c_str(), second.c_str(), true);
        assert(sv_lock_slot(0) == 0);
        assert(sv_stop_async(0) == 0);
        assert(sv_unlock_slot(0) == 0);
        song.render(1024, 1024);
        g_sequencer_playing = 0;
        g_audio_device_initialized = 1;
        g_playback_state.song_mode = 0;
        g_playback_state.current_section = 1;
        const auto generation = playback_render_generation();
        assert(playback_render_wav((root + "/missing/output.wav").c_str(), generation) == -3);
        const auto rendered = playback_render_wav(output.c_str(), generation);
        assert(rendered > 192000 && rendered < 400000);  // Four seconds plus the tail.
        const auto pcm = read_wav(output, rendered);
        assert(std::any_of(pcm.begin(), pcm.end(), [](int16_t value) { return value != 0; }));
        assert(playback_render_wav(output.c_str(), generation) == rendered);
        assert(read_wav(output, rendered) == pcm);
        playback_cancel_render();
        assert(playback_render_wav(output.c_str(), generation) == -2);
        assert(g_playback_state.current_section == 1 && g_playback_state.song_mode == 0);
        assert(!g_offline_rendering && !device_started && sv_end_of_song(0) == 1);
        assert(playback_start(120, 0) == 0 && device_started);
        assert(song.render(4800, 257) > .1 && sv_end_of_song(0) == 0);
    }
    unlink(first.c_str()); unlink(second.c_str()); unlink(output.c_str()); rmdir(directory);
    puts("Offline WAV export: Song repeats and saved mic audio, repeatability, cancellation, write failure, and playback recovery passed");
}
