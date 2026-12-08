#include "../native/table.h"
#include "../native/playback.h"
#include "../native/sunvox_wrapper.h"
#include <cassert>
#include <cstddef>
#include <cstdio>
#include <memory>

// Exercise the real table mutation code; audio graph calls are inert here.
static PlaybackState playback{};
static int undo_records = 0;
static int preview_stop_step = -1, preview_stop_col = -1;
extern "C" {
int sunvox_wrapper_lock_state() { return 0; }
void sunvox_wrapper_unlock_state(int) {}
int sunvox_wrapper_try_lock_state() { return 0; }
int sunvox_wrapper_is_initialized() { return 0; }
int sunvox_wrapper_create_section_pattern(int, int) { return 0; }
void sunvox_wrapper_remove_section_pattern(int) {}
void sunvox_wrapper_reorder_section(int, int) {}
void sunvox_wrapper_sync_cell(int, int) {}
void sunvox_wrapper_sync_section(int) {}
const PlaybackState* playback_get_state_ptr() { return &playback; }
void playback_stop() {}
int playback_start(int, int) { return 0; }
void switch_to_section(int section) { playback.current_section = section; }
void UndoRedoManager_record() { undo_records++; }
void sunvox_preview_stop_cell(int step, int col) { preview_stop_step = step; preview_stop_col = col; }
}

int main() {
    static_assert(sizeof(BusDriveSettings) == 8, "FFI drive stride");
    static_assert(offsetof(TableState, layer_drive_ptr) == 40, "FFI table prefix");
    static_assert(offsetof(PlaybackState, master_gain_db) == 48, "FFI playback prefix");
    table_init();
    const uint64_t first_id = table_get_state_ptr()->section_ids[0];
    assert(first_id != 0);
    assert(table_get_state_ptr()->layer_drive_ptr == &table_get_state_ptr()->section_layer_drive[0][0]);
    table_set_section_layer_drive(0, 0, 6, .5, 1);
    assert(undo_records == 1);
    table_set_section_layer_delay(0, 0, 3, 50, 60, 0);
    table_append_section(8, -1, 0);
    const uint64_t second_id = table_get_state_ptr()->section_ids[1];
    assert(second_id != 0 && second_id != first_id);
    table_set_section_layer_drive(1, 4, -3, .25, 0);
    table_append_section(4, 0, 0);
    const uint64_t copy_id = table_get_state_ptr()->section_ids[2];
    assert(copy_id != first_id && copy_id != second_id && copy_id != 0);
    assert(table_get_state_ptr()->section_layer_drive[2][0].gain_db == 6);
    assert(table_get_section_layer_delay(2, 0).division == 3);
    table_reorder_section(2, 0, 0);
    assert(table_get_state_ptr()->section_ids[0] == copy_id);
    assert(table_get_state_ptr()->section_ids[1] == first_id);
    assert(table_get_state_ptr()->section_layer_drive[0][0].distortion == .5);
    assert(table_get_section_layer_delay(0, 0).feedback == 50);
    assert(table_get_state_ptr()->section_layer_drive[2][4].gain_db == -3);
    table_delete_section(1, 0);
    assert(table_get_state_ptr()->section_ids[1] == second_id);
    assert(table_get_state_ptr()->section_ids[2] == 0);
    assert(table_get_state_ptr()->section_layer_drive[1][4].distortion == .25);
    assert(table_get_section_layer_delay(1, 0).division == 1);
    auto snapshot = std::unique_ptr<TableState>(new TableState(*table_get_state_ptr()));
    table_set_section_layer_drive(0, 0, 99, -99, 0);
    table_set_section_layer_delay(0, 0, 9, 99, 200, 0);
    assert(table_get_section_layer_delay(0, 0).division == 4);
    assert(table_get_section_layer_delay(0, 0).feedback == 75);
    assert(table_get_section_layer_delay(0, 0).amount == 100);
    assert(table_get_state_ptr()->section_layer_drive[0][0].gain_db == 12);
    assert(table_get_state_ptr()->section_layer_drive[0][0].distortion == 0);
    table_apply_state(snapshot.get());
    assert(table_get_state_ptr()->section_layer_drive[0][0].gain_db == 6);
    assert(table_get_state_ptr()->section_layer_drive[0][0].distortion == .5);
    assert(table_get_section_layer_delay(0, 0).division == 3);
    assert(table_get_section_layer_delay(0, 0).amount == 60);
    assert(undo_records == 1);
    table_set_cell(0, 0, 7, -1, -1, -1, 0);
    table_set_cell(0, 1, 7, -1, -1, -1, 0);
    table_clear_cell(0, 0, 1);
    assert(table_get_cell(0, 0)->sample_slot == -1);
    assert(table_get_cell(0, 1)->sample_slot == 7);
    assert(preview_stop_step == 0 && preview_stop_col == 0);
    assert(undo_records == 2);
    puts("Bus state: section copy/reorder/delete, snapshot restore and FFI layout passed");
}
