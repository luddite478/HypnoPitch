#include "../native/sample_bank.h"
#include "../native/table.h"
#include "../native/miniaudio/miniaudio.h"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <filesystem>

static Cell cells[4][2];
static int undo_records = 0, decoder_releases = 0;
extern "C" {
int sunvox_wrapper_lock_state() { return 0; }
void sunvox_wrapper_unlock_state(int) {}
int sunvox_wrapper_try_lock_state() { return 0; }
int sunvox_wrapper_is_initialized() { return 0; }
uint32_t sunvox_wrapper_get_generation() { return 1; }
int sunvox_wrapper_load_sample(int, const char*) { return 0; }
int sunvox_wrapper_load_unused_sample(int, const char*) { return 0; }
int sunvox_wrapper_sample_is_idle(int) { return 1; }
void sunvox_wrapper_remap_sample_resources(const int*) {}
void sunvox_wrapper_unload_sample(int) {}
void sunvox_preview_stop_slot(int) {}
void sunvox_wrapper_retire_unused_sample(int) {}
void sunvox_wrapper_sync_cell(int, int) {}
int table_get_max_steps() { return 4; }
int table_get_max_cols() { return 2; }
Cell* table_get_cell(int row, int col) { return &cells[row][col]; }
void UndoRedoManager_record() { ++undo_records; }
ma_result ma_decoder_init_file(const char*, const ma_decoder_config*, ma_decoder* decoder) {
    memset(decoder, 0, sizeof(*decoder)); decoder->outputSampleRate = 48000;
    return MA_SUCCESS;
}
ma_result ma_decoder_uninit(ma_decoder*) { ++decoder_releases; return MA_SUCCESS; }
ma_result ma_decoder_get_length_in_pcm_frames(ma_decoder*, ma_uint64* frames) {
    *frames = 96000; return MA_SUCCESS;
}
}

int main() {
    for (auto& row : cells) for (auto& cell : row) cell.sample_slot = -1;
    const auto directory = std::filesystem::path("/tmp/hypnopitch-slot-reclaim-test/Microphone");
    std::filesystem::create_directories(directory);
    const auto path = directory / "Mic_keep.wav";
    FILE* file = fopen(path.c_str(), "wb"); assert(file);
    fputs("retained library audio fixture", file); fclose(file);
    auto* bank = const_cast<SampleBankState*>(sample_bank_get_state_ptr());
    auto prepare = [&](int slot, const char* name) {
        sample_bank_set_apply_mode(1);
        assert(sample_bank_load(slot, name) == 0);
        sample_bank_set_apply_mode(0);
    };
    prepare(0, path.c_str());
    auto* decoder = sample_bank_get_decoder(0);
    decoder->outputSampleRate = 48000;
    assert(sample_bank_get_duration_seconds(0) == 2);
    bank->samples[0].offset_frames = 24000;
    assert(sample_bank_get_duration_seconds(0) == 1.5);
    bank->samples[0].offset_frames = 0;
    assert(sample_bank_get_duration_seconds(-1) == 0);
    cells[3][1].sample_slot = 0; // protect a reference outside the visible row
    assert(sample_bank_release_unused_mic(0) == -1);
    assert(bank->samples[0].loaded && decoder_releases == 0);
    cells[3][1].sample_slot = -1;
    assert(sample_bank_release_unused_mic(0) == 0);
    assert(!bank->samples[0].loaded && decoder_releases == 0);
    assert(std::filesystem::exists(path));
    file = fopen(path.c_str(), "rb"); assert(file);
    char bytes[64]{}; fread(bytes, 1, sizeof(bytes), file); fclose(file);
    assert(strcmp(bytes, "retained library audio fixture") == 0);
    assert(undo_records == 0); // cache cleanup must not consume an edit step
    const auto private_path = directory.parent_path() / "Mic_private.wav";
    file = fopen(private_path.c_str(), "wb"); assert(file); fputs("project audio", file); fclose(file);
    prepare(4, private_path.c_str());
    assert(sample_bank_release_unused_mic(4) == -1); // ordinary local files are protected
    snprintf(bank->samples[4].sample_id, SAMPLE_MAX_ID, "project_mic_Mic_keep.wav");
    assert(sample_bank_release_unused_mic(4) == 0);
    assert(std::filesystem::exists(private_path));
    prepare(1, path.c_str()); bank->samples[1].is_processing = 1;
    assert(sample_bank_release_unused_mic(1) == -1);
    prepare(2, "/tmp/ordinary-sample.wav");
    assert(sample_bank_release_unused_mic(2) == -1);
    prepare(3, "/tmp/hypnopitch-slot-reclaim-test/Microphone/Mic_missing.wav");
    assert(sample_bank_release_unused_mic(3) == -1);
    prepare(MAX_SAMPLE_SLOTS - 1, path.c_str());
    assert(sample_bank_release_unused_mic(MAX_SAMPLE_SLOTS - 1) == -1);
    sample_bank_cleanup();
    assert(decoder_releases > 0 && undo_records == 0);
    std::filesystem::remove(private_path);
    std::filesystem::remove(path);
    std::filesystem::remove(directory);
    std::filesystem::remove(directory.parent_path());
    puts("Mic slot cache: unused entries reclaimed; referenced/processing/preview samples and library audio protected");
}
