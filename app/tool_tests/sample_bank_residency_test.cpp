// Exercise production bank loading/restoration with counted external audio I/O.
// No file or sampler load may occur when undo reactivates matching resident audio.
#include "../native/sample_bank.h"
#include "../native/sunvox_wrapper.h"
#include "../native/table.h"
#include "../native/playback.h"
#include "../native/miniaudio/miniaudio.h"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <memory>

static Cell cells[2][2]{};
static int decoder_loads = 0, decoder_releases = 0, sampler_loads = 0;
static int undo_records = 0;
static uint32_t engine_generation = 7;
static bool engine_active = true;
static char recorded_id[SAMPLE_MAX_ID]{};

extern "C" {
int sunvox_wrapper_lock_state() { return 0; }
void sunvox_wrapper_unlock_state(int) {}
int sunvox_wrapper_try_lock_state() { return 0; }
int sunvox_wrapper_is_initialized() { return engine_active; }
uint32_t sunvox_wrapper_get_generation() { return engine_generation; }
int sunvox_wrapper_load_sample(int, const char*) { ++sampler_loads; return 0; }
int sunvox_wrapper_load_unused_sample(int, const char*) { ++sampler_loads; return 0; }
int sunvox_wrapper_sample_is_idle(int) { return 1; }
void sunvox_wrapper_remap_sample_resources(const int*) {}
void sunvox_wrapper_unload_sample(int) {}
void sunvox_preview_stop_slot(int) {}
void sunvox_wrapper_retire_unused_sample(int) {}
int sunvox_wrapper_configure_mic_sample_loop(int, int, int) { return 0; }
MicPlaybackState playback_get_mic_state() { return {120, 0, 0, 0, 1}; }
void sunvox_wrapper_sync_cell(int, int) {}
int table_get_max_steps() { return 2; }
int table_get_max_cols() { return 2; }
Cell* table_get_cell(int row, int col) { return &cells[row][col]; }
void UndoRedoManager_record() {
    ++undo_records;
    snprintf(recorded_id, sizeof(recorded_id), "%s", sample_bank_get_sample(0)->sample_id);
}
ma_result ma_decoder_init_file(const char*, const ma_decoder_config*, ma_decoder* decoder) {
    ++decoder_loads;
    memset(decoder, 0, sizeof(*decoder));
    decoder->outputSampleRate = 48000;
    return MA_SUCCESS;
}
ma_result ma_decoder_uninit(ma_decoder*) { ++decoder_releases; return MA_SUCCESS; }
ma_result ma_decoder_get_length_in_pcm_frames(ma_decoder*, ma_uint64* frames) {
    *frames = 96000; return MA_SUCCESS;
}
}

int main() {
    for (auto& row : cells) for (auto& cell : row) cell.sample_slot = -1;
    sample_bank_init();
    assert(sample_bank_load_with_id(0, "/project/A.wav", "take-A") == 0);
    assert(undo_records == 1 && strcmp(recorded_id, "take-A") == 0);
    auto original = std::make_unique<SampleBankState>(*sample_bank_get_state_ptr());
    original->samples[0].settings = {.6f, .75f};
    original->samples[0].offset_frames = 24000;
    snprintf(original->samples[0].display_name, SAMPLE_MAX_NAME, "Original voice");

    const int decoder_count = decoder_loads, sampler_count = sampler_loads;
    sample_bank_unload(0);
    assert(!sample_bank_is_loaded(0) && sample_bank_get_decoder(0) == nullptr);
    assert(decoder_releases == 0); // Logical removal preserves bounded residency.
    assert(sample_bank_state_is_resident(original.get()));
    sample_bank_apply_resident_state(original.get());
    const Sample* restored = sample_bank_get_sample(0);
    assert(decoder_loads == decoder_count && sampler_loads == sampler_count);
    assert(memcmp(restored, &original->samples[0], sizeof(Sample)) == 0);
    assert(sample_bank_get_duration_seconds(0) == 1.5);

    // Undo must not mistake a reused, occupied slot for the old sample.
    assert(sample_bank_load_with_id(0, "/project/B.wav", "take-B") == 0);
    assert(!sample_bank_state_is_resident(original.get()));
    sample_bank_apply_state(original.get());
    assert(strcmp(sample_bank_get_sample(0)->sample_id, "take-A") == 0);
    assert(strcmp(sample_bank_get_sample(0)->file_path, "/project/A.wav") == 0);
    assert(sampler_loads == sampler_count + 2 && decoder_loads == decoder_count + 2);
    const int restored_loads = sampler_loads;
    sample_bank_apply_state(original.get());
    assert(sampler_loads == restored_loads); // Repeating a restore is cache-only.

    // Engine reset invalidates physical residency even if the logical slot matches.
    ++engine_generation;
    assert(!sample_bank_state_is_resident(original.get()));
    sample_bank_apply_state(original.get());
    assert(sampler_loads == restored_loads + 1);
    assert(decoder_loads == decoder_count + 2); // The decoder is still reusable.

    // A failed/cancelled microphone replacement cannot resurrect old PCM identity.
    sample_bank_unload(0);
    sample_bank_invalidate_resident_sampler(0);
    const int before_reload = sampler_loads;
    sample_bank_apply_state(original.get());
    assert(sampler_loads == before_reload + 1);

    // An ordinary file reload of the same identity must not downgrade a mic
    // take into an ordinary sample or lose its source/edit-map metadata.
    for (int mode : {0, 1, 2}) {
        assert(sample_bank_set_mic_metadata(0, mode, 3, 32000, 96000,
            "/project/original-source.wav") == 0);
        const Sample before = *sample_bank_get_sample(0);
        assert(sample_bank_load_with_id(0, "/project/A.wav", "take-A") == 0);
        const Sample* after = sample_bank_get_sample(0);
        assert(after->mic_mode == mode && after->mic_pass_count == 3);
        assert(after->mic_period_frames == 32000 && after->mic_total_frames == 96000);
        assert(strcmp(after->mic_source_path, before.mic_source_path) == 0);
    }
    assert(sample_bank_load_with_id(0, "/project/B.wav", "take-B") == 0);
    assert(sample_bank_get_sample(0)->mic_mode == -1);
    assert(sample_bank_get_sample(0)->mic_source_path[0] == '\0');

    // Teardown releases logical and cached decoders once; it does not add undo.
    sample_bank_unload(0);
    const int records = undo_records;
    const int releases = decoder_releases;
    sample_bank_cleanup();
    assert(decoder_releases == releases + 1 && undo_records == records);
    sample_bank_cleanup();
    assert(decoder_releases == releases + 1);
    puts("Sample residency: redo reuses audio, slot/engine replacement invalidates it, metadata and cleanup remain correct");
}
