// Reuse the real engine/production transport fixture and audio assets.
#define main mic_song_regression_main
#include "mic_song_playback_test.cpp"
#undef main
#include <random>

static int device_resumes = 0;
extern "C" ma_result ma_device_start(ma_device*) { ++device_resumes; return MA_SUCCESS; }

static std::vector<float> capture(Song& song, int frames, int block) {
    (void)song;
    std::vector<float> audio(frames * 2);
    for (int at = 0; at < frames;) {
        const int count = std::min(block, frames - at);
        assert(sv_audio_callback(audio.data() + at * 2, count, 0, sv_get_ticks()) >= 0);
        at += count;
    }
    for (float value : audio) assert(std::isfinite(value));
    return audio;
}

static void clean_samplers(const Song& song) {
    (void)song;
    assert(sv_lock_slot(0) == 0);
    std::vector<int> cleaned;
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
        for (int slot = 0; slot < 2; ++slot) {
            const int module = g_sampler_modules[layer][slot];
            if (std::find(cleaned.begin(), cleaned.end(), module) != cleaned.end()) continue;
            assert(sv_send_event(0, 0, NOTECMD_CLEAN_MODULE, 0, module + 1, 0, 0) == 0);
            cleaned.push_back(module);
        }
    assert(sv_unlock_slot(0) == 0);
}

static double difference(const std::vector<float>& actual, const std::vector<float>& expected) {
    assert(actual.size() == expected.size());
    double error = 0;
    // Ignore only the old voice's documented 5 ms smoothing and any note-on
    // anticlick ramp. The remaining signal must equal an isolated target take.
    for (size_t index = actual.size() / 2; index < actual.size(); ++index)
        error = std::max(error, (double)fabsf(actual[index] - expected[index]));
    return error;
}

static void random_bursts(const char* first, const char* second, bool song_mode, uint32_t seed,
                          bool capacity = false, bool concurrent = false, bool mixed = false) {
    const int sections = capacity ? MAX_SECTIONS : 8;
    Song song(first, second, false, true, false, true,
        capacity ? std::vector<int>(MAX_SECTIONS, 32) : std::vector<int>{16, 24, 1, 32, 3, 64, 17, 8},
        song_mode, capacity);
    g_audio_device_initialized = 1;
    table_clear_all_cells();
    if (mixed) sample_bank_get_sample(0)->mic_mode = 2;
    for (int section = 0; section < sections; ++section) {
        if (section == 2 || section == 7) continue; // Empty destinations.
        table_set_cell_ex(song.starts[section], 0, section % 2,
            .25f * (section % 4 + 1), 1, .5f, 0, 0);
        if (section % 3 == 0)
            table_set_cell_ex(song.starts[section], 1, (section + 1) % 2,
                .3f, 1, .5f, 0, 0);
        if (mixed) {
            table_clear_cell(song.starts[section], 0, 0);
            table_clear_cell(song.starts[section], 1, 0);
            const bool mic = section % 2 == 0;
            table_set_cell_ex(song.starts[section], 0, mic ? 0 : 1,
                .25f * (section % 4 + 1), 1, .5f, 0, mic ? 1 : 0);
            if (mic) assert(table_set_mic_cell_metadata(song.starts[section], 0,
                (section % 3) * 48000, 2, 96000) == 0);
            table_set_cell_ex(song.starts[section], 1, 1, .2f, 1, .5f, 0, 0);
        }
        if (capacity) {
            for (int col = 0; col < MAX_SEQUENCER_COLS; ++col)
                table_set_cell_ex(song.starts[section], col, (section + col) % 2,
                    .02f * (section % 4 + 1), 1, .5f, 0, 0);
        }
    }
    song.render(480, 480);
    std::vector<std::vector<float>> expected(sections);
    for (int section = 0; section < sections; ++section) {
        clean_samplers(song);
        switch_to_section(section);
        expected[section] = capture(song, 4800, 257);
    }
    std::mt19937 random(seed);
    int requests = 0;
    const int resumes_before = device_resumes;
    const uint32_t fade_before = g_stop_fade_generation;
    std::atomic<bool> running{true};
    std::mutex hardware_owner;
    std::thread renderer;
    if (concurrent) renderer = std::thread([&] {
        while (running.load()) {
            {
                std::lock_guard<std::mutex> owner(hardware_owner);
                song.render(257, 257);
            }
            std::this_thread::sleep_for(std::chrono::microseconds(100));
        }
    });
    for (int batch = 0; batch < 100; ++batch) {
        const int burst = 1 + random() % 24;
        int target = 0;
        for (int request = 0; request < burst; ++request) {
            const int raw = (int)(random() % (sections + 4)) - 2;
            target = std::max(0, std::min(sections - 1, raw));
            // Exercise all FFI exports: callers can have a cached mode/playing
            // projection, so the native command must select the correct path.
            switch (random() % 3) {
                case 0: switch_to_section(raw); break;
                case 1: switch_to_section_immediate(raw); break;
                default: switch_to_section_seamless_song_mode(raw); break;
            }
            ++requests;
        }
        std::unique_lock<std::mutex> verifier(hardware_owner, std::defer_lock);
        if (concurrent) {
            verifier.lock();
            // Make the final choice with the same exclusive-render commit as
            // the burst, then hand rendering to the verifier at a known origin.
            switch_to_section(target);
        }
        const int blocks[] = {64, 127, 257, 480, 1024, 2048};
        const auto audio = capture(song, 4800, blocks[random() % 6]);
        const double error = difference(audio, expected[target]);
        if (error > 1e-5 || !g_sequencer_playing) {
            fprintf(stderr, "random mode=%d seed=%u batch=%d requests=%d target=%d error=%g playing=%d\n",
                song_mode, seed, batch, requests, target, error, g_sequencer_playing);
            assert(false && "random navigation changed the target audio or stopped transport");
        }
        poll_playback_once();
        assert(g_playback_state.current_section == target &&
            "delayed cursor overwrote the most recent section request");
        assert(g_playback_state.current_section_loop == 0);
    }
    running.store(false);
    if (renderer.joinable()) renderer.join();
    assert(device_resumes == resumes_before && g_stop_fade_generation == fade_before &&
        "section navigation must not restart hardware or spawn stop fades");
    stop_fade_cancel_and_restore_unity();
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    g_audio_device_initialized = 0;
    printf("Random mode=%s seed=%u capacity=%d concurrent=%d mixed=%d: %d requests, 100 destinations match isolated audio\n",
        song_mode ? "Song" : "Loop", seed, capacity, concurrent, mixed, requests);
}

static void stopped_and_end_seeks(const char* first, const char* second) {
    Song song(first, second, false);
    song.render(192000 + 4800, 257); // Both two-second sections have ended.
    assert(sv_end_of_song(0) == 1 && g_sequencer_playing == 1);
    switch_to_section(0); // UI still considers transport running at this instant.
    assert(song.render(4800, 257) > 1 && sunvox_wrapper_cell_source_frame(0, 0) >= 4500);
    sv_stop(0); song.render(4800, 257); g_sequencer_playing = 0;
    for (int request = 0; request < 1000; ++request) switch_to_section(request % 2);
    const double energy = song.render(4800, 257);
    assert(g_current_step == -1 && !g_sequencer_playing && sv_end_of_song(0) == 1);
    assert(energy < 1e-8);
    puts("Song end request resumes its target; 1000 stopped selections stay stopped and silent");
}

static void stopped_cell_preview(const char* first, const char* second) {
    Song song(first, second, false, true, false, true);
    assert(sv_lock_slot(0) == 0);
    g_master_final_amp = sv_new_module(0, "Amplifier", "MasterFinalOut", 0, 0, 0);
    assert(g_master_final_amp > 0 && sv_connect_module(0, g_master_final_amp, 0) == 0);
    for (int sampler : song.modules) {
        assert(sv_disconnect_module(0, sampler, 0) == 0);
        assert(sv_connect_module(0, sampler, g_master_final_amp) == 0);
    }
    assert(sv_unlock_slot(0) == 0);
    assert(song.render(4800, 257) > 1);

    playback_stop();
    assert(sunvox_preview_cell(0, 0, 1.f, 1.f, .5f) == 0);
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(2);
    while (playback_stop_fade_is_active()) {
        assert(std::chrono::steady_clock::now() < deadline);
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    poll_playback_once(); // Stop is still queued until the renderer runs.
    assert(song.render(4800, 257) < 1e-8);
    poll_playback_once();
    assert(song.render(4800, 257) > 1);
    assert(!g_sequencer_playing && g_current_step == -1 && sv_end_of_song(0) == 1);

    sunvox_preview_stop();
    assert(song.render(4800, 257) < 1e-8);
    assert(sunvox_preview_cell(0, 0, 1.f, .5f, .5f) == 0);
    assert(song.render(4800, 257) > .1 && sv_end_of_song(0) == 1);
    sunvox_preview_stop();

    table_set_section_fades(1, 0, 400, 0);
    g_audio_device_initialized = 1;
    assert(playback_start(120, 0) == 0);
    song.render(200000, 257);
    assert(sv_end_of_song(0) == 1);
    for (int i = 0; i < 3; ++i) poll_playback_once();
    assert(!g_sequencer_playing);
    assert(sunvox_preview_cell(8, 0, 1.f, 1.f, .5f) == 0);
    assert(song.render(4800, 257) > 1 && sv_end_of_song(0) == 1);
    sunvox_preview_stop();
    g_audio_device_initialized = 0;
    puts("Cell audition works during the Stop fade, after Stop, and after a faded Song ending");
}

static void fade_cancellation(const char* first, const char* second) {
    Song song(first, second, false);
    song.render(480, 480);
    sv_lock_slot(0);
    g_master_final_amp = sv_new_module(0, "Amplifier", "Fade generation", 0, 0, 0);
    sv_unlock_slot(0);
    for (int iteration = 0; iteration < 10; ++iteration) {
        pthread_mutex_lock(&g_stop_fade_mutex);
        g_stop_fade_in_progress = 1;
        const uint32_t generation = ++g_stop_fade_generation;
        pthread_mutex_unlock(&g_stop_fade_mutex);
        auto* args = (StopFadeThreadArgs*)malloc(sizeof(StopFadeThreadArgs));
        args->generation = generation;
        std::thread fading([&] { stop_fade_thread_func(args); });
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
        {
            NativeStateLock control(native_state_mutex());
            // Let a worker reach the next gain step while control owns state.
            std::this_thread::sleep_for(std::chrono::milliseconds(25));
            stop_fade_cancel_and_restore_unity();
        }
        fading.join();
        assert(sv_get_module_ctl_value(0, g_master_final_amp, 0, 0) == 255 &&
            "a cancelled fade changed the new transport's output gain");
    }
    g_master_final_amp = -1;
    puts("Fade cancellation: blocked old workers cannot alter a newer control generation");
}

static void stop_start_bursts(const char* first, const char* second) {
    Song song(first, second, false);
    g_audio_device_initialized = 1;
    song.render(480, 480);
    for (int iteration = 0; iteration < 50; ++iteration) {
        playback_stop();
        switch_to_section(iteration % 2);
        assert(playback_start(120, 0) == 0);
        const int target = (iteration + 1) % 2;
        switch_to_section(target);
        const double energy = song.render(4800, 257);
        const int frame = sunvox_wrapper_cell_source_frame(target * 8, 0);
        assert(g_sequencer_playing && energy > 1 && frame >= 4500 && frame <= 5000);
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(120));
    assert(song.render(4800, 257) > 1 && sv_end_of_song(0) == 0);
    // Stop can also arrive before any callback accepts the running request.
    assert(playback_start(120, 0) == 0);
    playback_stop();
    std::this_thread::sleep_for(std::chrono::milliseconds(120));
    assert(song.render(4800, 257) < 1e-8 && sv_end_of_song(0) == 1);
    // No callbacks between requests: exercise the fixed pending transport
    // state, including stopped navigation after Stop has been submitted.
    for (int iteration = 0; iteration < 1000; ++iteration) {
        sunvox_wrapper_stop();
        g_sequencer_playing = 0;
        switch_to_section(iteration % 2);
        assert(playback_start(120, 0) == 0);
    }
    assert(song.render(4800, 257) > 1 && sv_end_of_song(0) == 0);
    sunvox_wrapper_stop();
    g_sequencer_playing = 0;
    switch_to_section(0);
    assert(sv_lock_slot(0) == 0);
    assert(sv_set_position_and_trigger(0, 0) == 0); // Structural edit must retain Stop too.
    assert(sv_unlock_slot(0) == 0);
    assert(song.render(4800, 257) < 1e-8 && sv_end_of_song(0) == 1);
    g_audio_device_initialized = 0;
    puts("50 faded and 1000 unrendered Stop/Start bursts pass; stopped selection preserves Stop");
}

static void effect_tail(const char* first, const char* second, bool reverb) {
    Song song(first, second, false, true, false, true);
    table_clear_cell(8, 0, 0);
    assert(sv_lock_slot(0) == 0);
    const int effect = sv_new_module(0, reverb ? "Reverb" : "Delay", "Tail", 0, 0, 0);
    assert(effect > 0 && sv_disconnect_module(0, song.modules[0], 0) == 0);
    assert(sv_connect_module(0, song.modules[0], effect) == 0 && sv_connect_module(0, effect, 0) == 0);
    assert(sv_set_module_ctl_value_now(0, effect, 0, 0, 0) == 0);
    assert(sv_set_module_ctl_value_now(0, effect, 1, 256, 0) == 0);
    if (!reverb) {
        sv_set_module_ctl_value_now(0, effect, 8, 1, 0);
        sv_set_module_ctl_value_now(0, effect, 2, 100, 0);
        sv_set_module_ctl_value_now(0, effect, 3, 100, 0);
        sv_set_module_ctl_value_now(0, effect, 10, 16384, 0);
    }
    assert(sv_unlock_slot(0) == 0);
    song.render(12000, 257);
    switch_to_section(1);
    const double tail = song.render(16800, 257);
    assert(sunvox_wrapper_cell_source_frame(0, 0) == -1);
    printf("%s tail after seek into silence: energy=%g\n", reverb ? "Reverb" : "Delay", tail);
    assert(tail > 1e-6 && "section navigation cleared the shared effect tail");
}

static void mixer_burst(const char* first, const char* second) {
    Song song(first, second, false, true, false, true);
    assert(sv_lock_slot(0) == 0);
    const int amp = sv_new_module(0, "Amplifier", "Section volume", 0, 0, 0);
    assert(amp > 0);
    g_layer_post_eq_amp[0] = amp;
    assert(sv_unlock_slot(0) == 0);
    table_set_section_layer_volume(0, 0, 128, 0);
    table_set_section_layer_volume(1, 0, 64, 0);
    for (int request = 0; request < 2000; ++request) {
        const int target = request % 2;
        switch_to_section(target);
        assert(sv_get_module_ctl_value(0, amp, 0, 0) == (target ? 128 : 256) &&
            "mixer update was queued or dropped instead of matching the last section");
    }
    song.render(4800, 480);
    assert(sv_get_module_ctl_value(0, amp, 0, 0) == 128);
    puts("Mixer: 2000 requests retain the latest section controls without a queued backlog");
}

static void connect_mixer_graph() {
    assert(sv_lock_slot(0) == 0);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
        for (int slot = 0; slot < 2; ++slot)
            assert(sv_disconnect_module(0, g_sampler_modules[layer][slot], 0) == 0);
    assert(connect_master_effect_chain() == 0);
    assert(connect_layer_reverb_graph() == 0);
    assert(connect_delay_graph() == 0);
    assert(sv_unlock_slot(0) == 0);
}

static void real_mixer_graph(const char* first, const char* second) {
    Song song(first, second, false, true, false, true, {8, 8}, true, true);
    connect_mixer_graph();
    table_set_section_layer_volume(0, 0, 128, 0);
    table_set_section_layer_volume(1, 0, 64, 0);
    for (int request = 0; request < 1000; ++request) {
        const int target = request % 2;
        switch_to_section(target);
        assert(sv_get_module_ctl_value(0, g_layer_post_eq_amp[0], 0, 0) == (target ? 128 : 256));
        assert(sv_get_module_ctl_value(0, g_layer_distortion_mod[0], 1, 0) == 9);
    }
    assert(song.render(4800, 257) > .1);
    assert(sunvox_wrapper_cell_source_frame(8, 0) >= 4500);
    assert(sv_get_module_ctl_value(0, g_master_return_amp, 0, 0) == 85);
    playback_set_master_reverb(.5f);
    assert(sv_get_module_ctl_value(0, g_layer_send_amp[0], 0, 0) == 95);
    playback_set_section_layer_reverb(1, 0, .5f, .5f, .5f);
    assert(sv_get_module_ctl_value(0, g_layer_send_amp[0], 0, 0) == 95);
    playback_set_master_reverb(1.f);
    assert(sv_get_module_ctl_value(0, g_layer_send_amp[0], 0, 0) == 255);
    playback_set_master_reverb(0.f);
    assert(sv_get_module_ctl_value(0, g_layer_send_amp[0], 0, 0) == 0);

    PlaybackLimiter limiter;
    float quiet[] = { .2f, -.4f };
    limiter.process(quiet, 1);
    assert(quiet[0] == .2f && quiet[1] == -.4f);
    float transient[] = { -2.f, 1.f, .2f, -.4f };
    limiter.process(transient, 1);
    assert(fabsf(transient[0] + PlaybackLimiter::ceiling) < 1e-6f);
    assert(transient[0] == -2.f * transient[1]);
    limiter.process(transient + 2, 1);
    assert(transient[2] < .1f && transient[3] == -2.f * transient[2]);
    std::vector<float> release(48000 * 2, .2f);
    limiter.process(release.data(), 48000);
    assert(release.front() < .1f && release.back() == .2f);
    puts("Production mixer graph: layer/master drive, EQ, volume, reverb and delay retain the target controls");
}

static void set_destination_mixer() {
    table_set_section_layer_delay(1, 0, 1, 25, 0, 0);
    table_set_section_layer_reverb(1, 0, 0, 128, 128, 0);
    table_set_section_layer_volume(1, 0, 66, 0);
    table_set_section_layer_eq(1, 0, -2, -7, -12, 0);
    table_set_section_layer_delay(1, 3, 2, 45, 30, 0);
    table_set_section_layer_reverb(1, 3, 90, 128, 128, 0);
    table_set_section_layer_volume(1, 3, 5, 0);
    table_set_section_layer_drive(1, 3, 0, .61f, 0);
}

static std::vector<float> render_song_mixer(const char* first, const char* second,
        int block, bool split_at_boundary) {
    Song song(first, second, false, true, false, true, {8, 8}, true, true);
    connect_mixer_graph();
    table_set_cell_ex(8, 12, 1, 1, 1, .5f, 0, 0);
    table_set_section_layer_reverb(0, 0, 220, 128, 128, 0);
    table_set_section_layer_delay(0, 0, 1, 25, 60, 0);
    sunvox_wrapper_apply_section_mixer(0);

    const int boundary = 96000; // Two 8-step passes at 120 BPM.
    const int after = 22000;
    if (split_at_boundary) {
        // Keep both sections equal until the exact frame even if the
        // automatic hook runs early. Then apply the new mix by hand.
        table_set_section_layer_reverb(1, 0, 220, 128, 128, 0);
        table_set_section_layer_delay(1, 0, 1, 25, 60, 0);
        auto expected = capture(song, boundary, block);
        set_destination_mixer();
        sunvox_wrapper_apply_section_mixer(1);
        const auto rest = capture(song, after, block);
        expected.insert(expected.end(), rest.begin(), rest.end());
        return expected;
    }
    set_destination_mixer();
    auto audio = capture(song, boundary + after, block);
    assert(g_playback_state.current_section == 0); // No control poll yet.
    assert(sv_get_module_ctl_value(0, g_layer_post_eq_amp[3], SV_AMP_CTL_VOL, 0) == 10);
    playback_set_section_layer_volume(0, 3, .8f);
    assert(sv_get_module_ctl_value(0, g_layer_post_eq_amp[3], SV_AMP_CTL_VOL, 0) == 10);
    playback_set_section_layer_volume(1, 3, .5f);
    assert(sv_get_module_ctl_value(0, g_layer_post_eq_amp[3], SV_AMP_CTL_VOL, 0) == 128);
    return audio;
}

static void automatic_mixer_boundary(const char* first, const char* second) {
    for (int block : {64, 257, 480, 1024, 2048}) {
        const auto expected = render_song_mixer(first, second, block, true);
        const auto actual = render_song_mixer(first, second, block, false);
        float error = 0.f;
        // Include the audio on both sides of the boundary and the wet return.
        for (size_t i = 0; i < actual.size(); ++i)
            error = std::max(error, std::abs(actual[i] - expected[i]));
        printf("Song mixer, %d-frame blocks, maximum waveform error %.8f\n", block, error);
        fflush(stdout);
        assert(error < 1e-5f);
    }
}

static void controller_conversion(const char* first, const char* second) {
    Song song(first, second, false, true, false, true);
    const char* types[] = {"Amplifier", "EQ", "Distortion", "Delay", "Reverb"};
    const int controllers[] = {0, 0, 2, 2, 2};
    for (int type = 0; type < 5; ++type) {
        sv_lock_slot(0);
        const int queued = sv_new_module(0, types[type], "Queued control", 0, 0, 0);
        const int immediate = sv_new_module(0, types[type], "Immediate control", 0, 0, 0);
        assert(queued > 0 && immediate > 0);
        sv_unlock_slot(0);
        for (int scaled : {0, 1, 2}) for (int value : {-200, 0, 1, 17, 128, 512, 32768}) {
            sv_lock_slot(0);
            assert(sv_set_module_ctl_value(0, queued, controllers[type], value, scaled) == 0);
            assert(sv_set_module_ctl_value_now(0, immediate, controllers[type], value, scaled) == 0);
            sv_unlock_slot(0);
            song.render(480, 480);
            assert(sv_get_module_ctl_value(0, queued, controllers[type], 0) ==
                   sv_get_module_ctl_value(0, immediate, controllers[type], 0));
        }
    }
    puts("Immediate mixer controls match queued scaling/clamping across five module types");
}

static void released_tails(const char* first, const char* second) {
    Song song(first, second, false, true, false, true);
    table_set_cell_ex(1, 0, 1, 1, 1, .5f, 0, 0);
    clean_samplers(song);
    switch_to_section(1);
    const auto expected = capture(song, 4800, 257);
    clean_samplers(song);
    switch_to_section(0);
    song.render(14400, 257); // A second note releases a still-playing long one-shot.
    switch_to_section(1);
    const auto actual = capture(song, 4800, 257);
    const double error = difference(actual, expected);
    printf("Released old one-shot after section seek: target error=%g\n", error);
    fflush(stdout);
    assert(error < 1e-5 && "an untracked released one-shot leaked into the new section");
}

static void startup_burst(const char* first, const char* second) {
    Song song(first, second, false);
    // PLAY is queued, but the hardware callback has not consumed it yet.
    for (int target : {1, 0, 1, 0, 1}) switch_to_section(target);
    const double energy = song.render(4800, 257);
    const int frame = sunvox_wrapper_cell_source_frame(8, 0);
    printf("Queued PLAY -> seek burst: source=%d energy=%g\n", frame, energy);
    assert(energy > 1 && frame >= 4500 && frame <= 5000);
}

static void poller_after_seek(const char* first, const char* second) {
    Song song(first, second, false);
    song.render(12000, 480);
    switch_to_section(1);
    song.render(480, 480);
    poll_playback_once();
    printf("Poll after seek: expected section 1, accepted section %d\n", g_playback_state.current_section);
    assert(g_playback_state.current_section == 1);
}

// Use the production table, row hook and Sampler. Both columns share the same
// module; pan isolates them so the other column can be compared sample for sample.
static std::vector<float> render_cell_command(const char* first, const char* second,
                                              int command, int block, bool boundary, int bpm) {
    const int section = boundary ? 15 : 0;
    Song song(first, second, false, false, false, true,
        boundary ? std::vector<int>(17, 2) : std::vector<int>{8, 8});
    table_clear_all_cells();
    const int start = song.starts[section];
    const int command_row = start + 2;
    playback_set_bpm(bpm);
    song.render(2048, 257); // Accept the queued tempo before the measured seek.
    table_set_cell(start, 0, 0, .7f, 1, 0, 0);
    table_set_cell(start, 1, 0, .7f, 1, 1, 0);
    table_set_cell(command_row, 0, command, -1, -1, -1, 0);
    if (!boundary) table_set_cell(start + 4, 0, 0, .7f, 1, 0, 0);
    playback_set_section_loops_num(section, 1);
    if (boundary) playback_set_section_loops_num(section + 1, 2);
    switch_to_section(section);
    return capture(song, (5 * 48000 * 60) / (4 * bpm), block);
}

static void cell_commands(const char* first, const char* second) {
    for (int bpm : {96, 120, 150})
    for (bool boundary : {false, true})
    for (int block : {64, 257, 8192}) {
        const auto baseline = render_cell_command(first, second, CELL_EMPTY, block, boundary, bpm);
        const auto off = render_cell_command(first, second, CELL_NOTE_OFF, block, boundary, bpm);
        const auto fade = render_cell_command(first, second, CELL_FADE, block, boundary, bpm);
        const int step = 48000 * 60 / (4 * bpm);
        for (int frame = 0; frame < (int)baseline.size() / 2; ++frame) {
            assert(fabsf(off[2 * frame + 1] - baseline[2 * frame + 1]) < 1e-6f);
            assert(fabsf(fade[2 * frame + 1] - baseline[2 * frame + 1]) < 1e-6f);
            if (frame < 2 * step - 2) {
                assert(fabsf(off[2 * frame] - baseline[2 * frame]) < 1e-6f);
                assert(fabsf(fade[2 * frame] - baseline[2 * frame]) < 1e-6f);
            }
            if (frame >= 2 * step + 49 && frame < 4 * step - 2)
                assert(fabsf(off[2 * frame]) < 1e-6f);
            if (frame >= 3 * step + 2 && frame < 4 * step - 2)
                assert(fabsf(fade[2 * frame]) < 1e-6f);
            if (frame >= 2 * step + 2 && frame < 3 * step - 2) {
                const float expected = 1.f - (frame - 2 * step + 1) / (float)step;
                assert(fabsf(fade[2 * frame] - baseline[2 * frame] * expected) < 0.0004f);
            }
        }
        if (!boundary) {
            double retrigger = 0;
            for (int frame = 4 * step + 240; frame < 5 * step; ++frame)
                retrigger += fabsf(fade[2 * frame]);
            assert(retrigger > 1);
        }
    }
    puts("Cell commands: timing, one-step fade, shared sampler isolation, retrigger and supertrack handoff");
}

static void first_row_on_start(const char* first, const char* second) {
    for (int block : {257, 1024}) {
        Song song(first, second, false, true, false, true);
        assert(sv_lock_slot(0) == 0);
        assert(sv_stop_async(0) == 0);
        assert(sv_unlock_slot(0) == 0);
        song.render(512, 512);
        assert(sv_end_of_song(0) == 1);
        assert(sunvox_wrapper_seek_section(0, 1) == 0);
        song.render(block, block);
        assert(sunvox_wrapper_cell_source_frame(0, 0) == block);
    }
    puts("Pending start renders the first row at frame zero at both block sizes");
}

int main(int argc, char** argv) {
    char directory[] = "/tmp/hp-section-stress.XXXXXX";
    assert(mkdtemp(directory));
    const std::string first = std::string(directory) + "/first.wav";
    const std::string second = std::string(directory) + "/second.wav";
    wav(first.c_str(), 192000, 440); wav(second.c_str(), 192000, 660);
    const std::string which = argc > 1 ? argv[1] : "all";
    if (which == "all" || which == "state") poller_after_seek(first.c_str(), second.c_str());
    if (which == "all" || which == "startup") {
        first_row_on_start(first.c_str(), second.c_str());
        startup_burst(first.c_str(), second.c_str());
    }
    if (which == "all" || which == "song")
        for (uint32_t seed : {1u, 0x12345678u}) random_bursts(first.c_str(), second.c_str(), true, seed);
    if (which == "all" || which == "loop")
        for (uint32_t seed : {1u, 0x12345678u}) random_bursts(first.c_str(), second.c_str(), false, seed);
    if (which == "all" || which == "capacity")
        for (bool mode : {false, true}) random_bursts(first.c_str(), second.c_str(), mode, 73, true);
    if (which == "all" || which == "concurrent")
        for (bool mode : {false, true}) random_bursts(first.c_str(), second.c_str(), mode, 567, false, true);
    if (which == "all" || which == "mixed")
        for (bool mode : {false, true}) random_bursts(first.c_str(), second.c_str(), mode, 777, false, false, true);
    if (which == "all" || which == "tails")
        for (bool reverb : {false, true}) effect_tail(first.c_str(), second.c_str(), reverb);
    if (which == "all" || which == "mixer") mixer_burst(first.c_str(), second.c_str());
    if (which == "all" || which == "song-mixer") automatic_mixer_boundary(first.c_str(), second.c_str());
    if (which == "all" || which == "graph") real_mixer_graph(first.c_str(), second.c_str());
    if (which == "all" || which == "controls") controller_conversion(first.c_str(), second.c_str());
    if (which == "all" || which == "cell-commands") cell_commands(first.c_str(), second.c_str());
    if (which == "all" || which == "released") released_tails(first.c_str(), second.c_str());
    if (which == "all" || which == "stopped") {
        stopped_and_end_seeks(first.c_str(), second.c_str());
        stopped_cell_preview(first.c_str(), second.c_str());
    }
    if (which == "all" || which == "fade") fade_cancellation(first.c_str(), second.c_str());
    if (which == "all" || which == "restart") stop_start_bursts(first.c_str(), second.c_str());
    unlink(first.c_str()); unlink(second.c_str()); rmdir(directory);
    // Let cancelled detached transport workers finish before process teardown;
    // sanitizers must be able to finish any diagnostic on those threads.
    std::this_thread::sleep_for(std::chrono::milliseconds(250));
    puts("Section navigation stress passed");
}
