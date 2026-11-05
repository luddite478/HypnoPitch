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
extern "C" {
int sunvox_wrapper_is_initialized() { return 0; }
int sunvox_wrapper_create_section_pattern(int, int) { return 0; }
void sunvox_wrapper_remove_section_pattern(int) {}
void sunvox_wrapper_reorder_section(int, int) {}
const PlaybackState* playback_get_state_ptr() { return &playback; }
void playback_stop() {}
int playback_start(int, int) { return 0; }
void switch_to_section(int section) { playback.current_section = section; }
void UndoRedoManager_record() { undo_records++; }
}

int main() {
    static_assert(sizeof(BusDriveSettings) == 8, "FFI drive stride");
    static_assert(offsetof(TableState, layer_drive_ptr) == 40, "FFI table prefix");
    static_assert(offsetof(PlaybackState, master_gain_db) == 48, "FFI playback prefix");
    table_init();
    assert(table_get_state_ptr()->layer_drive_ptr == &table_get_state_ptr()->section_layer_drive[0][0]);
    table_set_section_layer_drive(0, 0, 6, .5, 1);
    assert(undo_records == 1);
    table_append_section(8, -1, 0);
    table_set_section_layer_drive(1, 4, -3, .25, 0);
    table_append_section(4, 0, 0);
    assert(table_get_state_ptr()->section_layer_drive[2][0].gain_db == 6);
    table_reorder_section(2, 0, 0);
    assert(table_get_state_ptr()->section_layer_drive[0][0].distortion == .5);
    assert(table_get_state_ptr()->section_layer_drive[2][4].gain_db == -3);
    table_delete_section(1, 0);
    assert(table_get_state_ptr()->section_layer_drive[1][4].distortion == .25);
    auto snapshot = std::unique_ptr<TableState>(new TableState(*table_get_state_ptr()));
    table_set_section_layer_drive(0, 0, 99, -99, 0);
    assert(table_get_state_ptr()->section_layer_drive[0][0].gain_db == 12);
    assert(table_get_state_ptr()->section_layer_drive[0][0].distortion == 0);
    table_apply_state(snapshot.get());
    assert(table_get_state_ptr()->section_layer_drive[0][0].gain_db == 6);
    assert(table_get_state_ptr()->section_layer_drive[0][0].distortion == .5);
    assert(undo_records == 1);
    puts("Bus state: section copy/reorder/delete, snapshot restore and FFI layout passed");
}
