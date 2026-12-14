// Production table, bank and wrapper integration with a current SunVox host
// archive. Only the device/undo and duration-query decoder are controlled here.
#include "../native/sunvox_wrapper.mm"
#include "../native/mic_subtracks.h"
#include "../native/miniaudio/miniaudio.h"
#include <cassert>
#include <chrono>
#include <cstdlib>
#include <memory>
#include <string>
#include <thread>

static PlaybackState test_playback{};
static int undo_records = 0, decoder_loads = 0;
static std::atomic<bool> forbid_allocations{false};
static std::atomic<bool> block_decoder{false}, decoder_entered{false}, decoder_release{false};

void* operator new(size_t bytes) {
    assert(!forbid_allocations.load() && "allocation in publication");
    if (void* memory = malloc(bytes ? bytes : 1)) return memory;
    throw std::bad_alloc();
}
void* operator new[](size_t bytes) { return ::operator new(bytes); }
void operator delete(void* memory) noexcept { free(memory); }
void operator delete[](void* memory) noexcept { free(memory); }

extern "C" {
const PlaybackState* playback_get_state_ptr() { return &test_playback; }
MicPlaybackState playback_get_mic_state() {
    MicPlaybackState state{};
    state.song_mode = test_playback.song_mode;
    state.bpm = test_playback.bpm;
    return state;
}
int playback_init() { return 0; }
int playback_start(int, int) { return 0; }
void playback_stop() {}
int playback_stop_fade_is_active() { return 0; }
void switch_to_section(int section) { test_playback.current_section = section; }
void UndoRedoManager_record() { ++undo_records; }
int hypnopitch_mic_overwrite_column() { return -1; }
#ifdef __ANDROID__
int mic_recording_suppress_cell(int, int, int) { return 0; }
#endif
ma_result ma_decoder_init_file(const char*, const ma_decoder_config*, ma_decoder* decoder) {
    if (block_decoder.load()) {
        decoder_entered.store(true);
        while (!decoder_release.load()) std::this_thread::yield();
    }
    ++decoder_loads;
    memset(decoder, 0, sizeof(*decoder)); decoder->outputSampleRate = 48000;
    return MA_SUCCESS;
}
ma_result ma_decoder_uninit(ma_decoder*) { return MA_SUCCESS; }
ma_result ma_decoder_get_length_in_pcm_frames(ma_decoder*, ma_uint64* frames) {
    *frames = 192000; return MA_SUCCESS;
}
}

static void fixture(const char* path, double frequency) {
    FILE* file = fopen(path, "wb"); assert(file);
    const uint32_t frames = 192000, bytes = frames * 2, riff = 36 + bytes;
    const uint32_t fmt = 16, rate = 48000, byte_rate = rate * 2;
    const uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    fwrite("RIFF", 1, 4, file); fwrite(&riff, 4, 1, file); fwrite("WAVEfmt ", 1, 8, file);
    fwrite(&fmt, 4, 1, file); fwrite(&pcm, 2, 1, file); fwrite(&channels, 2, 1, file);
    fwrite(&rate, 4, 1, file); fwrite(&byte_rate, 4, 1, file); fwrite(&align, 2, 1, file);
    fwrite(&bits, 2, 1, file); fwrite("data", 1, 4, file); fwrite(&bytes, 4, 1, file);
    for (uint32_t frame = 0; frame < frames; ++frame) {
        const int16_t value = (int16_t)(10000 * sin(frame * 6.283185307179586 * frequency / rate));
        fwrite(&value, 2, 1, file);
    }
    fclose(file);
}

template<class Predicate> static void wait_for(Predicate ready) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(3);
    while (!ready()) {
        assert(std::chrono::steady_clock::now() < deadline);
        std::this_thread::yield();
    }
}

static double exercise(int rows, const char* old_path, const char* new_path) {
    table_init(); sample_bank_init();
    table_set_section_step_count(0, rows, 0);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
        SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    assert(sv_open_slot(0) == 0);
    assert(sv_lock_slot(0) == 0);
    const int old_module = sv_new_module(0, "Sampler", "Old audio", 0, 0, 0);
    const int new_module = sv_new_module(0, "Sampler", "Prepared audio", 0, 0, 0);
    assert(old_module > 0 && new_module > 0);
    assert(sv_connect_module(0, old_module, 0) == 0);
    assert(sv_connect_module(0, new_module, 0) == 0);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_section_patterns[section] = -1;
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
        for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) g_sampler_modules[layer][slot] = -1;
        g_sampler_modules[layer][0] = old_module;
        g_sampler_modules[layer][1] = new_module;
    }
    g_preview_dry_sampler_modules[0] = old_module;
    g_preview_dry_sampler_modules[1] = new_module;
    const int pattern = sv_new_pattern(0, -1, 0, 0, MAX_SEQUENCER_COLS, rows, 0, "Mic commit");
    assert(pattern >= 0);
    g_section_patterns[0] = pattern;
    assert(sv_pattern_set_flags(0, pattern, SV_PATTERN_FLAG_NO_NOTES_OFF, 1) == 0);
    assert(sv_unlock_slot(0) == 0);
    g_sunvox_initialized = 1;
    g_engine_generation.fetch_add(1);
    assert(sample_bank_load_with_id(0, old_path, "old-take") == 0);
    table_set_cell_ex(0, 0, 0, -1, -1, -1, 0, 0);
    table_set_cell_ex(1, 0, 0, -1, -1, -1, 0, 0);
    table_set_cell_ex(0, 1, 0, .5f, 1.f, .8f, 0, 1);
    undo_records = 0;
    float audio[960]{};
    sv_audio_callback(audio, 480, 0, sv_get_ticks());
    assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
    for (int tick = 0; tick < 4; ++tick) sv_audio_callback(audio, 480, 0, sv_get_ticks());

    auto view = std::make_unique<TableState>();
    assert(table_read_state(view.get(), 0) == 2);
    assert(view->table_ptr == &view->table[0][0]);
    assert(view->table_ptr != table_get_state_ptr()->table_ptr);
    const auto before_busy = view->version;
    std::atomic<bool> held{false}, release{false};
    std::thread control([&] {
        NativeStateLock lock(native_state_mutex());
        held.store(true);
        wait_for([&] { return release.load(); });
    });
    wait_for([&] { return held.load(); });
    assert(table_read_state(view.get(), 0) == 0 && view->version == before_busy);
    MicPreparedPublication prepared;
    std::atomic<uint32_t> generation{42};
    assert(mic_commit_publication(prepared, generation, 42) == 0);
    // A control/read operation holding state access must not stall rendering.
    for (int tick = 0; tick < 8; ++tick) {
        assert(sv_audio_callback(audio, 480, 0, sv_get_ticks()) >= 0);
        float peak = 0; for (float value : audio) peak = std::max(peak, fabsf(value));
        assert(peak > .01f);
    }
    release.store(true); control.join();

    // Concurrent native edits, actual render-hook reads and caller-owned UI
    // copies. Accepted cells must never combine fields from different edits.
    std::atomic<bool> done{false};
    std::thread writer([&] {
        for (int edit = 0; edit < 300; ++edit) {
            const float value = edit % 2 ? .2f : .8f;
            table_set_cell_settings(0, 2, value, value, value, 0);
        }
        done.store(true, std::memory_order_release);
    });
    while (!done.load(std::memory_order_acquire)) {
        if (table_read_state(view.get(), 0)) {
            const Cell& cell = view->table[0][2];
            assert(cell.settings.volume == cell.settings.pitch && cell.settings.pitch == cell.settings.pan);
        }
        assert(sv_audio_callback(audio, 480, 0, sv_get_ticks()) >= 0);
    }
    writer.join();

    assert(sunvox_wrapper_load_unused_sample(1, new_path) == 0);
    assert(sample_bank_prepare_mic_decoder(1, new_path) == 0);
    std::vector<Cell> original(rows);
    std::unique_ptr<bool[]> erase(new bool[rows]{});
    for (int row = 0; row < rows; ++row) original[row] = *table_get_cell(row, 0);
    erase[0] = erase[1] = true;
    auto prepare = [&] {
        assert(mic_prepare_publication(prepared, 1, 0, 0, new_path, "project_mic_new",
            original[0], original.data(), erase.get(), rows, false));
    };
    prepare();
    assert(prepared.events[0].note == 61 && prepared.events[0].velocity == 128);
    assert(prepared.events[1].velocity == 64 && prepared.events[1].controller == 0x0200);
    assert(prepared.events[MAX_SEQUENCER_COLS].note == 0);
    // Reject a concurrent same-section edit without publishing any sample/cell.
    table_set_cell_settings(0, 1, .25f, 1.f, .8f, 0);
    assert(mic_commit_publication(prepared, generation, 42) == -1);
    assert(!sample_bank_is_loaded(1) && table_get_cell(0, 0)->sample_slot == 0);
    prepare();
    prepared.dependencies.push_back({0, *sample_bank_get_sample(0)});
    prepared.dependencies.back().sample.offset_frames += 1;
    assert(mic_commit_publication(prepared, generation, 42) == -1);
    assert(!sample_bank_is_loaded(1));
    prepared.dependencies.back().sample = *sample_bank_get_sample(0);
    generation.store(43);
    assert(mic_commit_publication(prepared, generation, 42) == -1);
    assert(!sample_bank_is_loaded(1));

    const auto epoch = table_get_content_epoch();
    const int loads = decoder_loads;
    const auto begin = std::chrono::steady_clock::now();
    forbid_allocations.store(true);
    const int result = mic_commit_publication(prepared, generation, 43);
    forbid_allocations.store(false);
    const double milliseconds = std::chrono::duration<double, std::milli>(
        std::chrono::steady_clock::now() - begin).count();
    assert(result == 1 && decoder_loads == loads && undo_records == 0);
    assert(table_get_content_epoch() == epoch + 1);
    assert(table_get_cell(0, 0)->sample_slot == 1 && table_get_cell(1, 0)->sample_slot == -1);
    assert(table_get_cell(0, 1)->sample_slot == 0 && table_get_cell(0, 1)->settings.volume == .25f);
    assert(strcmp(sample_bank_get_sample(1)->sample_id, "project_mic_new") == 0);
    assert(sv_lock_slot(0) == 0);
    const sunvox_note* notes = sv_get_pattern_data(0, pattern);
    assert(notes[0].note == 61 && notes[0].module == new_module + 1);
    assert(notes[1].vel == 32 && notes[MAX_SEQUENCER_COLS].note == 0);
    assert(sv_unlock_slot(0) == 0);

    // Restore a resident snapshot using production bank/table/pattern commit.
    // All event encoding happens before render exclusion, and the commit does
    // not decode/reload samples or allocate C++ storage.
    auto restore_table = std::make_unique<TableState>(*table_get_state_ptr());
    auto restore_bank = std::make_unique<SampleBankState>(*sample_bank_get_state_ptr());
    restore_table->table[0][0].sample_slot = 0;
    restore_table->table[0][0].settings = {.75f, 1.f, .2f};
    restore_bank->samples[1].loaded = 0;
    PreparedProjectPatterns project;
    assert(sample_bank_state_is_resident(restore_bank.get()));
    assert(sunvox_wrapper_prepare_project_patterns(*restore_table, *restore_bank, project));
    const auto restore_begin = std::chrono::steady_clock::now();
    forbid_allocations.store(true);
    {
        NativeStateLock state_lock(native_state_mutex());
        const int render_lock = sunvox_wrapper_lock_state();
        assert(sunvox_wrapper_validate_project_patterns(project));
        sample_bank_apply_resident_state(restore_bank.get());
        table_apply_state(restore_table.get());
        sunvox_wrapper_commit_project_patterns(project);
        sunvox_wrapper_unlock_state(render_lock);
    }
    forbid_allocations.store(false);
    const double restore_ms = std::chrono::duration<double, std::milli>(
        std::chrono::steady_clock::now() - restore_begin).count();
    assert(decoder_loads == loads && !sample_bank_is_loaded(1));
    assert(table_get_cell(0, 0)->sample_slot == 0);
    assert(sv_lock_slot(0) == 0);
    notes = sv_get_pattern_data(0, pattern);
    assert(notes[0].note == 61 && notes[0].module == old_module + 1 && notes[0].vel == 96);
    assert(sv_unlock_slot(0) == 0);
    auto render_line = [&] {
        assert(sv_lock_slot(0) == 0);
        const int line = sv_get_render_line(0);
        assert(sv_unlock_slot(0) == 0);
        return line;
    };
    auto commit_restore = [&] {
        assert(sunvox_wrapper_prepare_project_patterns(*restore_table, *restore_bank, project));
        forbid_allocations.store(true);
        {
            NativeStateLock state_lock(native_state_mutex());
            const int lock = sunvox_wrapper_lock_state();
            assert(sunvox_wrapper_validate_project_patterns(project));
            sample_bank_apply_resident_state(restore_bank.get());
            table_apply_state(restore_table.get());
            sunvox_wrapper_commit_project_patterns(project);
            sunvox_wrapper_unlock_state(lock);
        }
        forbid_allocations.store(false);
    };
    auto until_next_step = [&](bool shorten, bool song = false) {
        assert(sv_stop(0) == 0);
        sv_audio_callback(audio, 480, 0, sv_get_ticks());
        assert(sv_rewind(0, rows - 2) == 0 && sv_play(0) == 0);
        for (int i = 0; i < 2; ++i) sv_audio_callback(audio, 480, 0, sv_get_ticks());
        assert(sv_set_pattern_loop(0, pattern) == 0);
        assert(sv_set_pattern_loop_count(0, pattern, song ? 2 : 0) == 0);
        assert(sv_set_pattern_current_loop(0, pattern, 0) == 0);
        assert(render_line() == rows - 2);
        if (shorten) {
            restore_table->sections[0].num_steps = rows - 1;
            commit_restore();
            assert(render_line() == rows - 2); // User step 15 stays step 15.
        }
        for (int frames = 48; frames <= 12000; frames += 48) {
            sv_audio_callback(audio, 48, 0, sv_get_ticks());
            const int next = render_line();
            if (shorten && next == rows - 2) {
                float peak = 0;
                for (int sample = 0; sample < 96; ++sample) peak = std::max(peak, fabsf(audio[sample]));
                assert(peak > .005f && "resizing cut the retained cell's sounding voice");
            }
            if (next == rows - 2) continue;
            if (next != (shorten ? 0 : rows - 1))
                fprintf(stderr, "unexpected boundary: shorten=%d next=%d frames=%d rows=%d\n", shorten, next, frames, rows);
            assert(next == (shorten ? 0 : rows - 1));
            assert(sv_get_pattern_current_loop(0, pattern) == (song && shorten ? 1 : 0));
            return frames;
        }
        fprintf(stderr, "no boundary: shorten=%d line=%d stopped=%d\n",
            shorten, render_line(), sv_end_of_song(0));
        assert(false && "step boundary was not reached");
        return 0;
    };
    // A take already sounding on the retained last row must keep its tail
    // through the resize, not merely keep an otherwise silent clock running.
    table_set_cell_ex(rows - 2, 0, 0, 1.f, 1.f, -1.f, 0, 0);
    restore_table->table[rows - 2][0] = *table_get_cell(rows - 2, 0);
    const int ordinary_remaining = until_next_step(false);
    const int resized_remaining = until_next_step(true);
    assert(ordinary_remaining == resized_remaining); // No restarted step clock.
    assert(sv_get_pattern_lines(0, pattern) == rows - 1);
    restore_table->sections[0].num_steps = rows;
    commit_restore(); // Redo to full retained capacity must restore visible length.
    assert(sv_get_pattern_lines(0, pattern) == rows);
    g_song_mode = 1;
    const int song_remaining = until_next_step(false, true);
    const int song_resized_remaining = until_next_step(true, true);
    assert(song_remaining == song_resized_remaining);
    restore_table->sections[0].num_steps = rows;
    commit_restore();
    g_song_mode = 0;
    assert(decoder_loads == loads);
    if (rows < MAX_SEQUENCER_STEPS) {
        ++restore_table->sections[0].num_steps;
        assert(sunvox_wrapper_prepare_project_patterns(*restore_table, *restore_bank, project));
        const int lock = sunvox_wrapper_lock_state();
        assert(sunvox_wrapper_validate_project_patterns(project)); // Capacity was prepared, not published.
        project.previous_patterns[0] = -1;
        assert(!sunvox_wrapper_validate_project_patterns(project)); // Stale mapping cannot commit.
        sunvox_wrapper_unlock_state(lock);
        assert(table_get_section_step_count(0) == rows && sv_get_pattern_lines(0, pattern) == rows);
    }
    printf("Resize (%d rows): next step after %d frames, shortened loop wraps without step/clock reset\n",
        rows, resized_remaining);
    if (rows == 16) {
        // A shortened earlier section moves later patterns on the timeline;
        // keep the active section's local step and Song repeat unchanged.
        assert(sv_stop(0) == 0);
        sv_audio_callback(audio, 480, 0, sv_get_ticks());
        table_append_section(8, -1, 0);
        const int second_pattern = g_section_patterns[1];
        assert(second_pattern >= 0);
        assert(sv_rewind(0, 21) == 0 && sv_play(0) == 0);
        sv_audio_callback(audio, 480, 0, sv_get_ticks());
        assert(sv_set_pattern_loop(0, second_pattern) == 0);
        assert(sv_set_pattern_loop_count(0, second_pattern, 3) == 0);
        assert(sv_set_pattern_current_loop(0, second_pattern, 1) == 0);
        assert(render_line() == 21);
        *restore_table = *table_get_state_ptr();
        restore_table->sections[0].num_steps = 15;
        restore_table->sections[1].start_step = 15;
        commit_restore();
        assert(render_line() == 20); // Still section B, local step 6.
        assert(sv_get_pattern_current_loop(0, second_pattern) == 1);
        assert(sv_get_pattern_x(0, second_pattern) == 15);
        assert(sv_end_of_song(0) == 0);
        puts("Earlier section resize preserves active section/local step and Song repeat");

        auto with_b = std::make_unique<TableState>(*table_get_state_ptr());
        restore_table->sections_count = 1;
        restore_table->section_ids[1] = 0;
        commit_restore(); // Currently playing B disappears: restart preceding A.
        assert(project.restored_section == 0 && project.restored_step == 0);
        assert(g_section_patterns[1] == -1 && sv_end_of_song(0) == 0);
        sv_audio_callback(audio, 48, 0, sv_get_ticks());
        assert(render_line() == 0); // Evaluate step 1, do not skip straight to step 2.
        float first_peak = 0;
        for (int sample = 0; sample < 96; ++sample) first_peak = std::max(first_peak, fabsf(audio[sample]));
        assert(first_peak > .005f);

        *restore_table = *with_b;
        commit_restore(); // Recreate removed B off the audible timeline before redo.
        assert(g_section_patterns[1] >= 0 && render_line() == 0);
        assert(table_get_sections_count() == 2);
        const int live_b = g_section_patterns[1];
        assert(sv_lock_slot(0) == 0);
        assert(sv_set_pattern_loop(0, live_b) == 0);
        assert(sv_set_position(0, 18) == 0); // B, local step 4.
        assert(sv_unlock_slot(0) == 0);

        // Remove A while B survives: keep B's local step as it shifts to index 0.
        restore_table->sections_count = 1;
        restore_table->sections[0] = {0, 8};
        restore_table->section_ids[0] = with_b->section_ids[1];
        restore_table->section_ids[1] = 0;
        memmove(&restore_table->table[0][0], &with_b->table[15][0], 8 * MAX_SEQUENCER_COLS * sizeof(Cell));
        commit_restore();
        assert(render_line() == 3 && project.restored_section == 0 && project.restored_step == 3);
        assert(g_section_patterns[0] == live_b);

        *restore_table = *with_b;
        commit_restore(); // Restore A before B; B keeps its local step again.
        assert(render_line() == 18 && project.restored_section == 1);
        assert(sv_lock_slot(0) == 0);
        assert(sv_set_pattern_loop(0, g_section_patterns[0]) == 0);
        assert(sv_set_position(0, 5) == 0); // A is now the actively playing section.
        assert(sv_unlock_slot(0) == 0);
        restore_table->sections_count = 1;
        restore_table->sections[0] = {0, 8};
        restore_table->section_ids[0] = with_b->section_ids[1];
        restore_table->section_ids[1] = 0;
        memmove(&restore_table->table[0][0], &with_b->table[15][0], 8 * MAX_SEQUENCER_COLS * sizeof(Cell));
        commit_restore(); // A has no predecessor: first remaining B starts at step 1.
        assert(project.restored_section == 0 && project.restored_step == 0);
        sv_audio_callback(audio, 48, 0, sv_get_ticks());
        assert(render_line() == 0 && sv_end_of_song(0) == 0);
        project.release_resources();
        auto live_patterns = [] {
            int count = 0;
            for (int pattern = 0; pattern < sv_get_number_of_patterns(0); ++pattern)
                if (sv_get_pattern_lines(0, pattern) > 0) ++count;
            return count;
        };
        const int before_abandon = live_patterns();
        {
            PreparedProjectPatterns abandoned;
            assert(sunvox_wrapper_prepare_project_patterns(*with_b, *restore_bank, abandoned));
            assert(live_patterns() > before_abandon);
            assert(table_get_sections_count() == 1 && render_line() == 0);
        }
        assert(live_patterns() == before_abandon);
        assert(table_get_sections_count() == 1 && render_line() == 0);
        puts("Section undo: removed active section restarts predecessor; surviving identity keeps its step; redo recreates patterns safely");

        assert(sv_lock_slot(0) == 0);
        const int backing_module = sv_new_module(0, "Sampler", "Unchanged backing", 0, 0, 0);
        assert(backing_module > 0 && sv_connect_module(0, backing_module, 0) == 0);
        for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) g_sampler_modules[layer][2] = backing_module;
        g_preview_dry_sampler_modules[2] = backing_module;
        assert(sv_unlock_slot(0) == 0);
        assert(sample_bank_load_with_id(2, old_path, "backing") == 0);
        table_set_cell_ex(0, 0, 0, 1.f, 1.f, -1.f, 0, 0);
        table_set_cell_ex(0, 1, 2, 1.f, 1.f, -1.f, 0, 0);
        assert(sv_stop(0) == 0);
        sv_audio_callback(audio, 480, 0, sv_get_ticks());
        assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
        sv_audio_callback(audio, 480, 0, sv_get_ticks());
        assert(sv_set_pattern_loop(0, g_section_patterns[0]) == 0);
        auto before_cold = std::make_unique<SampleBankState>(*sample_bank_get_state_ptr());
        auto cold_bank = std::make_unique<SampleBankState>(*before_cold);
        auto cold_table = std::make_unique<TableState>(*table_get_state_ptr());
        snprintf(cold_bank->samples[0].file_path, SAMPLE_MAX_PATH, "%s", new_path);
        snprintf(cold_bank->samples[0].sample_id, SAMPLE_MAX_ID, "cold-C");
        PreparedSampleRestore cold_resources;
        PreparedProjectPatterns cold_patterns;
        cold_patterns.samples = &cold_resources;
        decoder_entered.store(false); decoder_release.store(false); block_decoder.store(true);
        bool cold_success = false;
        std::thread restore([&] {
            NativeStateLock state_lock(native_state_mutex());
            assert(sample_bank_prepare_restore(*cold_bank, cold_resources));
            assert(sunvox_wrapper_prepare_project_patterns(*cold_table, *cold_bank, cold_patterns));
            const int lock = sunvox_wrapper_lock_state();
            assert(sunvox_wrapper_validate_project_patterns(cold_patterns));
            forbid_allocations.store(true);
            sample_bank_commit_restore(*cold_bank, cold_resources);
            table_apply_state(cold_table.get());
            sunvox_wrapper_commit_project_patterns(cold_patterns);
            forbid_allocations.store(false);
            sunvox_wrapper_unlock_state(lock);
            cold_success = true;
        });
        wait_for([&] { return decoder_entered.load(); });
        assert(table_read_state(view.get(), 0) == 0);
        for (int buffer = 0; buffer < 12; ++buffer) {
            sv_audio_callback(audio, 480, 0, sv_get_ticks());
            float peak = 0;
            for (float value : audio) peak = std::max(peak, fabsf(value));
            assert(peak > .005f && "cold preparation interrupted old backing audio");
        }
        decoder_release.store(true);
        restore.join();
        block_decoder.store(false);
        assert(cold_success && cold_resources.source[0] == 1);
        assert(g_sampler_modules[0][0] == new_module);
        assert(g_sampler_modules[0][2] == backing_module);
        assert(strcmp(sample_bank_get_sample(0)->sample_id, "cold-C") == 0);
        for (int buffer = 0; buffer < 4; ++buffer) {
            sv_audio_callback(audio, 480, 0, sv_get_ticks());
            float peak = 0;
            for (float value : audio) peak = std::max(peak, fabsf(value));
            assert(peak > .005f && "cold commit interrupted unchanged backing voice");
        }
        // The displaced old resource remains in the unused slot, so undoing
        // this restore needs no file/decoder reload, just the inverse mapping.
        const int after_cold_loads = decoder_loads;
        PreparedSampleRestore warm_resources;
        assert(sample_bank_prepare_restore(*before_cold, warm_resources));
        PreparedProjectPatterns warm_patterns;
        warm_patterns.samples = &warm_resources;
        assert(sunvox_wrapper_prepare_project_patterns(*cold_table, *before_cold, warm_patterns));
        {
            NativeStateLock state_lock(native_state_mutex());
            const int lock = sunvox_wrapper_lock_state();
            assert(sunvox_wrapper_validate_project_patterns(warm_patterns));
            sample_bank_commit_restore(*before_cold, warm_resources);
            table_apply_state(cold_table.get());
            sunvox_wrapper_commit_project_patterns(warm_patterns);
            sunvox_wrapper_unlock_state(lock);
        }
        assert(decoder_loads == after_cold_loads && g_sampler_modules[0][0] == old_module);
        auto unavailable = std::make_unique<SampleBankState>(*before_cold);
        unavailable->samples[0] = cold_bank->samples[0];
        snprintf(unavailable->samples[0].sample_id, SAMPLE_MAX_ID, "cold-E");
        unavailable->samples[1] = unavailable->samples[0];
        snprintf(unavailable->samples[1].sample_id, SAMPLE_MAX_ID, "cold-F");
        PreparedSampleRestore rejected;
        assert(!sample_bank_prepare_restore(*unavailable, rejected)); // Only one idle spare group exists.
        assert(strcmp(sample_bank_get_sample(0)->sample_id, before_cold->samples[0].sample_id) == 0);
        assert(g_sampler_modules[0][0] == old_module && !sample_bank_is_loaded(1));
        unavailable->samples[1].loaded = 0;
        snprintf(unavailable->samples[0].file_path, SAMPLE_MAX_PATH, "/tmp/hypnopitch-missing-restore.wav");
        assert(!sample_bank_prepare_restore(*unavailable, rejected));
        assert(g_sampler_modules[0][0] == old_module && sample_bank_is_loaded(0));
        puts("Cold restore: delayed loading preserves backing; resource swap is coherent; warm undo reuses displaced audio; capacity/file failures retain the arrangement");
    }
    printf("Resident project commit (%d rows): %.3f ms\n", rows, restore_ms);
    sample_bank_cleanup();
    g_sunvox_initialized = 0;
    assert(sv_close_slot(0) == 0 && sv_deinit() == 0);
    return milliseconds;
}

static void exercise_song_batch(const char* old_path, const char* new_path) {
    table_init(); sample_bank_init();
    table_set_section_step_count(0, 4, 0);
    table_append_section(4, -1, 0);
    assert(table_get_sections_count() == 2);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
        SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    assert(sv_open_slot(0) == 0 && sv_lock_slot(0) == 0);
    const int old_module = sv_new_module(0, "Sampler", "Previous", 0, 0, 0);
    const int mic_module = sv_new_module(0, "Sampler", "Song take", 0, 0, 0);
    const int remap_module = sv_new_module(0, "Sampler", "Remapped take", 0, 0, 0);
    assert(old_module > 0 && mic_module > 0 && remap_module > 0);
    assert(sv_connect_module(0, old_module, 0) == 0);
    assert(sv_connect_module(0, mic_module, 0) == 0);
    assert(sv_connect_module(0, remap_module, 0) == 0);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_section_patterns[section] = -1;
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
        for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) g_sampler_modules[layer][slot] = -1;
        g_sampler_modules[layer][0] = old_module;
        g_sampler_modules[layer][1] = mic_module;
        g_sampler_modules[layer][2] = remap_module;
    }
    g_preview_dry_sampler_modules[0] = old_module;
    g_preview_dry_sampler_modules[1] = mic_module;
    g_preview_dry_sampler_modules[2] = remap_module;
    const int pattern0 = sv_new_pattern(0, -1, 0, 0, MAX_SEQUENCER_COLS, 4, 0, "Section 1");
    const int pattern1 = sv_new_pattern(0, -1, 4, 0, MAX_SEQUENCER_COLS, 4, 0, "Section 2");
    assert(pattern0 >= 0 && pattern1 >= 0);
    g_section_patterns[0] = pattern0; g_section_patterns[1] = pattern1;
    assert(sv_unlock_slot(0) == 0);
    g_sunvox_initialized = 1; g_engine_generation.fetch_add(1);
    assert(sample_bank_load_with_id(0, old_path, "old-song") == 0);
    table_set_cell_ex(0, 0, 0, -1, -1, -1, 0, 0);
    table_set_cell_ex(4, 0, 0, -1, -1, -1, 0, 0);
    assert(sunvox_wrapper_load_unused_sample(1, new_path) == 0);
    assert(sample_bank_prepare_mic_decoder(1, new_path) == 0);
    Cell original[MAX_SEQUENCER_STEPS]{};
    for (int row = 0; row < MAX_SEQUENCER_STEPS; ++row)
        original[row] = *table_get_cell(row, 0);
    std::vector<MicPreparedPublication> batch(2);
    for (int section = 0; section < 2; ++section) {
        bool erase[MAX_SEQUENCER_STEPS]{};
        const int start = section * 4;
        for (int row = start; row < start + 4; ++row) erase[row] = true;
        assert(mic_prepare_publication(batch[section], 1, start, 0, new_path,
            "one-song-take", original[start], original, erase, MAX_SEQUENCER_STEPS, true));
        auto& sample = batch[section].sample;
        sample.mic_mode = 2; sample.mic_pass_count = 4;
        sample.mic_period_frames = 48000; sample.mic_total_frames = 192000;
        assert(mic_prepare_subtrack_anchor(batch[section], section * 96000, 2, 96000));
    }
    std::atomic<uint32_t> generation{7};
    auto changed = batch;
    changed[1].original[0].settings.volume = .5f;
    assert(mic_commit_song_publication(changed, generation, 7) == -1);
    assert(!sample_bank_is_loaded(1) && table_get_cell(0, 0)->sample_slot == 0 &&
           table_get_cell(4, 0)->sample_slot == 0);
    forbid_allocations.store(true);
    const int result = mic_commit_song_publication(batch, generation, 7);
    forbid_allocations.store(false);
    assert(result == 1 && sample_bank_is_loaded(1));
    assert(table_get_cell(0, 0)->sample_slot == 1 &&
           table_get_cell(4, 0)->sample_slot == 1 &&
           table_get_cell(4, 0)->mic_start_frame == 96000 &&
           table_get_cell(4, 0)->mic_pass_count == 2);
    assert(sv_lock_slot(0) == 0);
    assert(sv_get_pattern_data(0, pattern0)[0].module == mic_module + 1);
    assert(sv_get_pattern_data(0, pattern1)[0].module == mic_module + 1);
    assert(sv_unlock_slot(0) == 0);
    test_playback.song_mode = 1;
    test_playback.bpm = 120;
    test_playback.sections_loops_num_storage[0] = 1;
    test_playback.sections_loops_num_storage[1] = 1;
    sunvox_wrapper_set_playback_mode(1, 0, 0);
    assert(sunvox_wrapper_play() == 0);
    float audio[960]{};
    for (int block = 0; block < 100; ++block)
        assert(sv_audio_callback(audio, 480, 0, sv_get_ticks()) >= 0);
    assert(g_song_subtrack_active_slot[0] == 1);
    assert(sv_lock_slot(0) == 0);
    assert(sv_sampler_has_active_voices(0, mic_module) == 1);
    assert(sv_unlock_slot(0) == 0);
    test_playback.sections_loops_num_storage[0] = 2;
    sunvox_wrapper_note_pass_boundary(pattern0, pattern1, 0);
    assert(g_song_subtrack_active_slot[0] == 1);
    assert(hypnopitch_cell_should_sustain(pattern0, 0, 0, mic_module) == 1);
    // Copy/reorder/delete can make adjacent sections point to nonadjacent
    // source ranges. The next anchor must restart at its own file offset.
    assert(table_set_mic_cell_metadata(4, 0, 120000, 2, 72000) == 0);
    sunvox_wrapper_note_pass_boundary(pattern0, pattern1, 0);
    assert(g_song_subtrack_active_slot[0] == -1);
    assert(hypnopitch_cell_should_sustain(pattern0, 0, 0, mic_module) == 0);
    assert(table_set_mic_cell_metadata(4, 0, 96000, 2, 96000) == 0);
    g_song_subtrack_active_slot[0] = 1;
    g_song_subtrack_restart[0] = false;
    sunvox_wrapper_note_pass_boundary(pattern0, pattern0, 1);
    assert(g_song_subtrack_active_slot[0] == 1);
    assert(hypnopitch_cell_should_sustain(pattern0, 0, 0, mic_module) == 1);
    // A missing third part is silent; the voice may not read section 2 early.
    sunvox_wrapper_note_pass_boundary(pattern0, pattern0, 2);
    assert(g_song_subtrack_active_slot[0] == -1);
    assert(hypnopitch_cell_should_sustain(pattern0, 0, 0, mic_module) == 0);
    g_song_subtrack_active_slot[0] = 1;
    g_song_subtrack_restart[0] = false;
    test_playback.sections_loops_num_storage[0] = 1;
    sunvox_wrapper_note_pass_boundary(pattern0, pattern1, 0);
    assert(g_song_subtrack_active_slot[0] == -1);
    assert(hypnopitch_cell_should_sustain(pattern0, 0, 0, mic_module) == 0);
    sunvox_wrapper_stop();
    // The later section's anchor can start the same file at its own offset.
    assert(hypnopitch_cell_should_trigger(pattern1, 0, 0, 0, 0) == 1);
    assert(g_song_subtrack_active_slot[0] == 1);
    assert(sv_lock_slot(0) == 0);
    assert(sv_sampler_par(0, mic_module, 0, 8, 0, 0) == 96000);
    assert(sv_unlock_slot(0) == 0);
    sunvox_wrapper_set_playback_mode(0, 1, 0);
    assert(sv_lock_slot(0) == 0);
    assert(sv_sampler_par(0, mic_module, 0, 0, 0, 0) == 96000);
    assert(sv_sampler_par(0, mic_module, 0, 1, 0, 0) == 96000);
    assert(sv_sampler_par(0, mic_module, 0, 2, 0, 0) == 1);
    assert(sv_unlock_slot(0) == 0);
    sunvox_wrapper_set_playback_mode(1, 0, 0);
    assert(sample_bank_set_mic_metadata(1, 2, 4, 48000, 192000, new_path) == 0);
    std::vector<MicSubtrackPass> edit_map{
        {0, 0, 48000, {{0, 0, 48000}}},
        {0, 1, 48000, {{48000, 0, 48000}}},
        {1, 0, 48000, {{96000, 0, 48000}}},
        {1, 1, 48000, {{144000, 0, 48000}}}};
    for (auto& pass : edit_map) pass.steps = pass.base_steps = 4;
    assert(mic_subtrack_write_wav_map(new_path, edit_map));
    table_insert_step(0, 2, 1);
    table_delete_step(0, 1, 1);
    assert(table_get_section_step_count(0) == 4); // Unsupported middle edits leave lane intact.
    // A copied lane in another mic column shares this one playback asset.
    table_set_cell_ex(0, 1, 1, -1, -1, -1, 0, 1);
    table_set_cell_ex(4, 1, 1, -1, -1, -1, 0, 1);
    assert(table_set_mic_cell_metadata(0, 1, 0, 2, 96000) == 0);
    assert(table_set_mic_cell_metadata(4, 1, 96000, 2, 96000) == 0);
    table_insert_step(0, 4, 1);
    assert(table_get_section_step_count(0) == 5 &&
           table_get_section_start_step(1) == 5 &&
           table_get_cell(0, 0)->sample_slot == 2 &&
           table_get_cell(5, 0)->sample_slot == 2 &&
           table_get_cell(0, 1)->sample_slot == 2 &&
           table_get_cell(5, 1)->sample_slot == 2 &&
           table_get_cell(0, 0)->mic_section_frames == 120000 &&
           table_get_cell(5, 0)->mic_start_frame == 120000 &&
           table_get_cell(5, 0)->mic_section_frames == 96000);
    const Sample* resized = sample_bank_get_sample(2);
    assert(resized && resized->loaded && resized->mic_total_frames == 216000);
    std::vector<MicSubtrackPass> resized_map;
    assert(mic_subtrack_read_wav_map(resized->file_path, resized_map));
    assert(resized_map.size() == 4 && resized_map[0].duration == 60000 &&
           resized_map[2].duration == 48000);
    const std::string resized_path = resized->file_path;
    const char* hidden_source = "/tmp/hypnopitch-publication-hidden-source.wav";
    assert(rename(new_path, hidden_source) == 0);
    table_insert_step(0, 5, 1); // Preparation fails: no source; no row or slot change.
    assert(table_get_section_step_count(0) == 5 &&
           table_get_cell(0, 0)->sample_slot == 2);
    assert(rename(hidden_source, new_path) == 0);
    table_delete_step(0, 4, 1);
    assert(table_get_section_step_count(0) == 4 &&
           table_get_cell(0, 0)->sample_slot == 1 &&
           table_get_cell(4, 0)->mic_start_frame == 96000 &&
           sample_bank_get_sample(1)->mic_total_frames == 192000);
    std::vector<MicSubtrackPass> restored_map;
    assert(mic_subtrack_read_wav_map(sample_bank_get_sample(1)->file_path, restored_map));
    assert(restored_map[0].duration == 48000 &&
           restored_map[0].spans[0].length == 48000);
    const std::string restored_path = sample_bank_get_sample(1)->file_path;
    // Loop punch-ins can anchor below row zero; end resize must find them.
    table_clear_cell(0, 0, 0);
    table_set_cell_ex(2, 0, 1, -1, -1, -1, 0, 1);
    assert(table_set_mic_cell_metadata(2, 0, 0, 2, 96000) == 0);
    sunvox_wrapper_set_playback_mode(0, 0, 0);
    table_delete_step(0, 3, 1);
    assert(table_get_section_step_count(0) == 3 &&
           table_get_cell(2, 0)->sample_slot == 2 &&
           table_get_cell(2, 0)->mic_pass_count == 2);
    const std::string loop_path = sample_bank_get_sample(2)->file_path;
    table_delete_section(0, 1);
    assert(table_get_sections_count() == 1 &&
           table_get_cell(0, 0)->sample_slot == 1 &&
           table_get_cell(0, 1)->sample_slot == 1 &&
           table_get_cell(0, 0)->mic_start_frame == 0 &&
           sample_bank_get_sample(1)->mic_total_frames == 96000);
    std::vector<MicSubtrackPass> deleted_section_map;
    assert(mic_subtrack_read_wav_map(sample_bank_get_sample(1)->file_path,
           deleted_section_map));
    assert(deleted_section_map.size() == 2 &&
           deleted_section_map[0].spans[0].source == 96000);
    const std::string delete_path = sample_bank_get_sample(1)->file_path;
    assert(rename(new_path, hidden_source) == 0);
    table_append_section(4, 0, 1);
    assert(table_get_sections_count() == 1 && table_get_cell(0, 0)->sample_slot == 1);
    assert(rename(hidden_source, new_path) == 0);
    table_append_section(4, 0, 1); // Duplicate the surviving mic section.
    assert(table_get_sections_count() == 2 &&
           table_get_cell(0, 0)->sample_slot == 2 &&
           table_get_cell(4, 0)->sample_slot == 2 &&
           table_get_cell(4, 0)->mic_start_frame == 96000 &&
           sample_bank_get_sample(2)->mic_total_frames == 192000);
    const std::string copy_path = sample_bank_get_sample(2)->file_path;
    table_reorder_section(1, 0, 1);
    assert(table_get_cell(0, 0)->sample_slot == 1 &&
           table_get_cell(4, 0)->sample_slot == 1 &&
           table_get_cell(4, 0)->mic_start_frame == 96000);
    std::vector<MicSubtrackPass> reordered_map;
    assert(mic_subtrack_read_wav_map(sample_bank_get_sample(1)->file_path,
           reordered_map));
    assert(reordered_map.size() == 4 &&
           reordered_map[0].spans[0].source == 96000 &&
           reordered_map[2].spans[0].source == 96000);
    const std::string reorder_path = sample_bank_get_sample(1)->file_path;
    table_set_cell_ex(4, 0, 0, -1, -1, -1, 0, 0);
    assert(table_paste_section(0, 1, 1) == 1);
    assert(table_get_cell(0, 0)->sample_slot == 2 &&
           table_get_cell(4, 0)->sample_slot == 2 &&
           table_get_cell(4, 1)->sample_slot == 2 &&
           table_get_cell(4, 0)->mic_pass_count == 2 &&
           table_get_cell(4, 0)->mic_start_frame == 96000);
    const std::string paste_path = sample_bank_get_sample(2)->file_path;
    remove(resized_path.c_str());
    remove(restored_path.c_str());
    remove(loop_path.c_str());
    remove(delete_path.c_str());
    remove(copy_path.c_str());
    remove(reorder_path.c_str());
    remove(paste_path.c_str());
    sample_bank_cleanup(); g_sunvox_initialized = 0;
    assert(sv_close_slot(0) == 0 && sv_deinit() == 0);
    puts("Song mic batch: both sections publish together, conflict leaves both intact, no C++ allocation during commit");
}

// Render three phase-aligned voices sharing one sample. One belongs to a
// different layer; changing flags must gate voices, never the shared module.
static std::vector<float> render_mute_case(const char* path, int scenario, bool subtracks) {
    table_init(); sample_bank_init();
    table_set_section_step_count(0, 64, 0);
    test_playback = {}; test_playback.bpm = 120;
    g_song_mode = 0;
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
        SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    assert(sv_open_slot(0) == 0);
    assert(sv_lock_slot(0) == 0);
    const int sampler = sv_new_module(0, "Sampler", "Shared gate test", 0, 0, 0);
    assert(sampler > 0 && sv_sampler_load(0, sampler, path, -1) == 0);
    assert(sv_connect_module(0, sampler, 0) == 0);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_section_patterns[section] = -1;
    for (auto& layer : g_sampler_modules) for (auto& slot : layer) slot = sampler;
    const int pattern = sv_new_pattern(0, -1, 0, 0, MAX_SEQUENCER_COLS, 64, 0, "Mute and solo");
    assert(pattern >= 0);
    g_section_patterns[0] = pattern;
    assert(sv_pattern_set_flags(0, pattern, SV_PATTERN_FLAG_NO_NOTES_OFF, 1) == 0);
    assert(sv_unlock_slot(0) == 0);
    g_sunvox_initialized = 1;
    assert(sample_bank_load_with_id(0, path, "gate-test") == 0);
    g_subtrack_started[0][0] = false;
    g_subtrack_started[0][1] = false;
    g_subtrack_started[0][4] = false;
    if (subtracks) {
        auto* sample = sample_bank_get_sample(0);
        sample->mic_mode = 2; sample->mic_pass_count = 2;
        sample->mic_period_frames = 96000; sample->mic_total_frames = 192000;
    }
    for (int column : {0, 1, 4}) {
        table_set_cell_ex(0, column, 0, .2f, 1.f, .5f, 0, 0);
        // The same gate must cover continuous mic lanes and ordinary samples.
        if (subtracks) assert(table_set_mic_cell_metadata(0, column, 0, 2, 192000) == 0);
    }
    if (scenario == 5) table_set_layer_col_mute(0, 0, 1); // Muted before pattern sync/note-on.
    sunvox_wrapper_sync_section(0);
    assert(sv_get_pattern_data(0, pattern)[0].note != 0); // Muting retains notes.
    float warm[960]{};
    assert(sv_audio_callback(warm, 480, 0, sv_get_ticks()) >= 0);
    assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
    std::vector<float> audio(24000 * 2);
    for (int frame = 0; frame < 24000; frame += 48) {
        if (frame == 4800) {
            if (scenario == 1 || scenario == 6) table_set_layer_col_mute(0, 0, 1);
            if (scenario == 2) table_set_layer_mute(0, 1);
            if (scenario == 3) table_set_layer_col_solo(0, 0, 1);
            if (scenario == 4) table_set_layer_solo(1, 1);
            if (scenario == 5) table_set_layer_col_mute(0, 0, 0);
        }
        if (scenario == 6 && frame == 4896) table_set_layer_col_mute(0, 0, 0);
        if (frame == 9600) {
            table_set_layer_col_mute(0, 0, 0);
            table_set_layer_mute(0, 0);
            table_set_layer_col_solo(0, 0, 0);
            table_set_layer_solo(1, 0);
        }
        assert(sv_audio_callback(audio.data() + frame * 2, 48, 0, sv_get_ticks()) >= 0);
    }
    sample_bank_cleanup(); g_sunvox_initialized = 0;
    assert(sv_close_slot(0) == 0 && sv_deinit() == 0);
    return audio;
}

static void exercise_live_mute(const char* path) {
    for (bool subtracks : {false, true}) {
        const auto reference = render_mute_case(path, 0, subtracks);
        for (int scenario = 1; scenario <= 6; ++scenario) {
            const auto audio = render_mute_case(path, scenario, subtracks);
            const float muted_ratio = scenario == 2 || scenario == 4 ? 1.f / 3.f : 2.f / 3.f;
            double energy = 0;
            for (int frame = 0; frame < 24000; ++frame) {
                float ratio = 1.f;
                if (scenario == 6) {
                    if (frame >= 4800 && frame < 4896) ratio = 1.f - (frame - 4800 + 1) / 720.f;
                    else if (frame >= 4896 && frame < 5136) ratio = 1.f - (96.f / 720.f) * (1.f - (frame - 4896 + 1) / 240.f);
                } else if (scenario == 5) {
                    if (frame < 4800) ratio = 2.f / 3.f;
                    else if (frame < 5040) ratio = 2.f / 3.f + (frame - 4800 + 1) / 720.f;
                } else if (frame >= 4800 && frame < 9600) {
                    ratio = frame < 5040
                        ? 1.f + (muted_ratio - 1.f) * (frame - 4800 + 1) / 240.f
                        : muted_ratio;
                } else if (frame >= 9600 && frame < 9840) {
                    ratio = muted_ratio + (1.f - muted_ratio) * (frame - 9600 + 1) / 240.f;
                }
                for (int channel = 0; channel < 2; ++channel) {
                    const int index = frame * 2 + channel;
                    assert(fabsf(audio[index] - reference[index] * ratio) < 2e-5f);
                    energy += reference[index] * reference[index];
                }
            }
            assert(energy > 1);
        }
    }
    puts("Live mute/solo: columns, layers, shared sample, mic voice, muted note-on, exact 5 ms ramps, immediate in-position unmute");
}

// Edit held voices at non-period-aligned frames. Comparing against the original
// stream catches retriggers/seeks as well as incorrect gain and shared-slot leaks.
static std::vector<float> render_volume_case(const char* path, int scenario,
                                            bool subtracks, bool shared) {
    table_init(); sample_bank_init();
    table_set_section_step_count(0, 16, 0);
    if (scenario == 5) table_append_section(16, -1, 0);
    test_playback = {}; test_playback.bpm = 120;
    g_song_mode = scenario == 5;
    g_song_subtrack_section.store(0);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
        SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    assert(sv_open_slot(0) == 0 && sv_lock_slot(0) == 0);
    const int sampler = sv_new_module(0, "Sampler", "Live volume", 0, 0, 0);
    assert(sampler > 0 && sv_sampler_load(0, sampler, path, -1) == 0);
    assert(sv_connect_module(0, sampler, 0) == 0);
    for (auto& pattern : g_section_patterns) pattern = -1;
    for (auto& layer : g_sampler_modules) for (auto& slot : layer) slot = sampler;
    const int pattern = sv_new_pattern(0, -1, 0, 0, MAX_SEQUENCER_COLS, 16, 0, "Live volume");
    g_section_patterns[0] = pattern;
    assert(pattern >= 0 && sv_pattern_set_flags(0, pattern, SV_PATTERN_FLAG_NO_NOTES_OFF, 1) == 0);
    assert(sv_unlock_slot(0) == 0);
    g_sunvox_initialized = 1;
    assert(sample_bank_load_with_id(0, path, "live-volume") == 0);
    auto* sample = sample_bank_get_sample(0);
    sample->mic_mode = subtracks ? 2 : 0;
    sample->mic_pass_count = 2; sample->mic_period_frames = 96000;
    sample->mic_total_frames = 192000;
    sample_bank_set_sample_volume(0, .8f);
    for (int column : {0, 1}) {
        g_subtrack_started[0][column] = false;
        g_song_subtrack_active_slot[column].store(-1);
        g_song_subtrack_restart[column].store(false);
    }
    table_set_cell_ex(0, 0, 0, scenario == 2 ? 0.f : scenario == 3 ? -1.f : .8f, 1, .5f, 0, 0);
    if (shared) table_set_cell_ex(0, 1, 0, .4f, 1, .5f, 0, 0);
    if (subtracks) {
        assert(table_set_mic_cell_metadata(0, 0, 0, 2, 192000) == 0);
        if (shared) assert(table_set_mic_cell_metadata(0, 1, 0, 2, 192000) == 0);
    }
    if (scenario == 5) {
        table_set_cell_ex(16, 0, 0, .4f, 1, .5f, 0, 0);
        assert(table_set_mic_cell_metadata(16, 0, 96000, 1, 96000) == 0);
        if (shared) {
            table_set_cell_ex(16, 1, 0, .4f, 1, .5f, 0, 0);
            assert(table_set_mic_cell_metadata(16, 1, 96000, 1, 96000) == 0);
        }
    }
    sunvox_wrapper_sync_section(0);
    auto snapshot = std::make_unique<TableState>(*table_get_state_ptr());
    float warm[960]{};
    assert(sv_audio_callback(warm, 480, 0, sv_get_ticks()) >= 0);
    assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
    std::vector<float> audio(144000 * 2);
    for (int frame = 0; frame < 144000; frame += 48) {
        if (scenario != 0) {
            const int row = scenario == 5 ? 16 : 0;
            if (frame == 4848) {
                if (scenario == 5) g_song_subtrack_section.store(1);
                else if (scenario == 3) sample_bank_set_sample_volume(0, .4f);
                else table_set_cell_settings(row, 0, .4f, 1, .5f, 0);
            }
            if (frame == 14400 || frame == 100032) {
                if (scenario == 3) sample_bank_set_sample_volume(0, 0);
                else table_set_cell_settings(row, 0, 0, 1, .5f, 0);
            }
            if (frame == 24000 || frame == 110016) {
                if (scenario == 3) sample_bank_set_sample_volume(0, .8f);
                else if (scenario == 4) table_apply_state(snapshot.get());
                else table_set_cell_settings(row, 0, .8f, 1, .5f, 0);
            }
        }
        assert(sv_audio_callback(audio.data() + frame * 2, 48, 0, sv_get_ticks()) >= 0);
    }
    sample_bank_cleanup(); g_sunvox_initialized = 0;
    assert(sv_close_slot(0) == 0 && sv_deinit() == 0);
    g_song_mode = 0;
    return audio;
}

static void exercise_live_volume(const char* path) {
    const float full = (int(.8f * 128) - 1) * 2;
    const float half = (int(.4f * 128) - 1) * 2;
    for (bool subtracks : {false, true}) for (bool shared : {false, true}) {
        const auto reference = render_volume_case(path, 0, subtracks, shared);
        const float other = shared ? half : 0;
        for (int scenario = 1; scenario <= (subtracks ? 5 : 4); ++scenario) {
            const auto audio = render_volume_case(path, scenario, subtracks, shared);
            if (scenario == 1 && !shared) {
                int intermediate = 0;
                float previous = 1.f;
                for (int frame = 4848; frame < 9648; ++frame) {
                    const int i = frame * 2;
                    if (fabsf(reference[i]) < .002f) continue;
                    const float gain = audio[i] / reference[i];
                    assert(gain >= half / full - .001f && gain <= 1.001f);
                    assert(gain <= previous + .001f && previous - gain < .03f);
                    if (gain < .99f && gain > half / full + .01f) ++intermediate;
                    previous = gain;
                }
                assert(intermediate > 100); // A fade, rather than an abrupt level jump.
            }
            double energy = 0;
            for (int frame = 0; frame < 144000; ++frame) {
                // Allow Sampler's existing velocity-envelope interpolation to settle.
                if ((frame >= 4848 && frame < 9648) ||
                    (frame >= 14400 && frame < 19200) ||
                    (frame >= 24000 && frame < 28800) ||
                    (frame >= 100032 && frame < 104832) ||
                    (frame >= 110016 && frame < 114816)) continue;
                float wanted = full;
                if (scenario == 2 && frame < 4848) wanted = 0;
                if (frame >= 9648 && frame < 14400) wanted = half;
                if ((frame >= 19200 && frame < 24000) ||
                    (frame >= 104832 && frame < 110016)) wanted = 0;
                const float ratio = (wanted + other) / (full + other);
                for (int channel = 0; channel < 2; ++channel) {
                    const int i = frame * 2 + channel;
                    if (fabsf(audio[i] - reference[i] * ratio) >= 2e-5f) {
                        fprintf(stderr, "live volume mismatch subtracks=%d shared=%d scenario=%d frame=%d audio=%g reference=%g ratio=%g\n",
                            subtracks, shared, scenario, frame, audio[i], reference[i], ratio);
                        assert(false);
                    }
                    energy += reference[i] * reference[i];
                }
            }
            assert(energy > 1);
        }
    }
    puts("Live volume: held ordinary/mic voices, shared-slot isolation, 50%, silence, zero-start resume, inherited gain, undo, Loop wrap and current Song anchor passed");
}

static void exercise_live_pitch_case(const char* path, bool subtracks, int scenario) {
    table_init(); sample_bank_init();
    table_set_section_step_count(0, 64, 0);
    if (scenario == 3) table_append_section(64, -1, 0);
    test_playback = {}; test_playback.bpm = 120;
    g_song_mode = scenario == 3;
    g_song_subtrack_section.store(0);
    assert(sv_init(nullptr, 48000, 2, SV_INIT_FLAG_USER_AUDIO_CALLBACK |
        SV_INIT_FLAG_AUDIO_FLOAT32 | SV_INIT_FLAG_NO_DEBUG_OUTPUT) > 0);
    assert(sv_open_slot(0) == 0 && sv_lock_slot(0) == 0);
    const int sampler = sv_new_module(0, "Sampler", "Pitch isolation", 0, 0, 0);
    assert(sampler > 0 && sv_connect_module(0, sampler, 0) == 0);
    for (auto& pattern : g_section_patterns) pattern = -1;
    for (auto& layer : g_sampler_modules) for (auto& slot : layer) slot = sampler;
    const int pattern = sv_new_pattern(0, -1, 0, 0, MAX_SEQUENCER_COLS, 64, 0, "Live pitch");
    g_section_patterns[0] = pattern;
    assert(pattern >= 0 && sv_pattern_set_flags(0, pattern, SV_PATTERN_FLAG_NO_NOTES_OFF, 1) == 0);
    assert(sv_unlock_slot(0) == 0);
    g_sunvox_initialized = 1;
    assert(sample_bank_load_with_id(0, path, "pitch-test") == 0);
    auto* sample = sample_bank_get_sample(0);
    sample->mic_mode = subtracks ? 2 : 0;
    sample->mic_pass_count = 2; sample->mic_period_frames = 96000;
    sample->mic_total_frames = 192000;
    if (subtracks) assert(sunvox_wrapper_configure_mic_sample_loop(0, 192000, scenario != 3) == 0);
    for (int col : {0, 1}) {
        g_subtrack_started[0][col] = false;
        g_song_subtrack_active_slot[col].store(-1);
        g_song_subtrack_restart[col].store(false);
        table_set_cell_ex(0, col, 0, .3f, col == 0 && scenario == 1 ? -1.f : 1.f, .5f, 0, 0);
        if (subtracks) assert(table_set_mic_cell_metadata(0, col, 0, 2, 192000) == 0);
        if (scenario == 3) {
            table_set_cell_ex(64, col, 0, .3f, col == 0 ? 2.f : 1.f, .5f, 0, 0);
            assert(table_set_mic_cell_metadata(64, col, 96000, 1, 96000) == 0);
        }
    }
    table_set_cell_ex(40, 0, 0, .3f, 1.f, .5f, 0, 0);
    sunvox_wrapper_sync_section(0);
    auto snapshot = std::make_unique<TableState>(*table_get_state_ptr());
    float buffer[960]{};
    assert(sv_audio_callback(buffer, 480, 0, sv_get_ticks()) >= 0);
    assert(sunvox_wrapper_cell_source_frame(0, 0) == -1);
    // A virtual preview of the selected sound must never count as its pattern voice.
    assert(sunvox_preview_cell(40, 0, 1, .3f, .5f) == 0);
    assert(sv_audio_callback(buffer, 480, 0, sv_get_ticks()) >= 0);
    assert(sunvox_wrapper_cell_source_frame(40, 0) == -1);
    sunvox_preview_stop();
    assert(sv_audio_callback(buffer, 480, 0, sv_get_ticks()) >= 0);
    assert(sv_rewind(0, 0) == 0 && sv_play(0) == 0);
    double expected = 0, rate = 1, energy = 0;
    for (int frame = 0; frame < 144000; frame += 48) {
        double target = rate;
        if (frame == 4800 || frame == 48000) target = 2;
        if (frame == 24000) target = scenario == 2 ? 1 : .5;
        if (frame == 96000) target = 1;
        if (frame == 4800 && scenario == 3) g_song_subtrack_section.store(1);
        if (target != rate) {
            const int row = scenario == 3 ? 64 : 0;
            if (scenario == 1) sample_bank_set_sample_settings_ex(0, 1, target, 0);
            else if (scenario == 2 && frame == 24000) table_apply_state(snapshot.get());
            else table_set_cell_settings(row, 0, .3f, target, .5f, 0);
            rate = target;
        }
        assert(sv_audio_callback(buffer, 48, 0, sv_get_ticks()) >= 0);
        expected += 48 * rate;
        const int row = scenario == 3 && frame >= 4800 ? 64 : 0;
        const int observed = sunvox_wrapper_cell_source_frame(row, 0);
        const bool loops = subtracks && scenario != 3;
        if (!loops && expected >= 192000) assert(observed == -1);
        else {
            const double wanted = loops ? fmod(expected, 192000) : expected;
            if (abs(observed - (int)wanted) > 2) {
                fprintf(stderr, "pitch cursor mismatch mic=%d scenario=%d output=%d actual=%d expected=%g\n",
                    subtracks, scenario, frame, observed, wanted);
                assert(false);
            }
        }
        assert(abs(sunvox_wrapper_cell_source_frame(row, 1) - (frame + 48)) <= 2);
        assert(sunvox_wrapper_cell_source_frame(40, 0) == -1);
        if (scenario == 1 && observed >= 0) assert(sunvox_wrapper_slot_source_frame(0) >= 0);
        if (scenario == 0) assert(sunvox_wrapper_slot_source_frame(0) == -1); // Explicit cell pitch.
        for (int i = 0; i < 96; ++i) { assert(std::isfinite(buffer[i])); energy += buffer[i] * buffer[i]; }
    }
    assert(energy > 1);
    // UI snapshots must yield on contention, without waiting for a control edit.
    std::atomic<bool> entered{false}, release{false};
    std::thread owner([&] {
        NativeStateLock lock(native_state_mutex()); entered = true;
        while (!release.load()) std::this_thread::yield();
    });
    wait_for([&] { return entered.load(); });
    assert(sunvox_wrapper_cell_source_frame(0, 0) == -2);
    release = true; owner.join();
    sample_bank_cleanup(); g_sunvox_initialized = 0;
    assert(sv_close_slot(0) == 0 && sv_deinit() == 0);
    g_song_mode = 0;
}

int main() {
    const char* old_path = "/tmp/hypnopitch-publication-old.wav";
    const char* new_path = "/tmp/hypnopitch-publication-new.wav";
    fixture(old_path, 440); fixture(new_path, 660);
    const double ordinary = exercise(16, old_path, new_path);
    const double maximum = exercise(MAX_SEQUENCER_STEPS, old_path, new_path);
    exercise_song_batch(old_path, new_path);
    exercise_live_mute(old_path);
    exercise_live_volume(old_path);
    for (bool subtracks : {false, true})
        for (int scenario = 0; scenario <= (subtracks ? 3 : 2); ++scenario)
            exercise_live_pitch_case(old_path, subtracks, scenario);
    puts("Live pitch: exact retained cursors at 2x/0.5x/1x, shared-slot isolation, inherited/explicit settings, restore, source wrap/end, Song anchor, preview exclusion and busy snapshots passed");
    remove(old_path); remove(new_path);
    printf("Mic publication: real SunVox, coherent reads/conflicts, no C++ allocations; commit %.3f ms / max %.3f ms\n",
        ordinary, maximum);
}
