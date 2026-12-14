#ifndef TABLE_H
#define TABLE_H

#include <stdint.h>
#include <stddef.h>
#include "bus_drive.h"

#ifdef __cplusplus
extern "C" {
#endif

// Constants
#define MAX_SEQUENCER_STEPS 2048
#define MAX_SEQUENCER_COLS 20  // 5 layers × 4 cols/layer
#define MAX_SAMPLE_SLOTS 101
#define MAX_SECTIONS 64
#define DEFAULT_SECTION_STEPS 16
// Layers (per section)
#define MAX_LAYERS_PER_SECTION 5
#define MAX_COLS_PER_LAYER 4

// Pitch configuration
// Special default values indicating "inherit from sample bank"
#define DEFAULT_CELL_PITCH  -1.0f
#define DEFAULT_CELL_VOLUME -1.0f
#define DEFAULT_CELL_PAN    -1.0f
// Supported pitch ratio range (C0..C10)
#define PITCH_MIN_RATIO 0.03125f
#define PITCH_MAX_RATIO 32.0f
#define PAN_MIN_VALUE   0.0f
#define PAN_MAX_VALUE   1.0f

// Cell audio settings
typedef struct {
    float volume;               // 0.0 to 1.0
    float pitch;                // PITCH_MIN_RATIO..PITCH_MAX_RATIO, or DEFAULT_CELL_PITCH to inherit sample bank
    float pan;                  // PAN_MIN_VALUE..PAN_MAX_VALUE, or DEFAULT_CELL_PAN for centered/default playback
} CellSettings;

// Cell payload tags share the sample-slot field to preserve the table/FFI layout.
enum { CELL_EMPTY = -1, CELL_NOTE_OFF = -2, CELL_FADE = -3 };

// Core cell data structure
typedef struct {
    int sample_slot;            // CELL_* tag or 0..MAX_SAMPLE_SLOTS-1 (sample index)
    CellSettings settings;      // audio settings
    int is_processing;          // 1 while preprocessing is queued for resolved pitch for this cell
    int play_once;              // Song section recording: sustain through repeats without retriggering
    int mic_start_frame;        // Offset in one continuous Song Sub-tracks playback WAV
    int mic_pass_count;         // Visible parts for this section (0 for ordinary cells)
    int mic_section_frames;     // Recorded section duration within that WAV
} Cell;

// Section structure - each section can have different number of steps
typedef struct {
    int start_step;             // Starting step in the table
    int num_steps;              // Number of steps in this section
    int fade_in_ms;
    int fade_out_ms;
    int volume_percent;         // Whole-section gain, 0..100
} Section;

// Layer structure - per-section fixed number of layers with length (columns count)
typedef struct {
    int len;                    // Number of columns in this layer (default MAX_COLS_PER_LAYER)
} Layer;

// Per-section, per-layer reverb parameters (0..255 normalized controls)
typedef struct {
    uint8_t send;
    uint8_t room;
    uint8_t damp;
} SectionLayerReverb;

// Per-section, per-layer 3-band EQ in dB (same range as master EQ in UI: -12..+6).
typedef struct {
    int8_t low_db;
    int8_t mid_db;
    int8_t high_db;
} SectionLayerEq;

// Tempo-synced delay: division 0=1/16, 1=1/8, 2=dotted 1/8, 3=1/4, 4=1/2.
// Feedback is percent 0..75; amount is input-send percent 0..100.
typedef struct {
    uint8_t division;
    uint8_t feedback;
    uint8_t amount;
} DelaySettings;

#define SECTION_LAYER_EQ_MIN_DB (-12)
#define SECTION_LAYER_EQ_MAX_DB   6

// Single live table state (authoritative). The first fields are read by Flutter via FFI.
// Keep these header fields at the top to allow Dart to map them as a prefix view.
typedef struct {
    // Seqlock version (even=stable, odd=writer in progress)
    uint32_t version;
    // Lightweight dirty marker for Flutter.
    // Unlike `version`, this does NOT guard read consistency; it only indicates
    // "some table content changed since last observed epoch".
    // Flutter uses it to skip expensive visible-cell scans when unchanged.
    uint32_t content_epoch;

    // Scalars visible to Flutter
    int sections_count;             // number of sections

    // Pointer views to internal arrays (assigned in table_init)
    Cell* table_ptr;                // &table[0][0]
    Section* sections_ptr;          // &sections[0]
    Layer* layers_ptr;              // &layers[0][0]
    BusDriveSettings* layer_drive_ptr; // &section_layer_drive[0][0]

    // Canonical storage (arrays are static, pointers above reference these)
    Cell table[MAX_SEQUENCER_STEPS][MAX_SEQUENCER_COLS];
    Section sections[MAX_SECTIONS];
    Layer layers[MAX_SECTIONS][MAX_LAYERS_PER_SECTION];
    SectionLayerReverb section_layer_reverb[MAX_SECTIONS][MAX_LAYERS_PER_SECTION];
    SectionLayerEq section_layer_eq[MAX_SECTIONS][MAX_LAYERS_PER_SECTION];
    DelaySettings section_layer_delay[MAX_SECTIONS][MAX_LAYERS_PER_SECTION];
    // Per-section, per-layer output level after distortion (0..255; 128 = unity, 255 = 200%).
    uint8_t section_layer_volume[MAX_SECTIONS][MAX_LAYERS_PER_SECTION];
    BusDriveSettings section_layer_drive[MAX_SECTIONS][MAX_LAYERS_PER_SECTION];
    // Session-only section identity for undo transport mapping. Kept outside the
    // FFI prefix and project format; equal/empty sections must remain distinct.
    uint64_t section_ids[MAX_SECTIONS];
} TableState;

// Table management functions
__attribute__((visibility("default"))) __attribute__((used))
void table_init(void);

__attribute__((visibility("default"))) __attribute__((used))
Cell* table_get_cell(int step, int col);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_cell(int step, int col, int sample_slot, float volume, float pitch, float pan, int undo_record);
__attribute__((visibility("default"))) __attribute__((used))
void table_set_cell_ex(int step, int col, int sample_slot, float volume, float pitch, float pan, int undo_record, int play_once);
__attribute__((visibility("default"))) __attribute__((used))
int table_set_mic_cell_metadata(int step, int col, int start_frame, int pass_count, int section_frames);

// New: set only cell settings (volume/pitch/pan)
__attribute__((visibility("default"))) __attribute__((used))
void table_set_cell_settings(int step, int col, float volume, float pitch, float pan, int undo_record);

// New: set only cell sample slot
__attribute__((visibility("default"))) __attribute__((used))
void table_set_cell_sample_slot(int step, int col, int sample_slot, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
void table_clear_cell(int step, int col, int undo_record);

// Bulk clear all cells at once (efficient for import/reset operations)
__attribute__((visibility("default"))) __attribute__((used))
void table_clear_all_cells(void);

__attribute__((visibility("default"))) __attribute__((used))
void table_insert_step(int section_index, int at_step, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
void table_delete_step(int section_index, int at_step, int undo_record);

// Single setters to be used for batch updates from Flutter side
__attribute__((visibility("default"))) __attribute__((used))
void table_set_section(int index, int start_step, int num_steps, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_layer_len(int section_index, int layer_index, int len, int undo_record);

// Layer mute/solo (per-layer, applies to all sections)
__attribute__((visibility("default"))) __attribute__((used))
void table_set_layer_mute(int layer, int mute);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_layer_solo(int layer, int solo);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_layer_mute(int layer);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_layer_solo(int layer);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_layer_for_col(int section, int col);

// Per-column mute/solo:
// - mute is per (layer, col_in_layer)
// - solo is per (layer, col_in_layer)
__attribute__((visibility("default"))) __attribute__((used))
void table_set_layer_col_mute(int layer, int col_in_layer, int mute);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_layer_col_mute(int layer, int col_in_layer);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_layer_col_solo(int layer, int col_in_layer, int solo);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_layer_col_solo(int layer, int col_in_layer);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_col_in_layer(int section, int col);

// Section-layer reverb controls (0..255 values).
__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_layer_reverb(int section, int layer, int send, int room, int damp, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_layer_reverb_send(int section, int layer);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_layer_reverb_room(int section, int layer);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_layer_reverb_damp(int section, int layer);

// Section-layer EQ (dB per band; band 0=Low, 1=Mid, 2=High).
__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_layer_eq(int section, int layer, int low_db, int mid_db, int high_db, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_layer_eq_band(int section, int layer, int band, int db, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_layer_eq_band_db(int section, int layer, int band);

void table_set_section_layer_delay(int section, int layer, int division, int feedback, int amount, int undo_record);
DelaySettings table_get_section_layer_delay(int section, int layer);

// Section-layer output volume (0..255; 255 = unity).
__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_layer_volume(int section, int layer, int level, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_layer_volume(int section, int layer);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_layer_drive(int section, int layer, float gain_db, float distortion, int undo_record);

typedef enum {
    TABLE_RESIZE_ADD_ROW = 0, TABLE_RESIZE_REMOVE_ROW = 1,
    TABLE_RESIZE_DOUBLE = 2, TABLE_RESIZE_HALVE = 3
} TableResizeAction;
typedef enum {
    TABLE_RESIZE_OK = 0, TABLE_RESIZE_INVALID = 1, TABLE_RESIZE_CAPACITY = 2,
    TABLE_RESIZE_CONFLICT = 3, TABLE_RESIZE_PREPARATION_FAILED = 4,
    TABLE_RESIZE_CANCELLED = 5, TABLE_RESIZE_BUSY = 6
} TableResizeResult;

// Atomic section footer edit. Action: add/remove/double/halve. The policy
// parameter is reserved (0); legacy 1 is accepted as automatic for ABI compatibility.
// Only Sub-tracks audio is repartitioned. Result: 0 success, 1 invalid, 2 capacity,
// 3 occupied destination, 4 preparation failure, 5 cancelled, 6 busy.
__attribute__((visibility("default"))) __attribute__((used))
int table_resize_section(int section, int action, int policy, uint32_t generation);
__attribute__((visibility("default"))) __attribute__((used))
uint32_t table_resize_generation(void);
__attribute__((visibility("default"))) __attribute__((used))
void table_cancel_resize(void);

// Getters for table dimensions
__attribute__((visibility("default"))) __attribute__((used))
int table_get_max_steps(void);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_max_cols(void);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_sections_count(void);

// Section management
__attribute__((visibility("default"))) __attribute__((used))
uint64_t table_get_section_id(int section_index);

__attribute__((visibility("default"))) __attribute__((used))
int table_find_section_by_id(uint64_t id);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_start_step(int section_index);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_step_count(int section_index);

__attribute__((visibility("default"))) __attribute__((used))
int table_get_section_at_step(int step);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_step_count(int section_index, int steps, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_fades(int section, int fade_in_ms, int fade_out_ms, int undo_record);
__attribute__((visibility("default"))) __attribute__((used))
void table_set_section_volume(int section, int percent, int undo_record);
__attribute__((visibility("default"))) __attribute__((used))
int table_insert_section_copy(int source_index, int target_index, int undo_record);


// Section append/delete
__attribute__((visibility("default"))) __attribute__((used))
void table_append_section(int steps, int copy_from_section, int undo_record);

__attribute__((visibility("default"))) __attribute__((used))
void table_delete_section(int section_index, int undo_record);

// Section reordering (move section from one position to another)
__attribute__((visibility("default"))) __attribute__((used))
void table_reorder_section(int from_index, int to_index, int undo_record);
// Replace one section's cells/length with a copy of another section.
// Returns 0 on preparation failure without changing the project.
__attribute__((visibility("default"))) __attribute__((used))
int table_paste_section(int source_index, int target_index, int undo_record);

// Return a stable pointer to the native TableState (prefix-mapped by Dart)
__attribute__((visibility("default"))) __attribute__((used))
const TableState* table_get_state_ptr(void);
// Caller-owned read buffer, with pointer views rebased into that buffer.
// 0 = busy/invalid, 1 = unchanged, 2 = copied. wait=0 never waits;
// wait=1 is for initial setup, never an audio callback.
__attribute__((visibility("default"))) __attribute__((used))
size_t table_state_size(void);
__attribute__((visibility("default"))) __attribute__((used))
int table_read_state(TableState* destination, int wait);
__attribute__((visibility("default"))) __attribute__((used))
uint32_t table_get_version(void);

// Returns current content epoch (dirty marker).
// Intended for change detection, not seqlock-style consistency checks.
__attribute__((visibility("default"))) __attribute__((used))
uint32_t table_get_content_epoch(void);

// Accessor for full live state (read-only; do not mutate from Dart)
__attribute__((visibility("default"))) __attribute__((used))
const TableState* table_state_get_ptr(void);

// Apply a full table state (used by Undo/Redo and imports)
__attribute__((visibility("default"))) __attribute__((used))
void table_apply_state(const TableState* state);

// Disable/enable automatic SunVox sync (for bulk operations like import)
__attribute__((visibility("default"))) __attribute__((used))
void table_disable_sunvox_sync(void);

__attribute__((visibility("default"))) __attribute__((used))
void table_enable_sunvox_sync(void);

// Batched edit transaction:
// - suppress per-cell SunVox sync and per-cell undo records during a batch
// - accumulate touched sections
// - flush section sync and one undo record at end
__attribute__((visibility("default"))) __attribute__((used))
void table_begin_edit_transaction(void);

__attribute__((visibility("default"))) __attribute__((used))
void table_mark_step_touched(int step);

__attribute__((visibility("default"))) __attribute__((used))
void table_end_edit_transaction(int record_undo);


#ifdef __cplusplus
}
#endif

#endif // TABLE_H
