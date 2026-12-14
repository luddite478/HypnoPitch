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

static std::vector<float> read_wav(const std::string& path, int64_t expected_frames) {
    ma_decoder decoder{};
    assert(ma_decoder_init_file(path.c_str(), nullptr, &decoder) == MA_SUCCESS);
    assert(decoder.outputSampleRate == 48000 && decoder.outputChannels == 2);
    assert(decoder.outputFormat == ma_format_f32);
    ma_uint64 length = 0;
    assert(ma_decoder_get_length_in_pcm_frames(&decoder, &length) == MA_SUCCESS);
    assert(length >= (ma_uint64)expected_frames);
    std::vector<float> samples(length * 2);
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
        g_master_final_amp = sv_new_module(0, "Amplifier", "MasterFinalOut", 0, 0, 0);
        assert(g_master_final_amp > 0);
        for (int sampler : song.modules) {
            assert(sv_disconnect_module(0, sampler, 0) == 0);
            assert(sv_connect_module(0, sampler, g_master_final_amp) == 0);
        }
        assert(sv_connect_module(0, g_master_final_amp, 0) == 0);
        assert(sv_stop_async(0) == 0);
        assert(sv_unlock_slot(0) == 0);
        song.render(1024, 1024);
        g_sequencer_playing = 0;
        g_audio_device_initialized = 1;
        g_playback_state.song_mode = 0;
        g_playback_state.current_section = 1;
        const auto generation = playback_render_generation();
        assert(playback_render_wav((root + "/missing/output.wav").c_str(), generation) == -3);
        constexpr int song_frames = 4 * 48000;
        const auto rendered = playback_render_wav(output.c_str(), generation);
        assert(rendered >= song_frames && rendered < song_frames + 4800);
        const auto pcm = read_wav(output, rendered);
        assert(std::any_of(pcm.begin(), pcm.end(), [](float value) { return value != 0; }));
        assert(playback_render_wav(output.c_str(), generation) == rendered);
        assert(read_wav(output, rendered) == pcm);
        table_set_section_fades(0, 400, 400, 0);
        table_set_section_fades(1, 0, 400, 0);
        const auto faded_frames = playback_render_wav(output.c_str(), generation);
        assert(faded_frames == song_frames);
        const auto faded = read_wav(output, faded_frames);
        const auto energy = [](const std::vector<float>& samples, int start, int count) {
            double sum = 0;
            for (int i = start * 2; i < (start + count) * 2; ++i)
                sum += samples[i] * samples[i];
            return sum;
        };
        // Section zero has two one-second passes. The envelope spans both passes.
        assert(energy(faded, 100, 1200) < .02 * energy(pcm, 100, 1200));
        assert(energy(faded, 48000, 1200) > .9 * energy(pcm, 48000, 1200));
        assert(energy(faded, 94500, 1200) < .02 * energy(pcm, 94500, 1200));
        assert(energy(faded, 190500, 1200) < .02 * energy(pcm, 190500, 1200));
        assert(energy(faded, 192000, 1024) < 1e-5);
        table_set_section_fades(0, 0, 0, 0);
        table_set_section_fades(1, 0, 0, 0);
        table_set_section_volume(0, 50, 0);
        const auto half_volume_frames = playback_render_wav(output.c_str(), generation);
        const auto half_volume = read_wav(output, half_volume_frames);
        assert(std::abs(energy(half_volume, 24000, 1200) /
            energy(pcm, 24000, 1200) - .25) < .01);
        assert(std::abs(energy(half_volume, 120000, 1200) /
            energy(pcm, 120000, 1200) - 1.0) < .01);
        table_set_section_volume(0, 100, 0);

        assert(sv_lock_slot(0) == 0);
        const int delay = sv_new_module(0, "Delay", "Export Tail", 0, 0, 0);
        assert(delay > 0 && sv_connect_module(0, g_master_final_amp, delay) == 0);
        assert(sv_connect_module(0, delay, 0) == 0);
        assert(sv_set_module_ctl_value_now(0, delay, SV_DELAY_CTL_DRY, 0, 0) == 0);
        assert(sv_set_module_ctl_value_now(0, delay, SV_DELAY_CTL_WET, 256, 0) == 0);
        assert(sv_set_module_ctl_value_now(0, delay, SV_DELAY_CTL_UNIT, 1, 0) == 0);
        assert(sv_set_module_ctl_value_now(0, delay, SV_DELAY_CTL_LEFT, 500, 0) == 0);
        assert(sv_set_module_ctl_value_now(0, delay, SV_DELAY_CTL_RIGHT, 500, 0) == 0);
        assert(sv_set_module_ctl_value_now(0, delay, SV_DELAY_CTL_FEEDBACK, 0, 0) == 0);
        assert(sv_unlock_slot(0) == 0);

        const auto short_tail = playback_render_wav(output.c_str(), generation);
        assert(short_tail >= song_frames + 23520 && short_tail < song_frames + 24480);
        const auto short_pcm = read_wav(output, short_tail);
        assert(energy(short_pcm, song_frames + 19200, 2400) > .1);

        assert(sv_lock_slot(0) == 0);
        assert(sv_set_module_ctl_value_now(0, delay, SV_DELAY_CTL_FEEDBACK, 24576, 0) == 0);
        assert(sv_unlock_slot(0) == 0);
        constexpr int capped_frames = song_frames + 2 * 48000;
        const auto capped = playback_render_wav(output.c_str(), generation);
        assert(capped == capped_frames);
        const auto capped_pcm = read_wav(output, capped);
        assert(capped_pcm.size() == capped_frames * 2);
        assert(energy(capped_pcm, capped_frames - 24000, 4800) > .1);
        assert(energy(capped_pcm, capped_frames - 4800, 4800) <
            .03 * energy(capped_pcm, capped_frames - 24000, 4800));
        assert(capped_pcm[capped_frames * 2 - 2] == 0.f && capped_pcm.back() == 0.f);

        playback_cancel_render();
        assert(playback_render_wav(output.c_str(), generation) == -2);
        assert(g_playback_state.current_section == 1 && g_playback_state.song_mode == 0);
        assert(!g_offline_rendering && !device_started && sv_end_of_song(0) == 1);
        assert(playback_start(120, 0) == 0 && device_started);
        assert(song.render(4800, 257) > .1 && sv_end_of_song(0) == 0);
        assert(sunvox_wrapper_get_loop_mode_pass() == 0);
        song.render(48000, 257);
        assert(sunvox_wrapper_get_loop_mode_pass() == 1);
        song.render(48000, 257);
        assert(sunvox_wrapper_get_loop_mode_pass() == 2);
        assert(sv_end_of_song(0) == 0);
        switch_to_section_immediate(1);
        assert(sunvox_wrapper_get_loop_mode_pass() == 0);

        playback_set_section_loops_num(1, 8);
        playback_set_mode(1);
        assert(playback_start(120, table_get_section_start_step(1)) == 0);
        song.render(168000, 257);
        poll_playback_once();
        assert(g_playback_state.current_section == 1);
        assert(g_playback_state.current_section_loop == 3);
        playback_stop();
        assert(g_playback_state.is_playing == 0);
        assert(g_playback_state.current_section_loop == 0);

        // A three-pass cycle applies long fades only to its outer passes.
        playback_set_section_loops_num(0, 3);
        table_set_section_fades(0, 2000, 2000, 0);
        playback_set_mode(0);
        switch_to_section_immediate(0);
        assert(playback_start(120, 0) == 0);
        const auto render_pass_edges = [&song]() {
            song.render(2400, 257);
            const float start = g_section_fade.gain;
            song.render(43200, 257);
            const float end = g_section_fade.gain;
            song.render(2400, 257);
            return std::make_pair(start, end);
        };
        const auto first_pass = render_pass_edges();
        const auto middle_pass = render_pass_edges();
        const auto last_pass = render_pass_edges();
        const auto wrapped_pass = render_pass_edges();
        assert(middle_pass.first == 1 && middle_pass.second == 1);
        assert(first_pass.first < .02f && first_pass.second > .98f);
        assert(last_pass.first > .98f && last_pass.second < .02f);
        assert(wrapped_pass.first < .02f && wrapped_pass.second > .98f);
        table_set_section_fades(0, 0, 0, 0);

        playback_stop();
        table_clear_all_cells();
        table_set_cell_ex(table_get_section_start_step(1), 0, 1, .5, 1, .5, 0, 0);
        for (const int destination : {0, 2, 4}) {
            const int count = table_get_sections_count();
            const int source = count - 1;
            const int source_start = table_get_section_start_step(source);
            table_set_section_volume(source, 63, 0);
            table_set_section_fades(source, 90, 250, 0);
            const auto source_cell = *table_get_cell(source_start, 0);
            assert(table_insert_section_copy(source, destination, 0) == 1);
            const auto* table = table_get_state_ptr();
            assert(table->sections_count == count + 1);
            assert(table->sections[destination].volume_percent == 63);
            assert(table->sections[destination].fade_in_ms == 90);
            assert(table->sections[destination].fade_out_ms == 250);
            assert(g_playback_state.sections_loops_num_storage[destination] == 8);
            const auto* inserted = table_get_cell(table->sections[destination].start_step, 0);
            assert(inserted->sample_slot == source_cell.sample_slot);
            assert(inserted->settings.volume == source_cell.settings.volume);
            assert(sv_get_pattern_lines(0, g_section_patterns[destination]) ==
                table->sections[destination].num_steps);
        }
    }
    unlink(first.c_str()); unlink(second.c_str()); unlink(output.c_str()); rmdir(directory);
    puts("Offline WAV export: Song repeats, fades, effect tails, repeatability, cancellation, write failure, and playback recovery passed");
}
