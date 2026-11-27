// Production history ownership, with controlled module state and allocations.
#include "../native/undo_redo.h"
#include "../native/sunvox_wrapper.h"
#include "../native/native_state_guard.h"
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <cstring>

static int allocations = 0;
static int allocation_budget = -1;
static void* history_malloc(size_t size) {
    if (allocation_budget == 0) return nullptr;
    if (allocation_budget > 0) --allocation_budget;
    void* result = std::malloc(size);
    if (result) ++allocations;
    return result;
}
static void history_free(void* pointer) {
    if (pointer) --allocations;
    std::free(pointer);
}
#define malloc history_malloc
#define free history_free
#include "../native/undo_redo.mm"
#undef malloc
#undef free

static TableState table{};
static PlaybackState playback{};
static SampleBankState bank{};
static bool resident = true, fail_preparation = false, cancel_preparation = false;
static int mic_phase = 1;
static int render_depth = 0, resident_restores = 0, pattern_commits = 0;
extern "C" {
int mic_recording_state() { return mic_phase; }
const TableState* table_state_get_ptr() { return &table; }
const PlaybackState* playback_state_get_ptr() { return &playback; }
const SampleBankState* sample_bank_state_get_ptr() { return &bank; }
void table_apply_state(const TableState* value) { table = *value; }
void playback_apply_state(const PlaybackState* value) { playback = *value; }
void playback_apply_prepared_state(const PlaybackState* value, int, int, int) { playback = *value; }
void sample_bank_apply_state(const SampleBankState* value) { bank = *value; }
void sample_bank_set_apply_mode(int) {}
int sample_bank_state_is_resident(const SampleBankState*) { return resident; }
void sample_bank_apply_resident_state(const SampleBankState* value) {
    assert(render_depth > 0);
    ++resident_restores;
    bank = *value;
}
} // extern "C"
bool sample_bank_prepare_restore(const SampleBankState&, PreparedSampleRestore&) {
    if (cancel_preparation) UndoRedoManager_cancel_pending();
    return !fail_preparation;
}
void sample_bank_commit_restore(const SampleBankState& value, const PreparedSampleRestore&) {
    sample_bank_apply_resident_state(&value);
}
extern "C" {
int sunvox_wrapper_lock_state() { return ++render_depth; }
void sunvox_wrapper_unlock_state(int) { --render_depth; }
int sunvox_wrapper_is_initialized() { return 0; }
int table_get_sections_count() { return table.sections_count; }
void sunvox_wrapper_sync_section(int) {}
}
bool sunvox_wrapper_prepare_project_patterns(const TableState&, const SampleBankState&, PreparedProjectPatterns&) {
    assert(render_depth == 0); return resident;
}
bool sunvox_wrapper_validate_project_patterns(const PreparedProjectPatterns&) {
    assert(render_depth > 0); return resident;
}
PreparedProjectPatterns::~PreparedProjectPatterns() {}
void PreparedProjectPatterns::release_resources() {}
void sunvox_wrapper_commit_project_patterns(PreparedProjectPatterns&) {
    assert(render_depth > 0); ++pattern_commits;
}

int main() {
    UndoRedoManager_init();
    table.sections_count = 1;
    UndoRedoManager_record();
    table.sections_count = 2;
    UndoRedoManager_record();
    assert(allocations == 6);
    assert(UndoRedoManager_undo() == 1 && table.sections_count == 1);
    assert(UndoRedoManager_canRedo());
    for (int budget = 0; budget < 3; ++budget) {
        allocation_budget = budget;
        table.sections_count = 3;
        UndoRedoManager_record();
        assert(allocations == 6);
        assert(UndoRedoManager_get_state_ptr()->count == 2);
        assert(UndoRedoManager_canRedo());
    }
    allocation_budget = -1;
    assert(UndoRedoManager_redo() == 1 && table.sections_count == 2);
    const auto version = UndoRedoManager_get_state_ptr()->version;
    UndoRedoManager_init();
    assert(allocations == 0);
    assert(UndoRedoManager_get_state_ptr()->version > version);
    assert(!UndoRedoManager_canUndo() && !UndoRedoManager_canRedo());
    UndoRedoManager_record();
    assert(allocations == 3);
    UndoRedoManager_clear();
    assert(allocations == 0);
    resident = true;
    resident_restores = pattern_commits = 0;
    table.sections_count = 1;
    UndoRedoManager_record();
    table.sections_count = 2;
    UndoRedoManager_record();
    assert(UndoRedoManager_undo() && table.sections_count == 1);
    assert(UndoRedoManager_redo() && table.sections_count == 2);
    assert(resident_restores == 2 && pattern_commits == 2 && render_depth == 0);
    const int cursor = UndoRedoManager_get_state_ptr()->cursor;
    fail_preparation = true;
    assert(!UndoRedoManager_undo() && table.sections_count == 2);
    assert(UndoRedoManager_get_state_ptr()->cursor == cursor);
    fail_preparation = false;
    cancel_preparation = true;
    assert(!UndoRedoManager_undo() && table.sections_count == 2);
    assert(UndoRedoManager_get_state_ptr()->cursor == cursor);
    cancel_preparation = false;
    mic_phase = 3;
    assert(!UndoRedoManager_undo() && table.sections_count == 2);
    mic_phase = 1;
    assert(UndoRedoManager_get_flags() == 1);
    mic_phase = 8; // An idle failed mic must not lock SAMPLE-mode history.
    assert(UndoRedoManager_undo() && table.sections_count == 1);
    UndoRedoManager_clear();
    assert(allocations == 0);
    puts("Undo history: reinitialization and failed allocations preserve ownership/history");
}
