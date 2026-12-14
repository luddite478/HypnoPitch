// Production table/bank/transport/wrapper with a real SunVox host renderer.
// Build the host engine with its mobile pass-boundary hooks enabled; see the
// focused build script beside this file. No hardware audio or user assets.
#include "../native/sunvox_wrapper.mm"
#include "../native/miniaudio/miniaudio.h"
#include <cassert>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <pthread.h>
#include <unistd.h>
#include <string>
#include <thread>
#include <chrono>
#include <vector>
// Keep system headers on the macOS platform, then omit hardware/iOS lifecycle
// entry points from the production transport just as playback_restore_test does.
#undef __APPLE__
#include "../native/playback_sunvox.mm"

extern "C" {
#ifndef HP_RESIZE_REAL_UNDO
void UndoRedoManager_record() {}
#endif
int hypnopitch_mic_overwrite_column() { return -1; }
void hypnopitch_mic_loop_boundary(int) {}
void hypnopitch_mic_pattern_boundary(int, int, int) {}
void hypnopitch_mic_pass_boundary(int, int pattern, int next, int repeat) {
    sunvox_wrapper_note_pass_boundary(pattern, next, repeat);
}
#ifndef HP_REAL_WAV_DECODER
ma_result ma_decoder_init_file(const char*, const ma_decoder_config*, ma_decoder* decoder) {
    memset(decoder, 0, sizeof(*decoder));
    decoder->outputSampleRate = 48000;
    return MA_SUCCESS;
}
ma_result ma_decoder_uninit(ma_decoder*) { return MA_SUCCESS; }
ma_result ma_decoder_get_length_in_pcm_frames(ma_decoder*, ma_uint64* frames) {
    *frames = 192000;
    return MA_SUCCESS;
}
#endif
}

static void wav(const char* path, int frames, double hz) {
    FILE* file = fopen(path, "wb"); assert(file);
    const uint32_t bytes = frames * 2, riff = bytes + 36, fmt = 16;
    const uint32_t rate = 48000, byte_rate = rate * 2;
    const uint16_t pcm = 1, mono = 1, align = 2, bits = 16;
    fwrite("RIFF", 1, 4, file); fwrite(&riff, 4, 1, file);
    fwrite("WAVEfmt ", 1, 8, file); fwrite(&fmt, 4, 1, file);
    fwrite(&pcm, 2, 1, file); fwrite(&mono, 2, 1, file);
    fwrite(&rate, 4, 1, file); fwrite(&byte_rate, 4, 1, file);
    fwrite(&align, 2, 1, file); fwrite(&bits, 2, 1, file);
    fwrite("data", 1, 4, file); fwrite(&bytes, 4, 1, file);
    for (int frame = 0; frame < frames; ++frame) {
        const int16_t value = (int16_t)(8000 * sin(frame * 6.283185307179586 * hz / rate));
        fwrite(&value, 2, 1, file);
    }
    assert(fclose(file) == 0);
}

struct Song {
    int patterns[MAX_SECTIONS]{}, modules[2];
    std::vector<int> starts, steps;
    bool shared;
    Song(const char* first, const char* second, bool share, bool previous_mic = true,
         bool discontinuity = false, bool ordinary = false,
         std::vector<int> lengths = {8, 8}, bool song_mode = true,
         bool layer_clones = false) : steps(lengths), shared(share) {
        g_sequencer_playing = 0; g_initialized = 0; g_sunvox_initialized = 0;
        table_init(); sample_bank_init();
        table_set_section_step_count(0, steps[0], 0);
        for (size_t index = 1; index < steps.size(); ++index)
            table_append_section(steps[index], -1, 0);
        for (size_t index = 0; index < steps.size(); ++index)
            starts.push_back(table_get_section_start_step((int)index));
        assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
            SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
        assert(sv_open_slot(0) == 0 && sv_lock_slot(0) == 0);
        // Match production init: an unflagged default pattern on the same
        // supertrack would otherwise cut the test voice at a repeat boundary.
        for (int pattern = 0; pattern < sv_get_number_of_patterns(0); ++pattern)
            assert(sv_remove_pattern(0, pattern) == 0);
        for (auto& pattern : g_section_patterns) pattern = -1;
        g_master_effect_module_count = 0;
        g_master_reverb_mod = g_master_return_amp = -1;
        g_master_delay_mod = g_master_delay_send = -1;
        g_master_gain_mod = g_master_distortion_mod = g_master_clip_mod = g_master_final_amp = -1;
        for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
            g_layer_eq_mod[layer] = g_layer_post_eq_amp[layer] = -1;
            g_layer_send_amp[layer] = g_layer_delay_mod[layer] = g_layer_delay_send[layer] = -1;
            g_layer_gain_mod[layer] = g_layer_distortion_mod[layer] = g_layer_clip_mod[layer] = -1;
            for (auto& module : g_sampler_modules[layer]) module = -1;
        }
        for (int slot = 0; slot < 2; ++slot) {
            modules[slot] = sv_new_module(0, "Sampler", slot ? "Second take" : "First take", 0, 0, 0);
            assert(modules[slot] > 0 && sv_connect_module(0, modules[slot], 0) == 0);
            for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
                g_sampler_modules[layer][slot] = modules[slot];
            g_preview_dry_sampler_modules[slot] = modules[slot];
            if (layer_clones) {
                for (int layer = 1; layer < MAX_LAYERS_PER_SECTION; ++layer) {
                    const int module = sv_new_module(0, "Sampler", "Layer clone", 0, 0, 0);
                    assert(module > 0 && sv_connect_module(0, module, 0) == 0);
                    g_sampler_modules[layer][slot] = module;
                }
            }
        }
        for (size_t section = 0; section < steps.size(); ++section) {
            patterns[section] = sv_new_pattern(0, -1, starts[section], (int)section,
                MAX_SEQUENCER_COLS, steps[section], 0, "Song section");
            assert(patterns[section] >= 0);
            g_section_patterns[section] = patterns[section];
            assert(sv_pattern_set_flags(0, patterns[section], SV_PATTERN_FLAG_NO_NOTES_OFF, 1) == 0);
        }
        assert(sv_enable_supertracks(0, 1) == 0 && sv_unlock_slot(0) == 0);
        g_sunvox_initialized = 1; g_engine_generation.fetch_add(1);
        assert(sample_bank_load_with_id(0, first, "first-take") == 0);
        assert(sample_bank_load_with_id(1, second, "second-take") == 0);
        for (int slot = 0; slot < 2; ++slot) {
            Sample* sample = sample_bank_get_sample(slot);
            sample->mic_mode = ordinary ? 0 : 2;
            sample->mic_pass_count = 4;
            sample->mic_period_frames = 48000;
            sample->mic_total_frames = 192000;
        }
        if (previous_mic) {
            table_set_cell_ex(0, 0, 0, -1, -1, -1, 0, 1);
            if (!ordinary) assert(table_set_mic_cell_metadata(0, 0, 0, 2, 96000) == 0);
        }
        table_set_cell_ex(starts[1], 0, shared ? 0 : 1, -1, -1, -1, 0, ordinary ? 0 : 1);
        if (!ordinary) {
            assert(table_set_mic_cell_metadata(starts[1], 0,
                shared ? (discontinuity ? 120000 : 96000) : 0, 2,
                shared && discontinuity ? 72000 : 96000) == 0);
        }
        memset(&g_playback_state, 0, sizeof(g_playback_state));
        g_playback_state.bpm = 120; g_playback_state.song_mode = song_mode;
        for (auto& loops : g_playback_state.sections_loops_num_storage) loops = 2;
        sunvox_wrapper_set_bpm(120);
        sunvox_wrapper_set_playback_mode(song_mode, 0, 0);
        float warm[1024]{}; sv_audio_callback(warm, 512, 0, sv_get_ticks());
        assert(sv_rewind(0, 0) == 0 && sunvox_wrapper_play() == 0);
        g_initialized = 1; g_sequencer_playing = 1;
    }
    ~Song() {
        // Match production cleanup ownership/cancellation. A detached Stop
        // worker may still be finishing sv_stop's command acknowledgement.
        NativeStateLock control(native_state_mutex());
        stop_fade_cancel_and_restore_unity();
        g_sequencer_playing = 0; g_initialized = 0; g_sunvox_initialized = 0;
        assert(sv_close_slot(0) == 0 && sv_deinit() == 0);
    }
    double render(int frames, int block) {
        std::vector<float> audio(block * 2);
        double late_energy = 0;
        for (int at = 0; at < frames;) {
            const int count = std::min(block, frames - at);
            assert(sv_audio_callback(audio.data(), count, 0, sv_get_ticks()) >= 0);
            for (int i = 0; i < count; ++i)
                if (at + i >= frames / 2) {
                    assert(std::isfinite(audio[i * 2]) && std::isfinite(audio[i * 2 + 1]));
                    late_energy += audio[i * 2] * audio[i * 2];
                }
            at += count;
        }
        return late_energy;
    }
};

static void automatic(const char* first, const char* second, int block,
                      bool shared, bool previous_mic, bool discontinuity,
                      bool ordinary = false) {
    Song song(first, second, shared, previous_mic, discontinuity, ordinary);
    song.render(96000, block); // Section 1: exactly two repeats.
    const double energy = song.render(4800, block);
    const int frame = sunvox_wrapper_cell_source_frame(8, 0);
    const int expected = shared ? (discontinuity ? 120000 : 96000) : 0;
    printf("automatic block=%d shared=%d previous=%d discontinuity=%d ordinary=%d frame=%d energy=%g\n",
        block, shared, previous_mic, discontinuity, ordinary, frame, energy);
    fflush(stdout);
    assert(energy > 1 && "first repeat of the destination take is silent");
    assert(frame >= expected + 4500 && frame <= expected + 5000);
    if (!ordinary) {
        song.render(48000, block);
        const int next = sunvox_wrapper_cell_source_frame(8, 0);
        assert(next >= expected + 52500 && next <= expected + 53000 &&
            "a held take must continue through the second repeat without restarting");
    }
}

static void manual(const char* first, const char* second, int block,
                   bool ordinary = false, bool shared = false) {
    Song song(first, second, shared, true, false, ordinary);
    song.render(12000, block);
    for (int target : {1, 0, 1}) {
        switch_to_section_seamless_song_mode(target);
        const double energy = song.render(4800, block);
        const int frame = sunvox_wrapper_cell_source_frame(target * 8, 0);
        printf("manual block=%d section=%d ordinary=%d shared=%d frame=%d energy=%g\n",
            block, target, ordinary, shared, frame, energy);
        fflush(stdout);
        assert(g_sequencer_playing && energy > 1);
        if (!ordinary) assert(energy < 2 && "previous mic voice overlaps the destination take");
        const int expected = shared && !ordinary && target == 1 ? 96000 : 0;
        assert(frame >= expected + 4500 && frame <= expected + 5000 &&
            "section-start anchor was skipped or started at the wrong source offset");
        assert(sv_get_pattern_current_loop(0, song.patterns[target]) == 0);
    }
    assert(sv_stop(0) == 0);
    song.render(4800, block);
    g_sequencer_playing = 0;
    switch_to_section_seamless_song_mode(0);
    song.render(4800, block);
    assert(g_current_step == -1 && sv_end_of_song(0) == 1);
}

static void missing_part(const char* first, const char* second, int block) {
    Song song(first, second, false);
    assert(table_set_mic_cell_metadata(8, 0, 0, 1, 48000) == 0);
    song.render(96000 + 4800, block);
    assert(sunvox_wrapper_cell_source_frame(8, 0) >= 4500);
    song.render(48000, block);
    assert(sunvox_wrapper_cell_source_frame(8, 0) == -1);
    assert(song.render(4800, block) < 1e-8 && "missing recorded repeat must stay silent");
}

static void changed_repeat_count(const char* first, const char* second, int block) {
    Song song(first, second, true);
    // Capture originally had two passes in section 1, but Song now uses one.
    // Section 2 must restart at its own source offset instead of reading the
    // removed pass or retiring the replacement along with the old voice.
    g_playback_state.sections_loops_num_storage[0] = 1;
    sunvox_wrapper_set_playback_mode(1, 0, 0);
    song.render(48000, block);
    assert(song.render(4800, block) > 1);
    const int frame = sunvox_wrapper_cell_source_frame(8, 0);
    assert(frame >= 100500 && frame <= 101000);
}

static void live_repeat_edits(const char* first, const char* second, int block) {
    {
        Song song(first, second, false, true, false, true);
        song.render(52800, block); // Already in repeat two.
        const int line = sv_get_current_line2(0);
        assert(sv_get_pattern_current_loop(0, song.patterns[0]) == 1);
        playback_set_section_loops_num(0, 3);
        assert(sv_get_current_line2(0) == line);
        assert(sv_get_pattern_current_loop(0, song.patterns[0]) == 1);
        song.render(48000, block);
        assert(g_song_subtrack_section.load() == 0);
        song.render(48000, block);
        assert(g_song_subtrack_section.load() == 1);
    }
    {
        Song song(first, second, false, true, false, true);
        song.render(52800, block);
        playback_set_section_loops_num(0, 1);
        song.render(48000, block);
        assert(g_song_subtrack_section.load() == 1);
    }
    {
        Song song(first, second, false, true, false, true);
        song.render(4800, block);
        playback_set_section_loops_num(1, 1); // Upcoming section.
        song.render(144000, block);
        assert(sv_end_of_song(0) == 1);
    }
    {
        Song song(first, second, false, true, false, false, {8, 8}, false);
        song.render(4800, block);
        playback_set_section_loops_num(0, 1);
        song.render(144000, block);
        assert(sv_end_of_song(0) == 0 && g_song_subtrack_section.load() == 0);
    }
}

static void live_recording_delete(const char* first, const char* second, int block) {
    // The B piece is held by a voice originally triggered in A. Deleting B
    // must stop it, even though A still references the same loaded sample.
    {
        Song song(first, second, true);
        song.render(100800, block);
        table_begin_edit_transaction();
        table_clear_cell(8, 0, 0);
        table_end_edit_transaction(0);
        song.render(2400, block); // Allow the sampler's short release ramp.
        assert(song.render(4800, block) < 1e-8);
        assert(table_get_cell(0, 0)->sample_slot == 0);
        assert(table_get_cell(8, 0)->sample_slot == -1);
        assert(table_get_cell(8, 0)->mic_pass_count == 0);
        assert(table_get_cell(8, 0)->mic_section_frames == 0);
        assert(table_get_cell(8, 0)->play_once == 0);
        assert(g_song_subtrack_active_slot[0].load() == -1);
    }
    // Deleting A while A sounds silences A, but the untouched B piece still
    // starts at its own source offset when playback reaches that section.
    {
        Song song(first, second, true);
        song.render(4800, block);
        table_clear_cell(0, 0, 0);
        song.render(2400, block);
        assert(song.render(4800, block) < 1e-8);
        song.render(90000, block);
        assert(song.render(4800, block) > 1);
        assert(table_get_cell(8, 0)->sample_slot == 0);
    }
    // Editing an earlier piece must not cut the still-selected current piece.
    {
        Song song(first, second, true);
        song.render(100800, block);
        table_clear_cell(0, 0, 0);
        assert(song.render(4800, block) > 1);
    }
    {
        Song song(first, second, false, true, false, false, {8, 8}, false);
        song.render(52800, block); // A Sub-tracks loop is already wrapping.
        table_clear_cell(0, 0, 0);
        song.render(2400, block);
        assert(song.render(4800, block) < 1e-8);
        // Re-adding the same anchor (also the shape of an Undo) must not be
        // suppressed by the deleted loop's old "already started" flag.
        table_set_cell_ex(0, 0, 0, -1, -1, -1, 0, 1);
        assert(table_set_mic_cell_metadata(0, 0, 0, 2, 96000) == 0);
        song.render(48000, block);
        assert(song.render(4800, block) > 1);
    }
    {
        Song song(first, second, true, true, false, false, {8, 8}, false);
        table_set_cell_ex(0, 1, 0, -1, -1, -1, 0, 1);
        assert(table_set_mic_cell_metadata(0, 1, 0, 2, 96000) == 0);
        song.render(4800, block);
        table_clear_cell(0, 0, 0);
        song.render(2400, block);
        assert(song.render(4800, block) > 1);
        assert(sunvox_wrapper_cell_source_frame(0, 0) == -1);
        assert(sunvox_wrapper_cell_source_frame(0, 1) >= 0);
    }
}

static void concurrent_seeks(const char* first, const char* second) {
    Song song(first, second, false);
    song.render(480, 480); // Consume initial PLAY before testing live seeks.
    assert(sunvox_wrapper_cell_source_frame(0, 0) >= 0);
    std::atomic<bool> running{true};
    std::atomic<int> rendered{0};
    std::thread renderer([&] {
        while (running.load()) {
            song.render(480, 480);
            rendered.fetch_add(480);
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        }
    });
    for (int seek = 0; seek < 20; ++seek) {
        const int target = seek % 2;
        switch_to_section_seamless_song_mode(target);
        const int first_frame = rendered.load();
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(2);
        int frame = -2;
        while (rendered.load() < first_frame + 4800 || frame == -2) {
            assert(std::chrono::steady_clock::now() < deadline);
            std::this_thread::yield();
            if (rendered.load() >= first_frame + 4800)
                frame = sunvox_wrapper_cell_source_frame(target * 8, 0);
        }
        if (frame < 0 || frame >= 48000) {
            fprintf(stderr, "concurrent seek=%d target=%d frame=%d active=%d restart=%d section=%d\n",
                seek, target, frame, g_song_subtrack_active_slot[0].load(),
                g_song_subtrack_restart[0].load(), g_song_subtrack_section.load());
            assert(false && "render observed a partial section seek");
        }
    }
    running.store(false); renderer.join();
    puts("Concurrent render: 20 forward/back section seeks retained the destination voice");
}

int main(int argc, char** argv) {
    char directory[] = "/tmp/hp-song-playback.XXXXXX";
    assert(mkdtemp(directory));
    const std::string first = std::string(directory) + "/first.wav";
    const std::string second = std::string(directory) + "/second.wav";
    wav(first.c_str(), 192000, 440); wav(second.c_str(), 192000, 660);
    const bool only_manual = argc > 1 && strcmp(argv[1], "manual") == 0;
    for (int block : {64, 257, 480, 1024}) {
        if (!only_manual) {
            automatic(first.c_str(), second.c_str(), block, false, false, false);
            automatic(first.c_str(), second.c_str(), block, false, true, false);
            automatic(first.c_str(), second.c_str(), block, true, true, false);
            automatic(first.c_str(), second.c_str(), block, true, true, true);
            automatic(first.c_str(), second.c_str(), block, false, true, false, true);
            missing_part(first.c_str(), second.c_str(), block);
            changed_repeat_count(first.c_str(), second.c_str(), block);
            live_repeat_edits(first.c_str(), second.c_str(), block);
            live_recording_delete(first.c_str(), second.c_str(), block);
        }
        manual(first.c_str(), second.c_str(), block);
        manual(first.c_str(), second.c_str(), block, false, true);
        manual(first.c_str(), second.c_str(), block, true);
    }
    if (!only_manual) concurrent_seeks(first.c_str(), second.c_str());
    unlink(first.c_str()); unlink(second.c_str()); rmdir(directory);
    puts("Song playback: automatic distinct/shared/discontinuous takes and manual forward/back seeks passed");
    return 0;
}
