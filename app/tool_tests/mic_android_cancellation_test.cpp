// Host check of the production Android state machine, with controlled engine
// dependencies. Build with android_mic_recording's LocalVQE frontend source.
#include <atomic>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <thread>

extern "C" int playback_set_mic_duplex(int);
#include "../native/android_mic_recording.cpp"

static PlaybackState test_playback{};
static Cell test_cells[48][2]{};
static std::atomic<bool> load_entered{false}, release_load{false};
static bool block_decoder = false;
static int load_result = 0, decoder_calls = 0, publications = 0;
static int input_releases = 0;

template<class Predicate> static void wait_for(Predicate ready) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(2);
    while (!ready()) {
        assert(std::chrono::steady_clock::now() < deadline && "worker timed out");
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
}

static int controlled_load() {
    load_entered.store(true);
    wait_for([] { return release_load.load(); });
    return load_result;
}

extern "C" {
int sunvox_wrapper_lock_state() { return 0; }
void sunvox_wrapper_unlock_state(int) {}
int sunvox_wrapper_try_lock_state() { return 0; }
int playback_set_mic_duplex(int enabled) {
    if (!enabled) ++input_releases;
    return 0;
}
const PlaybackState* playback_get_state_ptr() { return &test_playback; }
MicPlaybackState playback_get_mic_state() {
    return {test_playback.bpm, test_playback.current_section, test_playback.current_step,
        test_playback.is_playing, test_playback.song_mode};
}
int table_get_max_steps() { return 48; }
int table_get_max_cols() { return 2; }
int table_get_section_start_step(int section) { return section == 0 ? 0 : 16; }
int table_get_section_step_count(int section) { return section == 0 ? 16 : 32; }
Cell* table_get_cell(int row, int col) {
    return row >= 0 && row < 48 && col >= 0 && col < 2 ? &test_cells[row][col] : nullptr;
}
void table_begin_edit_transaction() {}
void table_end_edit_transaction(int) {}
void table_clear_cell(int row, int col, int) { test_cells[row][col].sample_slot = -1; }
void table_set_cell_ex(int row, int col, int sample, float, float, float, int, int) {
    test_cells[row][col].sample_slot = sample;
}
int sample_bank_is_loaded(int) { return 0; }
Sample* sample_bank_get_sample(int) { return nullptr; }
double sample_bank_get_duration_seconds(int) { return 0; }
void sample_bank_publish_mic(int, const char*, const char*) { ++publications; }
int sample_bank_prepare_mic_decoder(int, const char*) {
    ++decoder_calls;
    return block_decoder ? controlled_load() : 0;
}
int sunvox_wrapper_load_unused_sample(int, const char*) {
    return block_decoder ? 0 : controlled_load();
}
int sunvox_wrapper_section_for_pattern(int pattern) { return pattern; }
}

bool android_mic_dtln_process(const float*, const float*, uint32_t, float*, const char*,
    std::atomic<uint32_t>*, uint32_t, void (*)(int), char*, size_t) { return false; }
bool android_mic_nkf_process(const float*, const float*, uint32_t, float*, const char*,
    std::atomic<uint32_t>*, uint32_t, void (*)(int), char*, size_t) { return false; }
bool android_mic_vocals_process(const float*, uint32_t, float*, const char*,
    std::atomic<uint32_t>*, uint32_t, void (*)(int), char*, size_t) { return false; }

// Engine/table publication has its own production integration suite. This
// controlled handoff keeps this harness focused on recorder cancellation.
bool mic_prepare_publication(MicPreparedPublication& prepared, int sample,
    int row, int col, const char*, const char*, const Cell&, const Cell*, const bool*, int, bool) {
    prepared.slot = sample; prepared.destination = row; prepared.column = col;
    return true;
}
int mic_commit_publication(const MicPreparedPublication& prepared,
    const std::atomic<uint32_t>& token, uint32_t expected) {
    NativeAudioEditLock edit;
    if (!edit) return 0;
    if (token.load() != expected) return -1;
    ++publications;
    test_cells[prepared.destination][prepared.column].sample_slot = prepared.slot;
    return 1;
}

static void reset() {
    overdub.enabled = false; overdub.sources.clear();
    state.loop_mode_choice.store(0);
    for (auto& row : test_cells) for (auto& cell : row) {
        cell = {};
        cell.sample_slot = -1;
    }
    original_rows = 48;
    std::fill_n(erase_rows, MAX_SEQUENCER_STEPS, false);
    for (int row = 0; row < 48; ++row) original_column[row] = test_cells[row][0];
    generation.store(42);
    ready_generation.store(42);
    cancelled_generation.store(UINT32_MAX);
    route_fault.store(false);
    audio_callbacks.store(0);
    state.capture_phase.store(4);
    state.target_column.store(0);
    song.store(false);
    load_entered.store(false);
    release_load.store(false);
    block_decoder = false;
    load_result = decoder_calls = publications = 0;
    input_releases = 0;
    assert(mic_recording_publish(2, 0, 0, "/tmp/mic-cancel-test.wav", "project_mic_test") == 0);
}

static std::thread start_worker() {
    worker_running.store(true);
    return std::thread([] { worker_main(nullptr); });
}

static void stop_worker(std::thread& thread) {
    worker_running.store(false);
    thread.join();
}

static void render_callback() {
    float input[480]{}, reference[960]{};
    mic_recording_render_begin(480);
    mic_recording_audio_callback(input, reference, 480);
    mic_recording_render_end();
}

static void cancel_loading(bool decoder, int result) {
    reset();
    block_decoder = decoder;
    load_result = result;
    auto thread = start_worker();
    wait_for([] { return load_entered.load(); });
    const auto token = mic_recording_cancel();
    assert(state.capture_phase.load() == 9);
    release_load.store(true);
    wait_for([] { return state.capture_phase.load() == 1; });
    render_callback();
    stop_worker(thread);
    assert(generation.load() == token);
    assert(state.generation == token && state.phase == 1);
    assert(publications == 0 && test_cells[0][0].sample_slot == -1);
    assert(decoder_calls == (decoder ? 1 : 0));
}

static void publish_or_cancel_pending(bool cancel) {
    reset();
    release_load.store(true);
    auto thread = start_worker();
    wait_for([] { return state.capture_phase.load() == 6; });
    if (cancel) mic_recording_cancel();
    render_callback();
    wait_for([&] { return state.capture_phase.load() == (cancel ? 1 : 7); });
    stop_worker(thread);
    assert(publications == (cancel ? 0 : 1));
    assert(test_cells[0][0].sample_slot == (cancel ? -1 : 2));
}

static void cancellation_waits_for_render() {
    reset();
    state.capture_phase.store(2);
    song_file = tmpfile();
    reference_file = tmpfile();
    assert(song_file && reference_file);
    // Simulate a callback paused between SunVox rendering and capture completion.
    mic_recording_render_begin(480);
    auto thread = start_worker();
    const auto token = mic_recording_cancel();
    const auto version = state.version.load();
    wait_for([&] { return state.version.load() >= version + 4; });
    assert(state.capture_phase.load() == 9);
    // An old callback's completion/fault must not resurrect processing or Error.
    int expected = 2;
    assert(!state.capture_phase.compare_exchange_strong(expected, 3));
    fail_in_phase(2, "late callback failure");
    assert(state.capture_phase.load() == 9);
    mic_recording_render_end();
    wait_for([] { return state.capture_phase.load() == 1; });
    stop_worker(thread);
    assert(state.generation == token);
    assert(song_file == nullptr && reference_file == nullptr);
    assert(publications == 0 && audio_callbacks.load() == 0);
}

static void capture_uses_both_output_channels() {
    reset();
    test_playback.bpm = 120;
    test_playback.current_section = 0;
    test_playback.current_step = 0;
    test_playback.is_playing = 1;
    state.capture_phase.store(1);
    rendered.store(48000);
    assert(mic_recording_start_loop("/tmp/mic-capture-test.wav") == 0);
    float input[480]{}, output[960]{};
    for (int i = 0; i < 480; ++i) output[i * 2 + 1] = .5f;
    mic_recording_render_begin(480);
    mic_recording_audio_callback(input, output, 480);
    mic_recording_render_end();
    assert(recorded.load() == 480);
    for (int i = 0; i < 480; ++i) {
        assert(output[i * 2] == .25f && output[i * 2 + 1] == .25f);
    }
    assert(reference_spool.flush(reference_file));
    MicAudioBuffer captured(480);
    assert(read_song_range(reference_file, 0, captured));
    for (float value : captured) assert(value == .25f);
    close_song_file();
    // Ordinary playback, including a prepared but idle MIC graph, stays stereo.
    state.capture_phase.store(1);
    output[0] = .1f; output[1] = .7f;
    mic_recording_render_begin(480);
    mic_recording_audio_callback(input, output, 480);
    mic_recording_render_end();
    assert(output[0] == .1f && output[1] == .7f);
}

static void route_fault_does_not_publish_or_break_cancellation() {
    reset();
    auto thread = start_worker();
    wait_for([] { return load_entered.load(); });
    mic_recording_report_route_error();
    release_load.store(true);
    wait_for([] { return state.capture_phase.load() == 8; });
    render_callback();
    assert(publications == 0 && test_cells[0][0].sample_slot == -1);
    const auto token = mic_recording_cancel();
    wait_for([] { return state.capture_phase.load() == 1; });
    stop_worker(thread);
    assert(state.phase == 1 && state.generation == token);
    assert(ready_generation.load() == token);
    assert(mic_recording_start_loop("/tmp/mic-broken-route.wav") != 0);
    assert(state.capture_phase.load() == 8);
    assert(strcmp(mic_recording_error(), kRouteError) == 0);
}

static void old_ready_prefix_cannot_acknowledge_new_cancellation() {
    reset();
    state.capture_phase.store(1);
    ready_generation.store(41);
    generation.store(43); // Cancel token allocated before its phase transition.
    publish_prefix();
    assert(state.phase == 1 && state.generation == 41);
    state.capture_phase.store(9);
    audio_callbacks.store(1);
    auto thread = start_worker();
    assert(ready_generation.load() == 41);
    audio_callbacks.store(0);
    wait_for([] { return state.capture_phase.load() == 1; });
    stop_worker(thread);
    assert(state.generation == 43);
}

static void loop_destination_is_resolved_when_playback_starts() {
    reset();
    state.capture_phase.store(1);
    test_playback.bpm = 120;
    test_playback.current_section = 0;
    test_playback.current_step = 0;
    test_playback.is_playing = 0;
    rendered.store(48000);
    assert(mic_recording_start_loop("/tmp/mic-anchor-test.wav") == 0);
    assert(state.first_step.load() == -1 && take_start.load() == 0);

    // Play selects a different section from the stale stopped native transport.
    test_playback.current_section = 1;
    test_playback.current_step = 16;
    test_playback.is_playing = 1;
    render_callback();
    assert(first_section == 1);
    assert(state.first_step.load() == 16 && state.saved_step.load() == 16);
    assert(loop_tape.period == 192000); // 32 steps at 120 BPM / 48 kHz.
    assert(take_start.load() == 48000 && recorded.load() == 480);

    // Subsequent callbacks must not move the take's destination or period.
    test_playback.current_section = 0;
    test_playback.current_step = 0;
    render_callback();
    assert(first_section == 1 && state.saved_step.load() == 16);
    assert(loop_tape.period == 192000);

    // A live punch-in keeps its original row even if transport later changes.
    state.capture_phase.store(1);
    test_playback.current_section = 1;
    test_playback.current_step = 23;
    assert(mic_recording_start_loop("/tmp/mic-live-anchor-test.wav") == 0);
    assert(state.first_step.load() == 23 && state.saved_step.load() == 23);
    test_playback.current_section = 0;
    test_playback.current_step = 0;
    render_callback();
    assert(first_section == 1 && state.saved_step.load() == 23);
    assert(loop_tape.period == 192000);
}

static void shutdown_releases_input_before_waiting_for_worker() {
    reset();
    worker_running.store(true);
    assert(pthread_create(&worker, nullptr, worker_main, nullptr) == 0);
    wait_for([] { return load_entered.load(); });
    const auto token = mic_recording_begin_shutdown();
    assert(state.capture_phase.load() == 9 && input_releases == 1);
    assert(!release_load.load()); // No worker join or model wait in begin_shutdown.
    release_load.store(true);
    wait_for([] { return state.capture_phase.load() == 1; });
    mic_recording_shutdown();
    assert(generation.load() > token && state.capture_phase.load() == 0);
    assert(publications == 0 && test_cells[0][0].sample_slot == -1);
}

static void cancellation_after_failed_preparation_is_already_off() {
    reset();
    state.capture_phase.store(8);
    assert(!worker_running.load());
    const auto token = mic_recording_begin_shutdown();
    assert(state.capture_phase.load() == 0 && state.phase == 0);
    assert(state.generation == token && input_releases == 1);
}

static void long_loop_capture_uses_disk_and_keeps_latest_pass() {
    reset();
    test_playback.bpm = 3; // 80-second section, beyond both old duration caps.
    test_playback.is_playing = 1; test_playback.song_mode = 0;
    test_playback.current_section = 0; test_playback.current_step = 0;
    state.capture_phase.store(1); state.model_choice.store(kRawModel);
    rendered.store(kRate);
    const char* destination = "/tmp/mic-long-loop-test.wav";
    assert(mic_recording_start_loop(destination) == 0);
    std::vector<float> input(kRate), output(kRate * 2);
    for (int second = 0; second < 100; ++second) {
        std::fill(input.begin(), input.end(), second / 200.f);
        mic_recording_render_begin(kRate);
        mic_recording_audio_callback(input.data(), output.data(), kRate);
        mic_recording_render_end();
        assert(state.capture_phase.load() == 2);
        assert(spool.flush(song_file) && reference_spool.flush(reference_file));
    }
    mic_recording_stop(); render_callback();
    assert(state.capture_phase.load() == 3);
    assert(recorded.load() == 100ull * kRate);
    {
        MicAudioScratchScope scratch(destination);
        assert(load_recording_section());
    }
    FILE* file = fopen(destination, "rb"); assert(file);
    uint32_t bytes = 0; fseeko(file, 40, SEEK_SET); assert(fread(&bytes, 4, 1, file) == 1);
    assert(bytes == 80 * kRate * 2);
    int16_t first = 0; assert(fread(&first, 2, 1, file) == 1);
    assert(first == 0); // De-click edge; content and timing stay unchanged.
    fseeko(file, 44 + kRate / 100 * 2, SEEK_SET);
    assert(fread(&first, 2, 1, file) == 1);
    assert(std::abs(first - (int)lrintf(.4f * 32767)) <= 1);
    fseeko(file, 44 + 21 * kRate * 2, SEEK_SET);
    assert(fread(&first, 2, 1, file) == 1);
    assert(std::abs(first - (int)lrintf(.105f * 32767)) <= 1);
    fclose(file); unlink(destination); close_song_file();
    puts("100-second capture / 80-second Loop latest-pass WAV passed");
}

static void long_song_sections_publish_separate_complete_wavs() {
    reset(); test_playback.bpm = 120; test_playback.song_mode = 1;
    test_playback.is_playing = 1; test_playback.current_section = 0;
    test_playback.current_step = 0; state.capture_phase.store(1);
    state.model_choice.store(kRawModel); rendered.store(kRate);
    assert(mic_recording_start_song("/tmp/mic-long-song-test.wav", 0) == 0);
    std::vector<float> input(kRate), output(kRate * 2);
    for (int second = 0; second < 110; ++second) {
        std::fill(input.begin(), input.end(), second < 70 ? .2f : .4f);
        mic_recording_render_begin(kRate);
        if (second == 70) hypnopitch_mic_pattern_boundary(0, 0, 1);
        mic_recording_audio_callback(input.data(), output.data(), kRate);
        mic_recording_render_end();
        assert(state.capture_phase.load() == 2);
        assert(spool.flush(song_file) && reference_spool.flush(reference_file));
    }
    mic_recording_stop(); render_callback();
    assert(state.capture_phase.load() == 3 && timeline.count == 2);
    for (uint32_t i = 0; i < 2; ++i) {
        section_index.store(i);
        MicAudioScratchScope scratch(path); assert(load_recording_section());
        FILE* file = fopen(published_path, "rb"); assert(file);
        uint32_t bytes; fseeko(file, 40, SEEK_SET); assert(fread(&bytes, 4, 1, file) == 1);
        assert(bytes == (i ? 40u : 70u) * kRate * 2);
        int16_t value; assert(fread(&value, 2, 1, file) == 1);
        assert(value == 0);
        fseeko(file, 44 + kRate / 100 * 2, SEEK_SET);
        assert(fread(&value, 2, 1, file) == 1);
        assert(std::abs(value - (int)lrintf((i ? .4f : .2f) * 32767)) <= 1);
        fclose(file); unlink(published_path);
    }
    close_song_file(); test_playback.song_mode = 0;
    puts("110-second Song / separate 70- and 40-second section WAVs passed");
}

static void overdub_publication_waits_for_wrap_and_can_cancel() {
    for (bool cancel : {false, true}) {
        reset(); release_load.store(true); overdub.enabled = true;
        test_playback.is_playing = 1;
        auto thread = start_worker();
        wait_for([] { return state.capture_phase.load() == 6; });
        assert(hypnopitch_mic_overwrite_column() == -1);
        assert(mic_recording_suppress_cell(0, 0, 0) == 0);
        assert(mic_recording_set_loop_mode(1) != 0);
        render_callback(); assert(state.capture_phase.load() == 6 && publications == 0);
        if (cancel) mic_recording_cancel();
        mic_recording_render_begin(480);
        hypnopitch_mic_loop_boundary(0);
        mic_recording_render_end();
        if (cancel) wait_for([] { return state.capture_phase.load() == 1; });
        else assert(state.capture_phase.load() == 7 && publications == 1);
        stop_worker(thread);
        if (cancel) assert(publications == 0);
    }
    overdub.enabled = false;
    puts("Overdub stays audible; prepared publication waits for wrap; cancellation leaves the old column intact");
}

static void overdub_keeps_singing_before_two_silent_loops() {
    reset(); test_playback.bpm = 120; test_playback.is_playing = 1;
    test_playback.song_mode = 0; test_playback.current_section = 0; test_playback.current_step = 0;
    state.capture_phase.store(1); state.model_choice.store(kRawModel);
    assert(mic_recording_set_loop_mode(1) == 0); rendered.store(kRate);
    const char* destination = "/tmp/mic-overdub-silent-laps-test.wav";
    assert(mic_recording_start_loop(destination) == 0);
    std::vector<float> input(kRate), reference(kRate * 2);
    for (int second = 0; second < 6; ++second) {
        std::fill(input.begin(), input.end(), second < 2 ? .2f : 0.f);
        mic_recording_render_begin(kRate);
        mic_recording_audio_callback(input.data(), reference.data(), kRate);
        mic_recording_render_end();
        assert(spool.flush(song_file) && reference_spool.flush(reference_file));
    }
    mic_recording_stop(); render_callback();
    assert(state.capture_phase.load() == 3);
    { MicAudioScratchScope scratch(destination); assert(load_recording_section()); }
    FILE* file = fopen(destination, "rb"); assert(file);
    uint32_t bytes; fseeko(file, 40, SEEK_SET); assert(fread(&bytes, 4, 1, file) == 1);
    assert(bytes == 2 * kRate * 4); // One stereo loop, not six seconds of audio.
    int16_t sample; fseeko(file, 44 + kRate / 2 * 4, SEEK_SET);
    assert(fread(&sample, 2, 1, file) == 1);
    assert(std::abs(sample - (int)lrintf(.2f * 32767)) <= 1);
    fclose(file); unlink(destination); close_song_file();
    puts("Overdub regression: first voiced pass survives two silent loops in the saved WAV");
}

int main() {
    overdub_keeps_singing_before_two_silent_loops();
    overdub_publication_waits_for_wrap_and_can_cancel();
    long_song_sections_publish_separate_complete_wavs();
    long_loop_capture_uses_disk_and_keeps_latest_pass();
    cancel_loading(false, 0);
    cancel_loading(false, -1);
    cancel_loading(true, 0);
    cancel_loading(true, -1);
    publish_or_cancel_pending(false);
    publish_or_cancel_pending(true);
    cancellation_waits_for_render();
    shutdown_releases_input_before_waiting_for_worker();
    cancellation_after_failed_preparation_is_already_off();
    route_fault_does_not_publish_or_break_cancellation();
    old_ready_prefix_cannot_acknowledge_new_cancellation();
    capture_uses_both_output_channels();
    loop_destination_is_resolved_when_playback_starts();
    puts("Android mic: cancellation drains old work, normal publication succeeds, both playback channels reach the capture reference");
}
