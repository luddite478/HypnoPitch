#include "table.h"
#include "undo_redo.h"
#include "sunvox_wrapper.h"  // For SunVox pattern sync
#include "playback.h"         // For switch_to_section
#include "native_state_guard.h"
#include "mic_recording_publication.h"
#include "mic_subtracks.h"
#include "mic_section_resize.h"
#include "prepared_project_restore.h"
#include <memory>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <vector>
#include <functional>
#include <atomic>
#include <chrono>
#include <unistd.h>
#include <math.h>

// Platform-specific logging
#ifdef __APPLE__
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "TABLE"
#elif defined(__ANDROID__)
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "TABLE"
#else
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "TABLE"
#endif

// Global table state consolidated into a single struct
static TableState g_table_state; // zero-initialized

// Layer mute/solo state (per-layer index 0..MAX_LAYERS_PER_SECTION-1)
static uint8_t g_layer_mute[MAX_LAYERS_PER_SECTION] = {0};
static uint8_t g_layer_solo[MAX_LAYERS_PER_SECTION] = {0};
// Per-column mute/solo:
// - mute is per (layer, col_in_layer)
// - solo is per (layer, col_in_layer)
static uint8_t g_layer_col_mute[MAX_LAYERS_PER_SECTION][MAX_COLS_PER_LAYER] = {{0}};
static uint8_t g_layer_col_solo[MAX_LAYERS_PER_SECTION][MAX_COLS_PER_LAYER] = {{0}};

// Flag to disable automatic SunVox sync during bulk operations (import/undo/redo)
static int g_disable_sunvox_sync = 0;
// Transaction mode for batched UI edits.
// While active, we suppress per-cell SunVox sync and per-cell undo records.
static int g_edit_txn_depth = 0;
static thread_local bool g_mic_resize_raw = false;
static thread_local bool g_mic_section_raw = false;
static bool table_resize_mic_section(int section, int new_steps, int undo_record);
static bool table_resequence_mic_sections(const std::vector<int>& order,
    const std::function<void()>& apply, int undo_record);
static bool table_section_has_subtracks(int section) {
    if (section < 0 || section >= g_table_state.sections_count) return false;
    const int start = g_table_state.sections[section].start_step;
    const int end = start + g_table_state.sections[section].num_steps;
    for (int row = start; row < end; ++row)
        for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
            const Cell& cell = g_table_state.table[row][col];
            const Sample* sample = cell.sample_slot >= 0
                ? sample_bank_get_sample(cell.sample_slot) : nullptr;
            if (sample && sample->loaded && sample->mic_mode == 2 &&
                cell.mic_pass_count > 0) return true;
        }
    return false;
}
static uint8_t g_edit_txn_touched_sections[MAX_SECTIONS] = {0};

// Seqlock helper functions for unified state
// Accessed only while native_state_mutex() serializes writers.
static unsigned g_write_depth = 0;
static int g_render_write_lock = 0;
static inline void state_write_begin() {
    if (g_write_depth++ != 0) return;
    g_render_write_lock = sunvox_wrapper_lock_state();
    __atomic_add_fetch(&g_table_state.version, 1, __ATOMIC_ACQ_REL);
}

static inline void state_write_end() {
    if (--g_write_depth != 0) return;
    __atomic_add_fetch(&g_table_state.version, 1, __ATOMIC_RELEASE);
    sunvox_wrapper_unlock_state(g_render_write_lock);
}

// Dirty marker used by Flutter to avoid rescanning visible cells when table
// content has not changed. This is separate from seqlock `version`:
// - `version` protects snapshot consistency during concurrent writes.
// - `content_epoch` signals that content changed since last seen value.
static inline void table_mark_content_changed() {
    g_table_state.content_epoch++;
    if (g_table_state.content_epoch == 0) {
        g_table_state.content_epoch = 1;
    }
}

// Helper to set a cell to default values
static inline void table_set_cell_defaults(Cell* cell) {
    if (!cell) return;
    cell->sample_slot = -1;
    cell->settings.volume = DEFAULT_CELL_VOLUME;
    cell->settings.pitch = DEFAULT_CELL_PITCH;
    cell->settings.pan = DEFAULT_CELL_PAN;
    cell->is_processing = 0;
    cell->play_once = 0;
    cell->mic_start_frame = 0;
    cell->mic_pass_count = 0;
    cell->mic_section_frames = 0;
}

static inline uint8_t clamp_u8(int v) {
    if (v < 0) return 0;
    if (v > 255) return 255;
    return (uint8_t)v;
}

static inline int8_t clamp_eq_db(int v) {
    if (v < SECTION_LAYER_EQ_MIN_DB) return SECTION_LAYER_EQ_MIN_DB;
    if (v > SECTION_LAYER_EQ_MAX_DB) return SECTION_LAYER_EQ_MAX_DB;
    return (int8_t)v;
}

static inline void table_txn_reset_touched_sections() {
    memset(g_edit_txn_touched_sections, 0, sizeof(g_edit_txn_touched_sections));
}

static inline void table_txn_mark_section_touched(int section_index) {
    if (section_index < 0 || section_index >= MAX_SECTIONS) return;
    g_edit_txn_touched_sections[section_index] = 1;
}

static inline void table_txn_mark_step_touched_internal(int step) {
    if (step < 0 || step >= MAX_SEQUENCER_STEPS) return;
    const int section = table_get_section_at_step(step);
    table_txn_mark_section_touched(section);
}

// Helper to recompute all section start_step values to ensure they are contiguous
// This ensures there are no gaps or overlaps in the section ranges
// Call this after any operation that modifies section structure or step counts
static void table_recompute_section_starts(void) {
    int cursor = 0;
    for (int section = 0; section < g_table_state.sections_count; ++section) {
        g_table_state.sections[section].start_step = cursor;
        cursor += g_table_state.sections[section].num_steps;
    }
}

// Initialize table with default values
static uint64_t g_next_section_id = 0; // Native ownership; never reset by undo.

void table_init(void) {
    NativeStateLock state_lock(native_state_mutex());
    state_write_begin();
    prnt_debug("🎵 [TABLE] Initializing table: %d x %d", MAX_SEQUENCER_STEPS, MAX_SEQUENCER_COLS);
    // Reset mute/solo state so every table init starts from a neutral audible state.
    memset(g_layer_mute, 0, sizeof(g_layer_mute));
    memset(g_layer_solo, 0, sizeof(g_layer_solo));
    memset(g_layer_col_mute, 0, sizeof(g_layer_col_mute));
    memset(g_layer_col_solo, 0, sizeof(g_layer_col_solo));
    
    // Clear all cells
    for (int step = 0; step < MAX_SEQUENCER_STEPS; step++) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            table_set_cell_defaults(&g_table_state.table[step][col]);
        }
    }
    
    g_table_state.sections_count = 1;
    memset(g_table_state.section_ids, 0, sizeof(g_table_state.section_ids));
    g_table_state.section_ids[0] = ++g_next_section_id;
    memset(g_table_state.sections, 0, sizeof(g_table_state.sections));
    g_table_state.sections[0].start_step = 0;
    g_table_state.sections[0].num_steps = DEFAULT_SECTION_STEPS;  // Default section size
    for (auto& section : g_table_state.sections) section.volume_percent = 100;

    // Initialize layers metadata for all sections with default lengths
    for (int s = 0; s < MAX_SECTIONS; s++) {
        for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
            g_table_state.layers[s][l].len = MAX_COLS_PER_LAYER;
            g_table_state.section_layer_reverb[s][l].send = 0;
            g_table_state.section_layer_reverb[s][l].room = 128;
            g_table_state.section_layer_reverb[s][l].damp = 128;
            g_table_state.section_layer_eq[s][l].low_db = 0;
            g_table_state.section_layer_eq[s][l].mid_db = 0;
            g_table_state.section_layer_eq[s][l].high_db = 0;
            g_table_state.section_layer_delay[s][l] = {1, 25, 0};
            g_table_state.section_layer_volume[s][l] = 128; // 100% on the 0..200% scale
            g_table_state.section_layer_drive[s][l] = {0.f, 0.f};
        }
    }

    // Initialize FFI-visible fields for unified state
    g_table_state.content_epoch = 1;
    g_table_state.table_ptr = &g_table_state.table[0][0];
    g_table_state.sections_ptr = &g_table_state.sections[0];
    g_table_state.layers_ptr = &g_table_state.layers[0][0];
    g_table_state.layer_drive_ptr = &g_table_state.section_layer_drive[0][0];
    state_write_end();
    
    prnt("✅ [TABLE] Table initialized successfully");

    // Note: SunVox patterns will be created in playback_init() after SunVox is initialized
    // Do not seed undo/redo baseline here; a single baseline is recorded after all modules init
}

// Get pointer to cell (direct memory access for Flutter FFI)
Cell* table_get_cell(int step, int col) {
    if (step < 0 || step >= MAX_SEQUENCER_STEPS || col < 0 || col >= MAX_SEQUENCER_COLS) {
        prnt_err("❌ [TABLE] Cell access out of bounds: [%d, %d]", step, col);
        return NULL;
    }
    return &g_table_state.table[step][col];
}

// Set cell data and mark as changed
void table_set_cell(int step, int col, int sample_slot, float volume, float pitch, float pan, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    table_set_cell_ex(step, col, sample_slot, volume, pitch, pan, undo_record, -1);
}

void table_set_cell_ex(int step, int col, int sample_slot, float volume, float pitch, float pan, int undo_record, int play_once) {
    NativeStateLock state_lock(native_state_mutex());
    Cell* cell = table_get_cell(step, col);
    if (!cell) return;
    
    // Validate parameters
    if (sample_slot < CELL_FADE || sample_slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [TABLE] Invalid sample_slot: %d", sample_slot);
        return;
    }

    // Placing an ordinary sample in a Sub-tracks column replaces that section
    // lane as a whole. This also covers picker, paste and drag placement paths.
    // Snapshot import bypasses this rule while reconstructing saved cells.
    bool replace_mic_lane = false;
    int lane_start = 0, lane_end = 0;
    if (sample_slot >= 0 && !g_disable_sunvox_sync) {
        const Sample* incoming = sample_bank_get_sample(sample_slot);
        if (!incoming || incoming->mic_mode != 2) {
            const int section = table_get_section_at_step(step);
            if (section >= 0) {
                lane_start = table_get_section_start_step(section);
                lane_end = lane_start + table_get_section_step_count(section);
                for (int row = lane_start; row < lane_end; ++row) {
                    const int previous_slot = g_table_state.table[row][col].sample_slot;
                    if (previous_slot < 0 || previous_slot == sample_slot) continue;
                    const Sample* previous = sample_bank_get_sample(previous_slot);
                    if (previous && previous->mic_mode == 2) {
                        replace_mic_lane = true;
                        break;
                    }
                }
            }
        }
    }
    
    state_write_begin();
    if (replace_mic_lane) {
        for (int row = lane_start; row < lane_end; ++row)
            table_set_cell_defaults(&g_table_state.table[row][col]);
    }
    // Update cell
    const bool preserve_mic = cell->sample_slot == sample_slot && sample_slot >= 0;
    cell->play_once = sample_slot >= 0 && (play_once >= 0 ? (play_once != 0) :
        (preserve_mic ? cell->play_once : 0));
    if (!preserve_mic) {
        cell->mic_start_frame = 0;
        cell->mic_pass_count = 0;
        cell->mic_section_frames = 0;
    }
    cell->sample_slot = sample_slot;
    cell->settings.volume = volume;
    cell->settings.pitch = pitch;
    cell->settings.pan = pan;
    cell->is_processing = 0;
    table_mark_content_changed();
    
    prnt_debug("🎵 [TABLE] Set cell [%d, %d]: slot=%d, vol=%.2f, pitch=%.2f, pan=%.2f",
         step, col, sample_slot, volume, pitch, pan);

    // Track touched section for batched edit reconciliation.
    table_txn_mark_step_touched_internal(step);

    // Sync cell to SunVox pattern (unless sync is disabled for bulk operations
    // or we're inside a batched edit transaction).
    if (sunvox_wrapper_is_initialized() && !g_disable_sunvox_sync && g_edit_txn_depth == 0) {
        if (replace_mic_lane) sunvox_wrapper_sync_section(table_get_section_at_step(step));
        else sunvox_wrapper_sync_cell(step, col);
    }

    state_write_end();

    if (undo_record && g_edit_txn_depth == 0) {
        UndoRedoManager_record();
    }
}

int table_set_mic_cell_metadata(int step, int col, int start_frame, int pass_count, int section_frames) {
    NativeStateLock state_lock(native_state_mutex());
    Cell* cell = table_get_cell(step, col);
    if (!cell || cell->sample_slot < 0 || start_frame < 0 || pass_count < 0 ||
        section_frames < 0) return -1;
    state_write_begin();
    cell->mic_start_frame = start_frame;
    cell->mic_pass_count = pass_count;
    cell->mic_section_frames = section_frames;
    table_mark_content_changed();
    state_write_end();
    return 0;
}

// Set only volume/pitch settings for a cell
void table_set_cell_settings(int step, int col, float volume, float pitch, float pan, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    Cell* cell = table_get_cell(step, col);
    if (!cell) return;


    state_write_begin();
    cell->settings.volume = volume;
    cell->settings.pitch = pitch;
    cell->settings.pan = pan;
    table_mark_content_changed();
    prnt_debug("🎚️ [TABLE] Set settings [%d, %d]: vol=%.2f, pitch=%.2f, pan=%.2f", step, col, volume, pitch, pan);

    // Track touched section for batched edit reconciliation.
    table_txn_mark_step_touched_internal(step);

    // Sync cell to SunVox pattern (unless sync is disabled for bulk operations
    // or we're inside a batched edit transaction).
    if (sunvox_wrapper_is_initialized() && !g_disable_sunvox_sync && g_edit_txn_depth == 0) {
        sunvox_wrapper_sync_cell(step, col);
    }

    state_write_end();

    if (undo_record && g_edit_txn_depth == 0) {
        UndoRedoManager_record();
    }
}

// Set only sample slot for a cell
void table_set_cell_sample_slot(int step, int col, int sample_slot, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    Cell* cell = table_get_cell(step, col);
    if (!cell) return;
    if (sample_slot < CELL_FADE || sample_slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [TABLE] Invalid sample_slot: %d", sample_slot);
        return;
    }
    state_write_begin();
    if (cell->sample_slot != sample_slot || sample_slot < 0) {
        cell->play_once = 0;
        cell->mic_start_frame = 0;
        cell->mic_pass_count = 0;
        cell->mic_section_frames = 0;
    }
    cell->sample_slot = sample_slot;
    table_mark_content_changed();
    prnt("🎵 [TABLE] Set sample slot [%d, %d]: slot=%d", step, col, sample_slot);
    
    // Track touched section for batched edit reconciliation.
    table_txn_mark_step_touched_internal(step);

    // Sync cell to SunVox pattern (unless sync is disabled for bulk operations
    // or we're inside a batched edit transaction).
    if (sunvox_wrapper_is_initialized() && !g_disable_sunvox_sync && g_edit_txn_depth == 0) {
        sunvox_wrapper_sync_cell(step, col);
    }
    
    state_write_end();

    if (undo_record && g_edit_txn_depth == 0) {
        UndoRedoManager_record();
    }
}

// Clear cell and mark as changed
void table_clear_cell(int step, int col, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    Cell* cell = table_get_cell(step, col);
    if (!cell) return;
    state_write_begin();
    sunvox_preview_stop_cell(step, col);
    
    table_set_cell_defaults(cell);
    table_mark_content_changed();
    
    // prnt("🧹 [TABLE] Cleared cell [%d, %d]", step, col);  // Commented out to reduce log spam

    // Track touched section for batched edit reconciliation.
    table_txn_mark_step_touched_internal(step);

    // Sync cell to SunVox pattern (unless sync is disabled for bulk operations
    // or we're inside a batched edit transaction).
    if (sunvox_wrapper_is_initialized() && !g_disable_sunvox_sync && g_edit_txn_depth == 0) {
        sunvox_wrapper_sync_cell(step, col);
    }

    state_write_end();

    if (undo_record && g_edit_txn_depth == 0) {
        UndoRedoManager_record();
    }
}

// Bulk clear all cells (efficient for import/reset operations)
// This clears all cells in the table without syncing to SunVox
// Used during import when SunVox patterns are reset separately
void table_clear_all_cells(void) {
    NativeStateLock state_lock(native_state_mutex());
    prnt("🧹 [TABLE] Bulk clearing all cells (%d x %d = %d cells)", 
         MAX_SEQUENCER_STEPS, MAX_SEQUENCER_COLS, MAX_SEQUENCER_STEPS * MAX_SEQUENCER_COLS);
    
    state_write_begin();
    
    // Clear all cells in one pass
    for (int step = 0; step < MAX_SEQUENCER_STEPS; step++) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            table_set_cell_defaults(&g_table_state.table[step][col]);
        }
    }
    
    state_write_end();
    table_mark_content_changed();
    
    prnt("✅ [TABLE] Bulk clear complete");
    
    // Note: We do NOT sync to SunVox here as this is used during import
    // when patterns are being reset separately. The caller is responsible
    // for syncing after the import is complete.
}

// Insert step at given position
void table_insert_step(int section_index, int at_step, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section_index < 0 || section_index >= g_table_state.sections_count) {
        prnt_err("❌ [TABLE] Invalid section index: %d", section_index);
        return;
    }
    
    int section_start = g_table_state.sections[section_index].start_step;
    int section_end = section_start + g_table_state.sections[section_index].num_steps;
    
    // Calculate total table size before insertion
    int total_steps = 0;
    for (int i = 0; i < g_table_state.sections_count; i++) {
        total_steps += g_table_state.sections[i].num_steps;
    }
    
    if (at_step < section_start || at_step > section_end || total_steps >= MAX_SEQUENCER_STEPS) {
        prnt_err("❌ [TABLE] Cannot insert step at %d (section: %d-%d, total: %d, max: %d)", 
                 at_step, section_start, section_end, total_steps, MAX_SEQUENCER_STEPS);
        return;
    }
    if (!g_mic_resize_raw && at_step == section_end &&
        table_section_has_subtracks(section_index)) {
        if (!table_resize_mic_section(section_index,
                g_table_state.sections[section_index].num_steps + 1, undo_record))
            prnt_err("❌ [TABLE] Sub-tracks resize preparation failed; section unchanged");
        return;
    }
    if (!g_mic_resize_raw && table_section_has_subtracks(section_index)) {
        prnt_err("❌ [TABLE] Middle-step insertion in a Sub-tracks section is not supported");
        return;
    }
    
    // Mutate under seqlock
    state_write_begin();

    // CRITICAL: Shift ALL rows from the end of table down to insertion point
    // This ensures subsequent sections' data moves down by 1 row
    for (int step = total_steps - 1; step >= at_step; step--) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            g_table_state.table[step + 1][col] = g_table_state.table[step][col];
        }
    }
    
    // Clear the new row at insertion point
    for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
        table_set_cell_defaults(&g_table_state.table[at_step][col]);
    }
    
    // Increase section length
    g_table_state.sections[section_index].num_steps++;
    // Recompute all section start_step values to eliminate gaps
    table_recompute_section_starts();

    state_write_end();
    table_mark_content_changed();
    
    prnt("➕ [TABLE] Inserted step at %d in section %d (section steps: %d, total steps: %d)", 
         at_step, section_index, g_table_state.sections[section_index].num_steps, total_steps + 1);

    // Recreate SunVox pattern with new size
    sunvox_wrapper_create_section_pattern(section_index, g_table_state.sections[section_index].num_steps);

    if (undo_record) {
        UndoRedoManager_record();
    }
}

// Delete step at given position
void table_delete_step(int section_index, int at_step, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section_index < 0 || section_index >= g_table_state.sections_count) {
        prnt_err("❌ [TABLE] Invalid section index: %d", section_index);
        return;
    }
    
    int section_start = g_table_state.sections[section_index].start_step;
    int section_end = section_start + g_table_state.sections[section_index].num_steps;
    
    // Calculate total table size before deletion
    int total_steps = 0;
    for (int i = 0; i < g_table_state.sections_count; i++) {
        total_steps += g_table_state.sections[i].num_steps;
    }
    
    if (at_step < section_start || at_step >= section_end || g_table_state.sections[section_index].num_steps <= 1) {
        prnt_err("❌ [TABLE] Cannot delete step at %d (section: %d-%d, steps: %d)", 
                 at_step, section_start, section_end-1, g_table_state.sections[section_index].num_steps);
        return;
    }
    if (!g_mic_resize_raw && at_step == section_end - 1 &&
        table_section_has_subtracks(section_index)) {
        if (!table_resize_mic_section(section_index,
                g_table_state.sections[section_index].num_steps - 1, undo_record))
            prnt_err("❌ [TABLE] Sub-tracks resize preparation failed; section unchanged");
        return;
    }
    if (!g_mic_resize_raw && table_section_has_subtracks(section_index)) {
        prnt_err("❌ [TABLE] Middle-step deletion in a Sub-tracks section is not supported");
        return;
    }
    
    // Mutate under seqlock
    state_write_begin();

    // CRITICAL: Shift ALL rows from deletion point to end of table up by 1
    // This ensures subsequent sections' data moves up by 1 row
    for (int step = at_step; step < total_steps - 1; step++) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            g_table_state.table[step][col] = g_table_state.table[step + 1][col];
        }
    }
    
    // Clear the last row in table (now empty after shift)
    for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
        table_set_cell_defaults(&g_table_state.table[total_steps - 1][col]);
    }
    
    // Decrease section length
    g_table_state.sections[section_index].num_steps--;
    // Recompute all section start_step values to eliminate gaps
    table_recompute_section_starts();

    state_write_end();
    table_mark_content_changed();
    
    prnt("➖ [TABLE] Deleted step at %d in section %d (section steps: %d, total steps: %d)", 
         at_step, section_index, g_table_state.sections[section_index].num_steps, total_steps - 1);

    // Recreate SunVox pattern with new size
    sunvox_wrapper_create_section_pattern(section_index, g_table_state.sections[section_index].num_steps);

    if (undo_record) {
        UndoRedoManager_record();
    }
}

struct MicResizeAsset {
    int previous_slot = -1, staged_slot = -1;
    std::string path, id;
    Sample sample{};
    std::vector<MicSubtrackSongSection> layout;
    struct Anchor { int section, col, local_row; };
    std::vector<Anchor> anchors;
};
struct MicResizeStaging {
    std::vector<MicResizeAsset> assets;
    bool committed = false;
    ~MicResizeStaging() {
        if (!committed)
            for (const auto& asset : assets)
                if (!asset.path.empty()) remove(asset.path.c_str());
    }
};

static bool table_stage_mic_asset(int old_slot,
        const std::vector<MicSubtrackSectionSelection>& selections,
        std::vector<MicResizeAsset::Anchor> anchors,
        bool reserved[MAX_SAMPLE_SLOTS], MicResizeStaging& staging,
        const std::vector<MicSubtrackPass>* prepared = nullptr) {
    const Sample* old = sample_bank_get_sample(old_slot);
    if (!old || !old->loaded || old->mic_mode != 2 ||
        !old->mic_source_path[0] || !old->file_path[0] ||
        (!prepared && selections.empty())) return false;
    std::vector<MicSubtrackPass> passes, remapped;
    if (prepared) remapped = *prepared;
    else if (!mic_subtrack_read_wav_map(old->file_path, passes) ||
        !mic_subtrack_resequence(passes, selections, remapped)) return false;
    MicResizeAsset asset;
    asset.previous_slot = old_slot;
    asset.anchors = std::move(anchors);
    if (!mic_subtrack_song_layout(remapped, asset.layout)) return false;
    if (asset.layout.back().start_frame + asset.layout.back().frame_count > INT_MAX ||
        remapped.size() > INT_MAX || remapped.front().duration > INT_MAX) return false;
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS - 1; ++slot) {
        if (!reserved[slot] && !sample_bank_is_loaded(slot)) {
            asset.staged_slot = slot; reserved[slot] = true; break;
        }
    }
    if (asset.staged_slot < 0) return false;
    static std::atomic<uint64_t> next_edit{0};
    const uint64_t nonce = (uint64_t)std::chrono::steady_clock::now()
        .time_since_epoch().count() + next_edit.fetch_add(1);
    char path[SAMPLE_MAX_PATH], id[SAMPLE_MAX_ID];
    const char* slash = strrchr(old->file_path, '/');
    const int directory_length = slash ? (int)(slash - old->file_path + 1) : 0;
    const int path_len = snprintf(path, sizeof(path), "%.*sMic_edit_%llu.wav",
        directory_length, old->file_path, (unsigned long long)nonce);
    if (path_len <= 0 || path_len >= (int)sizeof(path) || access(path, F_OK) == 0)
        return false;
    snprintf(id, sizeof(id), "project_mic_edit_%llu_take_%016llx",
        (unsigned long long)nonce,
        (unsigned long long)mic_take_color_identity(old->sample_id, old->file_path));
    asset.path = path; asset.id = id;
    staging.assets.push_back(std::move(asset));
    MicResizeAsset& current = staging.assets.back();
    if (!mic_subtrack_render_edited_asset(old->mic_source_path, path, remapped) ||
        sunvox_wrapper_load_unused_sample(current.staged_slot, path) != 0 ||
        sunvox_wrapper_configure_mic_sample_loop(current.staged_slot,
            (int)(current.layout.back().start_frame + current.layout.back().frame_count),
            !playback_get_mic_state().song_mode) != 0 ||
        sample_bank_prepare_mic_decoder(current.staged_slot, path) != 0 ||
        sample_bank_prepare_mic_metadata(current.staged_slot, path, id,
            &current.sample) != 0) return false;
    current.sample.settings = old->settings;
    current.sample.mic_mode = 2;
    current.sample.mic_pass_count = (int)remapped.size();
    current.sample.mic_period_frames = (int)remapped.front().duration;
    current.sample.mic_total_frames = (int)(current.layout.back().start_frame +
                                           current.layout.back().frame_count);
    snprintf(current.sample.mic_source_path, SAMPLE_MAX_PATH, "%s", old->mic_source_path);
    return true;
}

static void table_publish_mic_assets(MicResizeStaging& staging) {
    table_begin_edit_transaction();
    for (const auto& asset : staging.assets) {
        sample_bank_publish_prepared_mic(asset.staged_slot, &asset.sample);
        for (const auto& anchor : asset.anchors) {
            const int row = g_table_state.sections[anchor.section].start_step +
                std::min(anchor.local_row, g_table_state.sections[anchor.section].num_steps - 1);
            const MicSubtrackSongSection* part = nullptr;
            for (const auto& candidate : asset.layout)
                if (candidate.section == anchor.section) { part = &candidate; break; }
            if (!part) continue;
            table_set_cell_sample_slot(row, anchor.col, asset.staged_slot, 0);
            table_set_mic_cell_metadata(row, anchor.col, (int)part->start_frame,
                (int)part->pass_count, (int)part->frame_count);
            g_table_state.table[row][anchor.col].play_once = 1;
            table_txn_mark_section_touched(anchor.section);
            sunvox_wrapper_reset_subtrack_playback(anchor.section, anchor.col);
        }
    }
    table_end_edit_transaction(0);
    for (const auto& asset : staging.assets)
        sample_bank_release_unused_mic(asset.previous_slot);
    staging.committed = true;
}

// End resizing prepares every affected take before changing any grid row.
// Old WAVs remain on disk for Undo; each new asset has a single active slot.
static bool table_resize_mic_section(int section, int new_steps, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= g_table_state.sections_count || new_steps <= 0 ||
        new_steps > MAX_SEQUENCER_STEPS) return false;
    const int old_steps = g_table_state.sections[section].num_steps;
    int total_steps = 0;
    for (int i = 0; i < g_table_state.sections_count; ++i)
        total_steps += g_table_state.sections[i].num_steps;
    if (total_steps + new_steps - old_steps > MAX_SEQUENCER_STEPS) return false;
    MicResizeStaging staging;
    auto& staged = staging.assets;
    bool reserved[MAX_SAMPLE_SLOTS]{};
    const int section_start = g_table_state.sections[section].start_step;
    const int section_end = section_start + old_steps;
    for (int row = section_start; row < section_end; ++row)
      for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
        const Cell& anchor = g_table_state.table[row][col];
        const int old_slot = anchor.sample_slot;
        const Sample* old = old_slot >= 0 ? sample_bank_get_sample(old_slot) : nullptr;
        if (!old || !old->loaded || old->mic_mode != 2 || anchor.mic_pass_count <= 0)
            continue;
        bool already = false;
        for (const auto& asset : staged)
            if (asset.previous_slot == old_slot) { already = true; break; }
        if (already) continue;
        std::vector<MicSubtrackSectionSelection> selections;
        std::vector<MicResizeAsset::Anchor> anchors;
        for (int s = 0; s < g_table_state.sections_count; ++s) {
            const int start = g_table_state.sections[s].start_step;
            const int end = start + g_table_state.sections[s].num_steps;
            const Cell* found = nullptr;
            for (int r = start; r < end; ++r)
              for (int c = 0; c < MAX_SEQUENCER_COLS; ++c) {
                const Cell& cell = g_table_state.table[r][c];
                if (cell.sample_slot != old_slot || cell.mic_pass_count <= 0) continue;
                if (found && found->mic_start_frame != cell.mic_start_frame) return false;
                found = &cell;
                anchors.push_back({s, c, r - start});
            }
            if (found) selections.push_back({s, (uint64_t)found->mic_start_frame,
                (uint32_t)(s == section ? new_steps : g_table_state.sections[s].num_steps)});
        }
        if (!table_stage_mic_asset(old_slot, selections, std::move(anchors),
                reserved, staging)) return false;
    }
    if (staged.empty()) return false;
    // A sustained voice cannot change its backing sample mid-render. Applying
    // the prepared edit on the control thread stops playback before mutation.
    if (playback_get_mic_state().is_playing) playback_stop();
    sunvox_wrapper_stop();
    g_mic_resize_raw = true;
    while (g_table_state.sections[section].num_steps < new_steps) {
        const int at = g_table_state.sections[section].start_step +
                       g_table_state.sections[section].num_steps;
        table_insert_step(section, at, 0);
    }
    while (g_table_state.sections[section].num_steps > new_steps) {
        const int at = g_table_state.sections[section].start_step +
                       g_table_state.sections[section].num_steps - 1;
        table_delete_step(section, at, 0);
    }
    g_mic_resize_raw = false;
    table_publish_mic_assets(staging);
    if (undo_record) UndoRedoManager_record();
    return true;
}

// The command runs on a Dart worker isolate. Control ownership pins all source
// identities while disk/decoder work proceeds without holding render exclusion.
static std::atomic<uint32_t> g_resize_generation{0};
static std::atomic<bool> g_resize_busy{false};
uint32_t table_resize_generation(void) { return g_resize_generation.load(); }
void table_cancel_resize(void) { g_resize_generation.fetch_add(1); }

int table_resize_section(int section, int action, int policy, uint32_t generation) {
    bool idle = false;
    if (!g_resize_busy.compare_exchange_strong(idle, true)) return TABLE_RESIZE_BUSY;
    struct BusyScope { ~BusyScope() { g_resize_busy.store(false); } } busy;
    NativeStateLock ownership(native_state_mutex());
    if (generation != g_resize_generation.load()) return TABLE_RESIZE_CANCELLED;
    if (section < 0 || section >= g_table_state.sections_count ||
        action < 0 || action > 3 || policy < 0 || policy > 1) return TABLE_RESIZE_INVALID;
    try {
        const int old_steps = g_table_state.sections[section].num_steps;
        const int steps = action == TABLE_RESIZE_ADD_ROW ? old_steps + 1 : action == TABLE_RESIZE_REMOVE_ROW ? old_steps - 1 :
            action == TABLE_RESIZE_DOUBLE ? old_steps * 2 : (old_steps + 1) / 2;
        if (steps < 4) return TABLE_RESIZE_INVALID;
        int total = 0;
        for (int s = 0; s < g_table_state.sections_count; ++s)
            total += g_table_state.sections[s].num_steps;
        if (total + steps - old_steps > MAX_SEQUENCER_STEPS) return TABLE_RESIZE_CAPACITY;
        std::unique_ptr<TableState> target(new TableState(g_table_state));
        std::unique_ptr<SampleBankState> bank(new SampleBankState(*sample_bank_get_state_ptr()));
        std::unique_ptr<PlaybackState> playback(new PlaybackState(*playback_get_state_ptr()));
        const int start = target->sections[section].start_step;
        const int end = start + old_steps;
        const int delta = steps - old_steps;
        // Move subsequent sections once; ordinary cells retain their full POD.
        memmove(&target->table[end + delta], &target->table[end],
            (total - end) * sizeof(target->table[0]));
        for (int r = start + std::min(steps, old_steps); r < start + steps; ++r) {
            for (int c = 0; c < MAX_SEQUENCER_COLS; ++c) {
                if (action == TABLE_RESIZE_DOUBLE)
                    target->table[r][c] = g_table_state.table[start + (r-start) % old_steps][c];
                else table_set_cell_defaults(&target->table[r][c]);
            }
        }
        for (int r = total + delta; r < total; ++r)
            for (auto& cell : target->table[r]) table_set_cell_defaults(&cell);
        target->sections[section].num_steps = steps;
        for (int s = section + 1; s < target->sections_count; ++s)
            target->sections[s].start_step += delta;
        MicResizeStaging staging;
        bool reserved[MAX_SAMPLE_SLOTS]{};
        struct Anchor { int section, row, col; Cell cell; };
        std::vector<Anchor> anchors;
        for (int s = 0; s < g_table_state.sections_count; ++s)
            for (int r = 0; r < g_table_state.sections[s].num_steps; ++r)
                for (int c = 0; c < MAX_SEQUENCER_COLS; ++c) {
                    const auto& cell = g_table_state.table[g_table_state.sections[s].start_step+r][c];
                    if (cell.sample_slot >= 0 && cell.mic_pass_count > 0 &&
                        bank->samples[cell.sample_slot].mic_mode == 2)
                        anchors.push_back({s, r, c, cell});
                }
        std::vector<bool> visited(anchors.size(), false);
        for (size_t i = 0; i < anchors.size(); ++i) {
            if (anchors[i].section != section || visited[i]) continue;
            std::vector<size_t> group{i};
            auto follows = [&](size_t a, size_t b) {
                const auto& x = anchors[a]; const auto& y = anchors[b];
                return y.section == x.section + 1 && x.col == y.col &&
                    x.cell.sample_slot == y.cell.sample_slot &&
                    y.cell.mic_start_frame == x.cell.mic_start_frame + x.cell.mic_section_frames;
            };
            bool changed = true;
            while (changed) {
                changed = false;
                for (size_t j = 0; j < anchors.size(); ++j) {
                    if (std::find(group.begin(), group.end(), j) != group.end()) continue;
                    if (follows(j, group.front())) { group.insert(group.begin(), j); changed = true; }
                    else if (follows(group.back(), j)) { group.push_back(j); changed = true; }
                }
            }
            for (size_t j : group) visited[j] = true;
            const auto& first = anchors[group.front()];
            const auto& last = anchors[group.back()];
            const int slot = first.cell.sample_slot;
            std::vector<MicSubtrackPass> all, input, remapped;
            if (!mic_subtrack_read_wav_map(bank->samples[slot].file_path, all)) return TABLE_RESIZE_PREPARATION_FAILED;
            uint64_t offset = 0;
            for (const auto& p : all) {
                if (offset >= (uint64_t)first.cell.mic_start_frame &&
                    offset < (uint64_t)last.cell.mic_start_frame + last.cell.mic_section_frames) {
                    MicSubtrackPass local = p;
                    // A pasted piece keeps its source offsets, but its WAV map
                    // may still name the original section. Resolve ownership
                    // through the live anchors before applying a local resize.
                    bool located = false;
                    for (const auto j : group) {
                        const auto& a = anchors[j];
                        if (offset < (uint64_t)a.cell.mic_start_frame ||
                            offset >= (uint64_t)a.cell.mic_start_frame + a.cell.mic_section_frames) continue;
                        local.section = a.section;
                        local.steps = g_table_state.sections[a.section].num_steps;
                        local.repeat = input.empty() || input.back().section != local.section
                            ? 0 : input.back().repeat + 1;
                        located = true;
                        break;
                    }
                    if (!located) return TABLE_RESIZE_PREPARATION_FAILED;
                    input.push_back(std::move(local));
                }
                offset += p.duration;
            }
            if (input.empty()) return TABLE_RESIZE_PREPARATION_FAILED;
            // Clear only this component, including doubled copies of its anchors.
            for (const auto j : group) {
                const auto& a = anchors[j];
                if (a.row < target->sections[a.section].num_steps)
                    table_set_cell_defaults(&target->table[target->sections[a.section].start_step + a.row][a.col]);
                if (a.section == section && action == TABLE_RESIZE_DOUBLE)
                    table_set_cell_defaults(&target->table[start + a.row + old_steps][a.col]);
            }
            // All four section controls repartition Sub-tracks automatically.
            // Source order/rate is unchanged; only the final part can be padded.
            {
                std::vector<MicSubtrackPass> windows;
                const uint32_t rate = mic_resize_sample_rate(bank->samples[slot].file_path);
                if (!rate) return TABLE_RESIZE_PREPARATION_FAILED;
                const bool song = playback->song_mode || group.size() > 1;
                const int final_section = song ? target->sections_count - 1 : first.section;
                for (int s = first.section; s <= final_section; ++s) {
                    const int n = target->sections[s].num_steps;
                    const Cell* settings = &first.cell;
                    for (const auto j : group) if (anchors[j].section == s) settings = &anchors[j].cell;
                    double pitch = settings->settings.pitch > 0 ? settings->settings.pitch :
                        bank->samples[slot].settings.pitch;
                    if (pitch <= 0) pitch = 1;
                    pitch = pow(2.0, std::round(12 * log2(pitch)) / 12.0);
                    const uint64_t period = (uint64_t)llround((double)rate * 60 * n * pitch /
                        (4 * std::max(1, playback->bpm)));
                    if (!period || period > INT_MAX) return TABLE_RESIZE_CAPACITY;
                    const int repeats = song ? std::max(1, playback->sections_loops_num_storage[s]) : 1;
                    for (int repeat = 0; repeat < repeats; ++repeat) {
                        MicSubtrackPass w{s, (uint32_t)repeat, period, {}};
                        w.steps = w.base_steps = n;
                        windows.push_back(std::move(w));
                    }
                }
                if (!mic_reflow_parts(input, windows, remapped)) return TABLE_RESIZE_PREPARATION_FAILED;
            }
            std::vector<MicSubtrackSongSection> layout;
            if (!mic_subtrack_song_layout(remapped, layout)) return TABLE_RESIZE_PREPARATION_FAILED;
            std::vector<Cell*> destinations;
            for (const auto& piece : layout) {
                const int s = piece.section;
                int row = s == first.section ? std::min(first.row, target->sections[s].num_steps-1) : 0;
                const Cell* settings = &first.cell;
                for (const auto j : group) if (anchors[j].section == s) {
                    settings = &anchors[j].cell;
                    row = std::min(anchors[j].row, target->sections[s].num_steps-1);
                }
                // Padding after a short final part is empty placement space,
                // not a recording footprint. Preserve ordinary cells there.
                int footprint = 0;
                for (const auto& p : remapped) if (p.section == s && p.duration)
                    footprint = std::max(footprint, (int)std::min<uint64_t>(p.steps,
                        (std::min(p.duration, p.base_duration) * p.steps + p.duration - 1) / p.duration));
                const int occupied_end = std::min(target->sections[s].num_steps, row + footprint);
                for (int r = row; r < occupied_end; ++r) {
                    const int slot = target->table[target->sections[s].start_step+r][first.col].sample_slot;
                    if (slot >= 0 || (r == row && slot != CELL_EMPTY))
                        return TABLE_RESIZE_CONFLICT;
                }
                Cell& cell = target->table[target->sections[s].start_step+row][first.col];
                cell = *settings;
                cell.mic_start_frame = (int)piece.start_frame;
                cell.mic_pass_count = (int)piece.pass_count;
                cell.mic_section_frames = (int)piece.frame_count;
                cell.play_once = 1;
                destinations.push_back(&cell);
            }
            if (!table_stage_mic_asset(slot, {}, {}, reserved, staging, &remapped))
                return generation != g_resize_generation.load() ? TABLE_RESIZE_CANCELLED : TABLE_RESIZE_PREPARATION_FAILED;
            const auto& asset = staging.assets.back();
            bank->samples[asset.staged_slot] = asset.sample;
            for (auto* cell : destinations) cell->sample_slot = asset.staged_slot;
            if (generation != g_resize_generation.load()) return TABLE_RESIZE_CANCELLED;
        }
        PreparedProjectPatterns patterns;
        patterns.playback = playback.get();
        if (!sunvox_wrapper_prepare_project_patterns(*target, *bank, patterns)) return TABLE_RESIZE_PREPARATION_FAILED;
        const int render_lock = sunvox_wrapper_lock_state();
        if (generation != g_resize_generation.load() ||
            !sunvox_wrapper_validate_project_patterns(patterns)) {
            sunvox_wrapper_unlock_state(render_lock);
            return generation != g_resize_generation.load() ? TABLE_RESIZE_CANCELLED : TABLE_RESIZE_PREPARATION_FAILED;
        }
        for (const auto& asset : staging.assets) {
            if (!sample_bank_can_publish_mic(asset.staged_slot, &asset.sample,
                    sunvox_wrapper_get_generation())) {
                sunvox_wrapper_unlock_state(render_lock);
                return TABLE_RESIZE_PREPARATION_FAILED;
            }
        }
        if (!staging.assets.empty()) {
            playback->is_playing = 0;
            playback_stop();
            sunvox_wrapper_stop();
        }
        for (const auto& asset : staging.assets)
            sample_bank_publish_prepared_mic(asset.staged_slot, &asset.sample);
        table_apply_state(target.get());
        sunvox_wrapper_commit_project_patterns(patterns);
        const int current = std::max(0, std::min(target->sections_count-1, playback->current_section));
        playback->region_start = target->sections[current].start_step;
        playback->region_end = playback->region_start + target->sections[current].num_steps;
        playback_apply_prepared_state(playback.get(), patterns.restored_section,
            patterns.restored_step, patterns.restored_repeat);
        sunvox_wrapper_unlock_state(render_lock);
        staging.committed = true;
        for (const auto& asset : staging.assets) sample_bank_release_unused_mic(asset.previous_slot);
        UndoRedoManager_record();
        return TABLE_RESIZE_OK;
    } catch (const std::bad_alloc&) { return TABLE_RESIZE_PREPARATION_FAILED; }
}

int table_get_max_steps(void) {
    return MAX_SEQUENCER_STEPS;
}

int table_get_max_cols(void) {
    return MAX_SEQUENCER_COLS;
}

int table_get_sections_count(void) {
    return g_table_state.sections_count;
}

uint64_t table_get_section_id(int section_index) {
    NativeStateLock lock(native_state_mutex());
    if (section_index < 0 || section_index >= g_table_state.sections_count) return 0;
    return g_table_state.section_ids[section_index];
}

int table_find_section_by_id(uint64_t id) {
    if (!id) return -1;
    NativeStateLock lock(native_state_mutex());
    for (int i = 0; i < g_table_state.sections_count; ++i) {
        if (g_table_state.section_ids[i] == id) return i;
    }
    return -1;
}

// Helper to calculate which section a step belongs to
int table_get_section_at_step(int step) {
    for (int i = 0; i < g_table_state.sections_count; i++) {
        int start = g_table_state.sections[i].start_step;
        int end = start + g_table_state.sections[i].num_steps;
        if (step >= start && step < end) {
            return i;
        }
    }
    return -1; // Not in any section
}

int table_get_section_start_step(int section_index) {
    if (section_index < 0 || section_index >= g_table_state.sections_count) {
        return 0;
    }
    return g_table_state.sections[section_index].start_step;
}

int table_get_section_step_count(int section_index) {
    if (section_index < 0 || section_index >= g_table_state.sections_count) {
        return DEFAULT_SECTION_STEPS; // Default section size
    }
    return g_table_state.sections[section_index].num_steps;
}

// Section management functions
void table_set_section_step_count(int section_index, int steps, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section_index < 0 || section_index >= g_table_state.sections_count) {
        prnt_err("❌ [TABLE] Invalid section index: %d", section_index);
        return;
    }
    if (!g_mic_resize_raw && steps != g_table_state.sections[section_index].num_steps &&
        table_section_has_subtracks(section_index)) {
        if (!table_resize_mic_section(section_index, steps, undo_record))
            prnt_err("❌ [TABLE] Sub-tracks resize preparation failed; section unchanged");
        return;
    }
    
    if (steps > 0 && steps <= MAX_SEQUENCER_STEPS) {
        state_write_begin();
        g_table_state.sections[section_index].num_steps = steps;
        // Recompute all section start_step values to eliminate gaps
        table_recompute_section_starts();
        state_write_end();
        table_mark_content_changed();
        
        prnt("📏 [TABLE] Set section %d step count to %d", section_index, steps);
        
        // Recreate SunVox pattern with new size
        sunvox_wrapper_create_section_pattern(section_index, steps);
        
        if (undo_record) {
            UndoRedoManager_record();
        }
    } else {
        prnt_err("❌ [TABLE] Invalid steps count: %d", steps);
    }
}

// Insert at a gap. Existing patterns keep their IDs when the new one is moved into place.
static bool table_insert_section(int steps, int copy_from_section, int index, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    const int old_count = g_table_state.sections_count;
    if (old_count >= MAX_SECTIONS || index < 0 || index > old_count ||
        copy_from_section >= old_count) return false;
    const bool copy = copy_from_section >= 0;
    const int new_steps = copy ? g_table_state.sections[copy_from_section].num_steps
        : (steps > 0 && steps <= MAX_SEQUENCER_STEPS ? steps : DEFAULT_SECTION_STEPS);
    int existing_steps = 0;
    for (int s = 0; s < old_count; ++s) existing_steps += g_table_state.sections[s].num_steps;
    if (existing_steps + new_steps > MAX_SEQUENCER_STEPS) return false;

    if (!g_mic_section_raw && copy) {
        bool needs_resequence = table_section_has_subtracks(copy_from_section);
        if (index < old_count) {
            for (int s = index; s < old_count; ++s)
                needs_resequence |= table_section_has_subtracks(s);
        }
        if (needs_resequence) {
            std::vector<int> order;
            for (int s = 0; s < old_count; ++s) order.push_back(s);
            order.insert(order.begin() + index, copy_from_section);
            return table_resequence_mic_sections(order, [=] {
                table_insert_section(steps, copy_from_section, index, 0);
            }, undo_record);
        }
    }

    const auto* playback = playback_get_state_ptr();
    const bool was_playing = playback && playback->is_playing;
    const int bpm = playback ? playback->bpm : 120;
    if (was_playing) playback_stop();

    const int start = index < old_count ? g_table_state.sections[index].start_step : existing_steps;
    const int source_start = copy ? g_table_state.sections[copy_from_section].start_step : 0;
    const int render_lock = sunvox_wrapper_lock_state();
    state_write_begin();
    if (index < old_count) {
        memmove(g_table_state.table + start + new_steps, g_table_state.table + start,
            (existing_steps - start) * sizeof(g_table_state.table[0]));
        for (int s = old_count; s > index; --s) {
            g_table_state.sections[s] = g_table_state.sections[s - 1];
            g_table_state.section_ids[s] = g_table_state.section_ids[s - 1];
            for (int l = 0; l < MAX_LAYERS_PER_SECTION; ++l) {
                g_table_state.layers[s][l] = g_table_state.layers[s - 1][l];
                g_table_state.section_layer_reverb[s][l] = g_table_state.section_layer_reverb[s - 1][l];
                g_table_state.section_layer_eq[s][l] = g_table_state.section_layer_eq[s - 1][l];
                g_table_state.section_layer_delay[s][l] = g_table_state.section_layer_delay[s - 1][l];
                g_table_state.section_layer_volume[s][l] = g_table_state.section_layer_volume[s - 1][l];
                g_table_state.section_layer_drive[s][l] = g_table_state.section_layer_drive[s - 1][l];
            }
        }
    }
    const int source = copy_from_section + (copy && copy_from_section >= index ? 1 : 0);
    g_table_state.sections[index] = copy ? g_table_state.sections[source]
        : Section{start, new_steps, 0, 0, 100};
    g_table_state.section_ids[index] = ++g_next_section_id;
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; ++l) {
        g_table_state.layers[index][l] = copy ? g_table_state.layers[source][l] : Layer{MAX_COLS_PER_LAYER};
        g_table_state.section_layer_reverb[index][l] = copy
            ? g_table_state.section_layer_reverb[source][l] : SectionLayerReverb{0, 128, 128};
        g_table_state.section_layer_eq[index][l] = copy ? g_table_state.section_layer_eq[source][l] : SectionLayerEq{};
        g_table_state.section_layer_delay[index][l] = copy
            ? g_table_state.section_layer_delay[source][l] : DelaySettings{1, 25, 0};
        g_table_state.section_layer_volume[index][l] = copy ? g_table_state.section_layer_volume[source][l] : 128;
        g_table_state.section_layer_drive[index][l] = copy ? g_table_state.section_layer_drive[source][l] : BusDriveSettings{};
    }
    if (copy) {
        const int moved_source_start = source_start + (copy_from_section >= index ? new_steps : 0);
        memcpy(g_table_state.table + start, g_table_state.table + moved_source_start,
            new_steps * sizeof(g_table_state.table[0]));
    } else {
        for (int step = start; step < start + new_steps; ++step)
            for (auto& cell : g_table_state.table[step]) table_set_cell_defaults(&cell);
    }
    g_table_state.sections_count++;
    table_recompute_section_starts();
    state_write_end();
    table_mark_content_changed();

    if (copy) playback_insert_section_loops(index, old_count, copy_from_section);
    // The temporary last pattern is moved into the gap and filled with the new section.
    const int pattern_steps = g_table_state.sections[old_count].num_steps;
    sunvox_wrapper_create_section_pattern(old_count, pattern_steps);
    if (index < old_count) {
        sunvox_wrapper_reorder_section(old_count, index);
        sunvox_wrapper_create_section_pattern(index, new_steps);
    }
    sunvox_wrapper_unlock_state(render_lock);

    switch_to_section(index);
    if (was_playing) playback_start(bpm, table_get_section_start_step(index));
    if (undo_record) UndoRedoManager_record();
    return true;
}

void table_append_section(int steps, int copy_from_section, int undo_record) {
    NativeStateLock lock(native_state_mutex());
    // Preserve the implicit empty-section fallback used by project import.
    if (copy_from_section >= g_table_state.sections_count) copy_from_section = -1;
    table_insert_section(steps, copy_from_section, g_table_state.sections_count, undo_record);
}

int table_insert_section_copy(int source_index, int target_index, int undo_record) {
    return source_index >= 0 && table_insert_section(0, source_index, target_index, undo_record);
}

// Delete a section by index; shifts subsequent sections up and compacts start_step
void table_delete_section(int section_index, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section_index < 0 || section_index >= g_table_state.sections_count) {
        prnt_err("❌ [TABLE] Invalid section index: %d", section_index);
        return;
    }
    if (g_table_state.sections_count <= 1) {
        prnt_err("❌ [TABLE] Cannot delete the last remaining section");
        return;
    }
    if (!g_mic_section_raw) {
        bool has_subtracks = false;
        for (int s = 0; s < g_table_state.sections_count; ++s)
            has_subtracks |= table_section_has_subtracks(s);
        if (has_subtracks) {
            std::vector<int> order;
            for (int s = 0; s < g_table_state.sections_count; ++s)
                if (s != section_index) order.push_back(s);
            if (!table_resequence_mic_sections(order,
                    [=] { table_delete_section(section_index, 0); }, undo_record))
                prnt_err("❌ [TABLE] Sub-tracks section deletion preparation failed; project unchanged");
            return;
        }
    }

    int remove_start = g_table_state.sections[section_index].start_step;
    int remove_steps = g_table_state.sections[section_index].num_steps;
    int total_steps = 0;
    for (int i = 0; i < g_table_state.sections_count; i++) total_steps += g_table_state.sections[i].num_steps;

    state_write_begin();

    // Shift table cells up to cover removed section range
    for (int step = remove_start; step < total_steps - remove_steps; step++) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            g_table_state.table[step][col] = g_table_state.table[step + remove_steps][col];
        }
    }
    // Clear trailing cells
    for (int step = total_steps - remove_steps; step < total_steps; step++) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            table_set_cell_defaults(&g_table_state.table[step][col]);
        }
    }

    // Shift sections metadata down and recompute start_step chain
    for (int i = section_index; i < g_table_state.sections_count - 1; i++) {
        g_table_state.sections[i] = g_table_state.sections[i + 1];
        g_table_state.section_ids[i] = g_table_state.section_ids[i + 1];
        // Shift layers row along with section metadata
        for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
            g_table_state.layers[i][l] = g_table_state.layers[i + 1][l];
            g_table_state.section_layer_reverb[i][l] = g_table_state.section_layer_reverb[i + 1][l];
            g_table_state.section_layer_eq[i][l] = g_table_state.section_layer_eq[i + 1][l];
            g_table_state.section_layer_delay[i][l] = g_table_state.section_layer_delay[i + 1][l];
            g_table_state.section_layer_volume[i][l] = g_table_state.section_layer_volume[i + 1][l];
            g_table_state.section_layer_drive[i][l] = g_table_state.section_layer_drive[i + 1][l];
        }
    }
    g_table_state.sections_count--;
    g_table_state.section_ids[g_table_state.sections_count] = 0;
    // Recompute all section start_step values to eliminate gaps
    table_recompute_section_starts();
    // Reset trailing layers row to defaults
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
        g_table_state.layers[g_table_state.sections_count][l].len = MAX_COLS_PER_LAYER;
        g_table_state.section_layer_reverb[g_table_state.sections_count][l].send = 0;
        g_table_state.section_layer_reverb[g_table_state.sections_count][l].room = 128;
        g_table_state.section_layer_reverb[g_table_state.sections_count][l].damp = 128;
        g_table_state.section_layer_eq[g_table_state.sections_count][l].low_db = 0;
        g_table_state.section_layer_eq[g_table_state.sections_count][l].mid_db = 0;
        g_table_state.section_layer_eq[g_table_state.sections_count][l].high_db = 0;
        g_table_state.section_layer_delay[g_table_state.sections_count][l] = {1, 25, 0};
        g_table_state.section_layer_volume[g_table_state.sections_count][l] = 128;
        g_table_state.section_layer_drive[g_table_state.sections_count][l] = {0.f, 0.f};
    }

    state_write_end();
    table_mark_content_changed();

    prnt("🗑️ [TABLE] Deleted section %d (steps=%d)", section_index, remove_steps);
    
    // Remove SunVox pattern (it was at the end before shift)
    sunvox_wrapper_remove_section_pattern(g_table_state.sections_count); // old last index
    
    // Recreate all section patterns since they shifted
    for (int i = 0; i < g_table_state.sections_count; i++) {
        sunvox_wrapper_create_section_pattern(i, g_table_state.sections[i].num_steps);
    }

    if (undo_record) {
        UndoRedoManager_record();
    }
}

static bool table_resequence_mic_sections(const std::vector<int>& order,
        const std::function<void()>& apply, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (order.empty() || order.size() > MAX_SECTIONS) return false;
    for (int old_section : order)
        if (old_section < 0 || old_section >= g_table_state.sections_count)
            return false;
    MicResizeStaging staging;
    bool reserved[MAX_SAMPLE_SLOTS]{}, seen[MAX_SAMPLE_SLOTS]{};
    std::vector<int> retired;
    for (int s = 0; s < g_table_state.sections_count; ++s) {
        const int start = g_table_state.sections[s].start_step;
        const int end = start + g_table_state.sections[s].num_steps;
        for (int row = start; row < end; ++row)
          for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
            const Cell& cell = g_table_state.table[row][col];
            const int slot = cell.sample_slot;
            if (slot < 0 || slot >= MAX_SAMPLE_SLOTS || seen[slot] ||
                cell.mic_pass_count <= 0) continue;
            const Sample* sample = sample_bank_get_sample(slot);
            if (!sample || !sample->loaded || sample->mic_mode != 2) continue;
            seen[slot] = true;
            std::vector<MicSubtrackSectionSelection> selections;
            std::vector<MicResizeAsset::Anchor> anchors;
            for (size_t new_index = 0; new_index < order.size(); ++new_index) {
                const int old_section = order[new_index];
                const int first = g_table_state.sections[old_section].start_step;
                const int last = first + g_table_state.sections[old_section].num_steps;
                const int new_section = (int)new_index;
                const Cell* found = nullptr;
                for (int r = first; r < last; ++r)
                  for (int c = 0; c < MAX_SEQUENCER_COLS; ++c) {
                    const Cell& candidate = g_table_state.table[r][c];
                    if (candidate.sample_slot != slot || candidate.mic_pass_count <= 0)
                        continue;
                    if (found && found->mic_start_frame != candidate.mic_start_frame)
                        return false;
                    found = &candidate;
                    anchors.push_back({new_section, c, r - first});
                }
                if (found) selections.push_back({new_section,
                    (uint64_t)found->mic_start_frame,
                    (uint32_t)g_table_state.sections[old_section].num_steps});
            }
            if (selections.empty()) retired.push_back(slot);
            else if (!table_stage_mic_asset(slot, selections, std::move(anchors),
                    reserved, staging)) return false;
        }
    }
    if (playback_get_mic_state().is_playing) playback_stop();
    sunvox_wrapper_stop();
    g_mic_section_raw = true;
    apply();
    g_mic_section_raw = false;
    table_publish_mic_assets(staging);
    for (int slot : retired) sample_bank_release_unused_mic(slot);
    if (undo_record) UndoRedoManager_record();
    return true;
}

int table_paste_section(int source_index, int target_index, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (source_index < 0 || source_index >= g_table_state.sections_count ||
        target_index < 0 || target_index >= g_table_state.sections_count) return 0;
    if (source_index == target_index) return 1;
    const int source_start = g_table_state.sections[source_index].start_step;
    const int source_steps = g_table_state.sections[source_index].num_steps;
    const int target_steps = g_table_state.sections[target_index].num_steps;
    const int fade_in_ms = g_table_state.sections[source_index].fade_in_ms;
    const int fade_out_ms = g_table_state.sections[source_index].fade_out_ms;
    const int volume_percent = g_table_state.sections[source_index].volume_percent;
    int total_steps = 0;
    for (int s = 0; s < g_table_state.sections_count; ++s)
        total_steps += g_table_state.sections[s].num_steps;
    if (source_steps <= 0 || total_steps + source_steps - target_steps > MAX_SEQUENCER_STEPS)
        return 0;
    std::vector<Cell> source_cells((size_t)source_steps * MAX_SEQUENCER_COLS);
    memcpy(source_cells.data(), &g_table_state.table[source_start][0],
        source_cells.size() * sizeof(Cell));
    auto apply = [&] {
        g_mic_resize_raw = true;
        while (g_table_state.sections[target_index].num_steps < source_steps) {
            const int at = g_table_state.sections[target_index].start_step +
                           g_table_state.sections[target_index].num_steps;
            table_insert_step(target_index, at, 0);
        }
        while (g_table_state.sections[target_index].num_steps > source_steps) {
            const int at = g_table_state.sections[target_index].start_step +
                           g_table_state.sections[target_index].num_steps - 1;
            table_delete_step(target_index, at, 0);
        }
        g_mic_resize_raw = false;
        const int destination = g_table_state.sections[target_index].start_step;
        state_write_begin();
        memcpy(&g_table_state.table[destination][0], source_cells.data(),
            source_cells.size() * sizeof(Cell));
        g_table_state.sections[target_index].fade_in_ms = fade_in_ms;
        g_table_state.sections[target_index].fade_out_ms = fade_out_ms;
        g_table_state.sections[target_index].volume_percent = volume_percent;
        table_mark_content_changed();
        state_write_end();
        sunvox_wrapper_sync_section(target_index);
    };
    bool has_subtracks = false;
    for (int s = 0; s < g_table_state.sections_count; ++s)
        has_subtracks |= table_section_has_subtracks(s);
    if (has_subtracks) {
        std::vector<int> order;
        for (int s = 0; s < g_table_state.sections_count; ++s)
            order.push_back(s == target_index ? source_index : s);
        return table_resequence_mic_sections(order, apply, undo_record) ? 1 : 0;
    }
    apply();
    if (undo_record) UndoRedoManager_record();
    return 1;
}

// Reorder section: move section from from_index to to_index
// Uses copy-paste approach to physically move data blocks
void table_reorder_section(int from_index, int to_index, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (from_index < 0 || from_index >= g_table_state.sections_count) {
        prnt_err("❌ [TABLE] Invalid from_index: %d", from_index);
        return;
    }
    if (to_index < 0 || to_index >= g_table_state.sections_count) {
        prnt_err("❌ [TABLE] Invalid to_index: %d", to_index);
        return;
    }
    if (from_index == to_index) {
        prnt("⚠️ [TABLE] Reorder no-op: from_index == to_index");
        return;
    }
    if (!g_mic_section_raw) {
        bool has_subtracks = false;
        for (int s = 0; s < g_table_state.sections_count; ++s)
            has_subtracks |= table_section_has_subtracks(s);
        if (has_subtracks) {
            std::vector<int> order;
            for (int s = 0; s < g_table_state.sections_count; ++s) order.push_back(s);
            const int moved = order[from_index];
            order.erase(order.begin() + from_index);
            order.insert(order.begin() + to_index, moved);
            if (!table_resequence_mic_sections(order,
                    [=] { table_reorder_section(from_index, to_index, 0); }, undo_record))
                prnt_err("❌ [TABLE] Sub-tracks section reorder preparation failed; project unchanged");
            return;
        }
    }

    prnt("🔄 [TABLE] Reordering section %d → %d", from_index, to_index);

    // Save section metadata and layers for the moving section
    Section moving_section = g_table_state.sections[from_index];
    Layer moving_layers[MAX_LAYERS_PER_SECTION];
    SectionLayerReverb moving_layer_reverb[MAX_LAYERS_PER_SECTION];
    SectionLayerEq moving_layer_eq[MAX_LAYERS_PER_SECTION];
    DelaySettings moving_layer_delay[MAX_LAYERS_PER_SECTION];
    uint8_t moving_layer_volume[MAX_LAYERS_PER_SECTION];
    BusDriveSettings moving_layer_drive[MAX_LAYERS_PER_SECTION];
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
        moving_layers[l] = g_table_state.layers[from_index][l];
        moving_layer_reverb[l] = g_table_state.section_layer_reverb[from_index][l];
        moving_layer_eq[l] = g_table_state.section_layer_eq[from_index][l];
        moving_layer_delay[l] = g_table_state.section_layer_delay[from_index][l];
        moving_layer_volume[l] = g_table_state.section_layer_volume[from_index][l];
        moving_layer_drive[l] = g_table_state.section_layer_drive[from_index][l];
    }

    // Allocate temporary buffer for moving section's data
    int moving_steps = moving_section.num_steps;
    Cell* temp_buffer = (Cell*)malloc(moving_steps * MAX_SEQUENCER_COLS * sizeof(Cell));
    if (!temp_buffer) {
        prnt_err("❌ [TABLE] Failed to allocate temp buffer for reorder");
        return;
    }

    // Copy moving section's data to temp buffer
    int moving_start = moving_section.start_step;
    for (int step = 0; step < moving_steps; step++) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            temp_buffer[step * MAX_SEQUENCER_COLS + col] = g_table_state.table[moving_start + step][col];
        }
    }

    Cell* rebuild_buffer = (Cell*)malloc(MAX_SEQUENCER_STEPS * MAX_SEQUENCER_COLS * sizeof(Cell));
    if (!rebuild_buffer) { free(temp_buffer); return; }
    state_write_begin();

    const uint64_t moving_id = g_table_state.section_ids[from_index];
    // Shift sections metadata and data
    if (from_index < to_index) {
        // Moving down: shift sections [from+1..to] up by one
        for (int i = from_index; i < to_index; i++) {
            g_table_state.sections[i] = g_table_state.sections[i + 1];
            g_table_state.section_ids[i] = g_table_state.section_ids[i + 1];
            for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
                g_table_state.layers[i][l] = g_table_state.layers[i + 1][l];
                g_table_state.section_layer_reverb[i][l] = g_table_state.section_layer_reverb[i + 1][l];
                g_table_state.section_layer_eq[i][l] = g_table_state.section_layer_eq[i + 1][l];
                g_table_state.section_layer_delay[i][l] = g_table_state.section_layer_delay[i + 1][l];
                g_table_state.section_layer_volume[i][l] = g_table_state.section_layer_volume[i + 1][l];
                g_table_state.section_layer_drive[i][l] = g_table_state.section_layer_drive[i + 1][l];
            }
        }
        // Place moving section at to_index
        g_table_state.sections[to_index] = moving_section;
        g_table_state.section_ids[to_index] = moving_id;
        for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
            g_table_state.layers[to_index][l] = moving_layers[l];
            g_table_state.section_layer_reverb[to_index][l] = moving_layer_reverb[l];
            g_table_state.section_layer_eq[to_index][l] = moving_layer_eq[l];
            g_table_state.section_layer_delay[to_index][l] = moving_layer_delay[l];
            g_table_state.section_layer_volume[to_index][l] = moving_layer_volume[l];
            g_table_state.section_layer_drive[to_index][l] = moving_layer_drive[l];
        }
    } else {
        // Moving up: shift sections [to..from-1] down by one
        for (int i = from_index; i > to_index; i--) {
            g_table_state.sections[i] = g_table_state.sections[i - 1];
            g_table_state.section_ids[i] = g_table_state.section_ids[i - 1];
            for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
                g_table_state.layers[i][l] = g_table_state.layers[i - 1][l];
                g_table_state.section_layer_reverb[i][l] = g_table_state.section_layer_reverb[i - 1][l];
                g_table_state.section_layer_eq[i][l] = g_table_state.section_layer_eq[i - 1][l];
                g_table_state.section_layer_delay[i][l] = g_table_state.section_layer_delay[i - 1][l];
                g_table_state.section_layer_volume[i][l] = g_table_state.section_layer_volume[i - 1][l];
                g_table_state.section_layer_drive[i][l] = g_table_state.section_layer_drive[i - 1][l];
            }
        }
        // Place moving section at to_index
        g_table_state.sections[to_index] = moving_section;
        g_table_state.section_ids[to_index] = moving_id;
        for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
            g_table_state.layers[to_index][l] = moving_layers[l];
            g_table_state.section_layer_reverb[to_index][l] = moving_layer_reverb[l];
            g_table_state.section_layer_eq[to_index][l] = moving_layer_eq[l];
            g_table_state.section_layer_delay[to_index][l] = moving_layer_delay[l];
            g_table_state.section_layer_volume[to_index][l] = moving_layer_volume[l];
            g_table_state.section_layer_drive[to_index][l] = moving_layer_drive[l];
        }
    }

    // Rebuild entire table data in new order
    int cursor = 0;
    for (int i = 0; i < g_table_state.sections_count; i++) {
        int section_steps = g_table_state.sections[i].num_steps;
        int old_start = g_table_state.sections[i].start_step; // Still points to old position
        
        // Copy from old position to rebuild buffer
        if (i == to_index) {
            // This is the moved section - copy from temp buffer
            for (int step = 0; step < section_steps; step++) {
                for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
                    rebuild_buffer[(cursor + step) * MAX_SEQUENCER_COLS + col] = 
                        temp_buffer[step * MAX_SEQUENCER_COLS + col];
                }
            }
        } else {
            // Regular section - copy from original location
            for (int step = 0; step < section_steps; step++) {
                for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
                    rebuild_buffer[(cursor + step) * MAX_SEQUENCER_COLS + col] = 
                        g_table_state.table[old_start + step][col];
                }
            }
        }
        
        cursor += section_steps;
    }

    // Recompute all section start_step values to eliminate gaps
    table_recompute_section_starts();

    // Copy rebuild buffer back to table
    for (int step = 0; step < cursor; step++) {
        for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
            g_table_state.table[step][col] = rebuild_buffer[step * MAX_SEQUENCER_COLS + col];
        }
    }

    state_write_end();
    table_mark_content_changed();

    free(temp_buffer);
    free(rebuild_buffer);

    prnt("✅ [TABLE] Reordered section %d → %d", from_index, to_index);

    // Call SunVox seamless reorder wrapper
    sunvox_wrapper_reorder_section(from_index, to_index);

    if (undo_record) {
        UndoRedoManager_record();
    }
}

// Set section metadata directly (start_step, num_steps)
void table_set_section(int index, int start_step, int num_steps, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (index < 0 || index >= MAX_SECTIONS) {
        prnt_err("❌ [TABLE] Invalid section index: %d", index);
        return;
    }
    if (num_steps <= 0 || num_steps > MAX_SEQUENCER_STEPS) {
        prnt_err("❌ [TABLE] Invalid section steps: %d", num_steps);
        return;
    }
    if (start_step < 0 || start_step >= MAX_SEQUENCER_STEPS) {
        prnt_err("❌ [TABLE] Invalid section start: %d", start_step);
        return;
    }

    state_write_begin();
    g_table_state.sections[index].start_step = start_step;
    g_table_state.sections[index].num_steps = num_steps;
    if (!g_table_state.section_ids[index]) g_table_state.section_ids[index] = ++g_next_section_id;
    // Note: Recompute may overwrite start_step, but that's intentional to ensure consistency
    table_recompute_section_starts();
    state_write_end();
    table_mark_content_changed();

    prnt("📐 [TABLE] Set section %d (start=%d, steps=%d)", index, start_step, num_steps);

    if (undo_record) {
        UndoRedoManager_record();
    }
}

// Set per-section layer length
void table_set_layer_len(int section_index, int layer_index, int len, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section_index < 0 || section_index >= MAX_SECTIONS) {
        prnt_err("❌ [TABLE] Invalid section index: %d", section_index);
        return;
    }
    if (layer_index < 0 || layer_index >= MAX_LAYERS_PER_SECTION) {
        prnt_err("❌ [TABLE] Invalid layer index: %d", layer_index);
        return;
    }
    if (len < 0 || len > MAX_SEQUENCER_COLS) {
        prnt_err("❌ [TABLE] Invalid layer len: %d", len);
        return;
    }

    state_write_begin();
    g_table_state.layers[section_index][layer_index].len = len;
    state_write_end();
    table_mark_content_changed();

    prnt("📏 [TABLE] Set layer len section=%d layer=%d len=%d", section_index, layer_index, len);

    if (undo_record) {
        UndoRedoManager_record();
    }
}

// Layer mute/solo
void table_set_layer_mute(int layer, int mute) {
    NativeStateLock state_lock(native_state_mutex());
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    const int render_lock = sunvox_wrapper_lock_state();
    state_write_begin();
    g_layer_mute[layer] = mute ? 1 : 0;
    state_write_end();
    sunvox_wrapper_unlock_state(render_lock);
}

void table_set_layer_solo(int layer, int solo) {
    NativeStateLock state_lock(native_state_mutex());
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    const int render_lock = sunvox_wrapper_lock_state();
    state_write_begin();
    g_layer_solo[layer] = solo ? 1 : 0;
    state_write_end();
    sunvox_wrapper_unlock_state(render_lock);
}

int table_get_layer_mute(int layer) {
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    return g_layer_mute[layer] ? 1 : 0;
}

int table_get_layer_solo(int layer) {
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    return g_layer_solo[layer] ? 1 : 0;
}

__attribute__((visibility("default"))) __attribute__((used))
void table_set_layer_col_mute(int layer, int col_in_layer, int mute) {
    NativeStateLock state_lock(native_state_mutex());
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    if (col_in_layer < 0 || col_in_layer >= MAX_COLS_PER_LAYER) return;
    const int render_lock = sunvox_wrapper_lock_state();
    state_write_begin();
    g_layer_col_mute[layer][col_in_layer] = mute ? 1 : 0;
    state_write_end();
    sunvox_wrapper_unlock_state(render_lock);
}

__attribute__((visibility("default"))) __attribute__((used))
int table_get_layer_col_mute(int layer, int col_in_layer) {
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    if (col_in_layer < 0 || col_in_layer >= MAX_COLS_PER_LAYER) return 0;
    return g_layer_col_mute[layer][col_in_layer] ? 1 : 0;
}

__attribute__((visibility("default"))) __attribute__((used))
void table_set_layer_col_solo(int layer, int col_in_layer, int solo) {
    NativeStateLock state_lock(native_state_mutex());
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    if (col_in_layer < 0 || col_in_layer >= MAX_COLS_PER_LAYER) return;
    const int render_lock = sunvox_wrapper_lock_state();
    state_write_begin();
    g_layer_col_solo[layer][col_in_layer] = solo ? 1 : 0;
    state_write_end();
    sunvox_wrapper_unlock_state(render_lock);
}

__attribute__((visibility("default"))) __attribute__((used))
int table_get_layer_col_solo(int layer, int col_in_layer) {
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    if (col_in_layer < 0 || col_in_layer >= MAX_COLS_PER_LAYER) return 0;
    return g_layer_col_solo[layer][col_in_layer] ? 1 : 0;
}

// Map column to layer index for a given section (uses layers[section] lengths)
int table_get_layer_for_col(int section, int col) {
    if (section < 0 || section >= g_table_state.sections_count) return -1;
    if (col < 0 || col >= MAX_SEQUENCER_COLS) return -1;

    int start = 0;
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
        int len = g_table_state.layers[section][l].len;
        if (col < start + len) return l;
        start += len;
    }
    return -1;
}

// Map absolute column to column index within its layer for a given section.
// Returns -1 if column is outside all layer ranges.
int table_get_col_in_layer(int section, int col) {
    if (section < 0 || section >= g_table_state.sections_count) return -1;
    if (col < 0 || col >= MAX_SEQUENCER_COLS) return -1;

    int start = 0;
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
        int len = g_table_state.layers[section][l].len;
        if (col < start + len) return col - start;
        start += len;
    }
    return -1;
}

void table_set_section_layer_reverb(int section, int layer, int send, int room, int damp, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= MAX_SECTIONS) return;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;

    state_write_begin();
    g_table_state.section_layer_reverb[section][layer].send = clamp_u8(send);
    g_table_state.section_layer_reverb[section][layer].room = clamp_u8(room);
    g_table_state.section_layer_reverb[section][layer].damp = clamp_u8(damp);
    state_write_end();
    table_mark_content_changed();

    if (undo_record) {
        UndoRedoManager_record();
    }
}

int table_get_section_layer_reverb_send(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 0;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    return g_table_state.section_layer_reverb[section][layer].send;
}

int table_get_section_layer_reverb_room(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 128;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 128;
    return g_table_state.section_layer_reverb[section][layer].room;
}

int table_get_section_layer_reverb_damp(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 128;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 128;
    return g_table_state.section_layer_reverb[section][layer].damp;
}

void table_set_section_layer_eq(int section, int layer, int low_db, int mid_db, int high_db, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= MAX_SECTIONS) return;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;

    state_write_begin();
    g_table_state.section_layer_eq[section][layer].low_db = clamp_eq_db(low_db);
    g_table_state.section_layer_eq[section][layer].mid_db = clamp_eq_db(mid_db);
    g_table_state.section_layer_eq[section][layer].high_db = clamp_eq_db(high_db);
    state_write_end();
    table_mark_content_changed();

    if (undo_record) {
        UndoRedoManager_record();
    }
}

void table_set_section_layer_eq_band(int section, int layer, int band, int db, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= MAX_SECTIONS) return;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    if (band < 0 || band > 2) return;

    state_write_begin();
    int8_t c = clamp_eq_db(db);
    if (band == 0) g_table_state.section_layer_eq[section][layer].low_db = c;
    else if (band == 1) g_table_state.section_layer_eq[section][layer].mid_db = c;
    else g_table_state.section_layer_eq[section][layer].high_db = c;
    state_write_end();
    table_mark_content_changed();

    if (undo_record) {
        UndoRedoManager_record();
    }
}

int table_get_section_layer_eq_band_db(int section, int layer, int band) {
    if (section < 0 || section >= MAX_SECTIONS) return 0;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    if (band < 0 || band > 2) return 0;
    if (band == 0) return g_table_state.section_layer_eq[section][layer].low_db;
    if (band == 1) return g_table_state.section_layer_eq[section][layer].mid_db;
    return g_table_state.section_layer_eq[section][layer].high_db;
}

void table_set_section_layer_delay(int section, int layer, int division, int feedback, int amount, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= MAX_SECTIONS || layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    DelaySettings next = {
        (uint8_t)(division < 0 ? 0 : division > 4 ? 4 : division),
        (uint8_t)(feedback < 0 ? 0 : feedback > 75 ? 75 : feedback),
        (uint8_t)(amount < 0 ? 0 : amount > 100 ? 100 : amount),
    };
    if (memcmp(&g_table_state.section_layer_delay[section][layer], &next, sizeof(next)) == 0) {
        if (undo_record) UndoRedoManager_record();
        return;
    }
    state_write_begin();
    g_table_state.section_layer_delay[section][layer] = next;
    state_write_end();
    table_mark_content_changed();
    if (undo_record) UndoRedoManager_record();
}

DelaySettings table_get_section_layer_delay(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS || layer < 0 || layer >= MAX_LAYERS_PER_SECTION)
        return {1, 25, 0};
    return g_table_state.section_layer_delay[section][layer];
}

void table_set_section_layer_volume(int section, int layer, int level, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= MAX_SECTIONS) return;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;

    state_write_begin();
    g_table_state.section_layer_volume[section][layer] = (uint8_t)clamp_u8(level);
    state_write_end();
    table_mark_content_changed();

    if (undo_record) {
        UndoRedoManager_record();
    }
}

int table_get_section_layer_volume(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 128;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 128;
    return (int)g_table_state.section_layer_volume[section][layer];
}

void table_set_section_layer_drive(int section, int layer, float gain_db, float distortion, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= g_table_state.sections_count || layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    state_write_begin();
    g_table_state.section_layer_drive[section][layer] = {bus_gain_db(gain_db), bus_distortion(distortion)};
    state_write_end();
    table_mark_content_changed();
    if (undo_record) UndoRedoManager_record();
}

void table_set_section_fades(int section, int fade_in_ms, int fade_out_ms, int undo_record) {
    NativeStateLock lock(native_state_mutex());
    if (section < 0 || section >= g_table_state.sections_count) return;
    auto& entry = g_table_state.sections[section];
    fade_in_ms = std::max(0, std::min(10000, fade_in_ms));
    fade_out_ms = std::max(0, std::min(10000, fade_out_ms));
    if (entry.fade_in_ms == fade_in_ms && entry.fade_out_ms == fade_out_ms) return;
    state_write_begin();
    entry.fade_in_ms = fade_in_ms;
    entry.fade_out_ms = fade_out_ms;
    state_write_end();
    table_mark_content_changed();
    if (undo_record) UndoRedoManager_record();
}

void table_set_section_volume(int section, int percent, int undo_record) {
    NativeStateLock lock(native_state_mutex());
    if (section < 0 || section >= g_table_state.sections_count) return;
    auto& entry = g_table_state.sections[section];
    percent = std::max(0, std::min(100, percent));
    if (entry.volume_percent == percent) return;
    state_write_begin();
    entry.volume_percent = percent;
    state_write_end();
    table_mark_content_changed();
    if (undo_record) UndoRedoManager_record();
}

// Return pointer to unified state for Flutter FFI access
const TableState* table_get_state_ptr(void) { return &g_table_state; }

size_t table_state_size(void) { return sizeof(TableState); }
uint32_t table_get_version(void) { return __atomic_load_n(&g_table_state.version, __ATOMIC_ACQUIRE); }

int table_read_state(TableState* destination, int wait) {
    if (!destination) return 0;
    NativeStateTryLock state_lock(native_state_mutex(), std::defer_lock);
    if (wait) state_lock.lock();
    else if (!state_lock.try_lock()) return 0;
    if (destination->table_ptr == &destination->table[0][0] &&
        destination->version == g_table_state.version &&
        destination->content_epoch == g_table_state.content_epoch) return 1;
    memcpy(destination, &g_table_state, sizeof(TableState));
    destination->table_ptr = &destination->table[0][0];
    destination->sections_ptr = &destination->sections[0];
    destination->layers_ptr = &destination->layers[0][0];
    destination->layer_drive_ptr = &destination->section_layer_drive[0][0];
    return 2;
}

bool mic_prepare_publication(MicPreparedPublication& prepared, int slot,
    int step, int column, const char* path, const char* id, const Cell& target,
    const Cell* original_column, const bool* erase, int original_rows, bool play_once) {
    NativeStateLock state_lock(native_state_mutex());
    const Cell* current = table_get_cell(step, column);
    const int section = table_get_section_at_step(step);
    if (!current || section < 0 || !original_column || !erase ||
        original_rows < 0 || original_rows > MAX_SEQUENCER_STEPS ||
        memcmp(current, &target, sizeof(Cell)) != 0) return false;
    const int start = table_get_section_start_step(section);
    const int rows = table_get_section_step_count(section);
    if (rows <= 0 || start < 0 || start + rows > MAX_SEQUENCER_STEPS) return false;
    for (int row = 0; row < original_rows; ++row) {
        if (!erase[row]) continue;
        if (row < start || row >= start + rows ||
            memcmp(table_get_cell(row, column), &original_column[row], sizeof(Cell)) != 0) return false;
    }
    prepared.section = section; prepared.start = start; prepared.rows = rows;
    prepared.cols = MAX_SEQUENCER_COLS; prepared.column = column;
    prepared.destination = step; prepared.slot = slot;
    prepared.engine_generation = sunvox_wrapper_get_generation();
    if (sample_bank_prepare_mic_metadata(slot, path, id, &prepared.sample) != 0) return false;
    prepared.original.resize(rows * MAX_SEQUENCER_COLS);
    memcpy(prepared.original.data(), &g_table_state.table[start][0], prepared.original.size() * sizeof(Cell));
    prepared.replacement = prepared.original;
    prepared.edits.clear();
    prepared.dependencies.clear();
    for (int row = start; row < start + rows; ++row) {
        if (row != step && (row >= original_rows || !erase[row])) continue;
        Cell replacement;
        table_set_cell_defaults(&replacement);
        if (row == step) {
            replacement.sample_slot = slot;
            replacement.play_once = play_once;
            if (prepared.sample.mic_mode == 2) {
                replacement.mic_pass_count = prepared.sample.mic_pass_count;
                replacement.mic_section_frames = prepared.sample.mic_total_frames;
            }
        }
        prepared.replacement[(row - start) * MAX_SEQUENCER_COLS + column] = replacement;
        prepared.edits.push_back({row, replacement});
    }
    return sunvox_wrapper_prepare_mic_pattern(prepared);
}

bool mic_prepare_subtrack_anchor(MicPreparedPublication& prepared,
    int start_frame, int pass_count, int section_frames) {
    NativeStateLock state_lock(native_state_mutex());
    if (prepared.sample.mic_mode != 2 || start_frame < 0 || pass_count <= 0 ||
        section_frames <= 0 || start_frame > prepared.sample.mic_total_frames - section_frames ||
        prepared.destination < prepared.start ||
        prepared.destination >= prepared.start + prepared.rows) return false;
    Cell& anchor = prepared.replacement[
        (prepared.destination - prepared.start) * MAX_SEQUENCER_COLS + prepared.column];
    anchor.mic_start_frame = start_frame;
    anchor.mic_pass_count = pass_count;
    anchor.mic_section_frames = section_frames;
    for (auto& edit : prepared.edits)
        if (edit.row == prepared.destination) edit.value = anchor;
    return sunvox_wrapper_prepare_mic_pattern(prepared);
}

int mic_commit_publication(const MicPreparedPublication& prepared,
    const std::atomic<uint32_t>& generation, uint32_t expected_generation) {
    NativeAudioEditLock edit;
    if (!edit) return 0;
    if (g_edit_txn_depth != 0) return 0;
    if (generation.load(std::memory_order_acquire) != expected_generation ||
        prepared.engine_generation != sunvox_wrapper_get_generation() ||
        prepared.section < 0 || prepared.section >= g_table_state.sections_count ||
        table_get_section_start_step(prepared.section) != prepared.start ||
        table_get_section_step_count(prepared.section) != prepared.rows ||
        prepared.original.size() != (size_t)prepared.rows * MAX_SEQUENCER_COLS ||
        memcmp(&g_table_state.table[prepared.start][0], prepared.original.data(),
            prepared.original.size() * sizeof(Cell)) != 0 ||
        !sample_bank_can_publish_mic(prepared.slot, &prepared.sample, prepared.engine_generation)) return -1;
    for (const auto& dependency : prepared.dependencies) {
        const Sample* current = sample_bank_get_sample(dependency.slot);
        if (!current || memcmp(current, &dependency.sample, sizeof(Sample)) != 0) return -1;
    }
    void* pattern = sunvox_wrapper_validate_mic_pattern(prepared);
    if (!pattern) return -1;
    // All validation precedes mutation. Render exclusion is already acquired,
    // and these nested version writes use only the recursive, owned lock.
    state_write_begin();
    sample_bank_publish_prepared_mic(prepared.slot, &prepared.sample);
    for (const auto& replacement : prepared.edits)
        g_table_state.table[replacement.row][prepared.column] = replacement.value;
    memcpy(pattern, prepared.events.data(), prepared.events.size() * sizeof(MicPatternEvent));
    sunvox_wrapper_finish_mic_preview(prepared);
    table_mark_content_changed();
    state_write_end();
    return 1;
}

int mic_commit_song_publication(const std::vector<MicPreparedPublication>& batch,
    const std::atomic<uint32_t>& generation, uint32_t expected_generation) {
    NativeAudioEditLock edit;
    if (!edit || g_edit_txn_depth != 0) return 0;
    if (batch.empty() || generation.load(std::memory_order_acquire) != expected_generation)
        return -1;
    const auto& first = batch.front();
    if (first.engine_generation != sunvox_wrapper_get_generation() ||
        !sample_bank_can_publish_mic(first.slot, &first.sample,
            first.engine_generation)) return -1;
    int last_section = -1;
    for (const auto& prepared : batch) {
        if (prepared.slot != first.slot || prepared.engine_generation != first.engine_generation ||
            memcmp(&prepared.sample, &first.sample, sizeof(Sample)) != 0 ||
            prepared.section <= last_section || prepared.section >= g_table_state.sections_count ||
            table_get_section_start_step(prepared.section) != prepared.start ||
            table_get_section_step_count(prepared.section) != prepared.rows ||
            prepared.original.size() != (size_t)prepared.rows * MAX_SEQUENCER_COLS ||
            memcmp(&g_table_state.table[prepared.start][0], prepared.original.data(),
                prepared.original.size() * sizeof(Cell)) != 0 ||
            !sunvox_wrapper_validate_mic_pattern(prepared)) return -1;
        for (const auto& dependency : prepared.dependencies) {
            const Sample* current = sample_bank_get_sample(dependency.slot);
            if (!current || memcmp(current, &dependency.sample, sizeof(Sample)) != 0)
                return -1;
        }
        last_section = prepared.section;
    }
    state_write_begin();
    sample_bank_publish_prepared_mic(first.slot, &first.sample);
    for (const auto& prepared : batch) {
        for (const auto& replacement : prepared.edits)
            g_table_state.table[replacement.row][prepared.column] = replacement.value;
        void* pattern = sunvox_wrapper_validate_mic_pattern(prepared);
        memcpy(pattern, prepared.events.data(), prepared.events.size() * sizeof(MicPatternEvent));
        sunvox_wrapper_finish_mic_preview(prepared);
    }
    table_mark_content_changed();
    state_write_end();
    return 1;
}

// Exposes the dirty marker to Dart side for optional polling-based checks.
uint32_t table_get_content_epoch(void) { return g_table_state.content_epoch; }

// Expose live state for read
const TableState* table_state_get_ptr(void) { return &g_table_state; }

// Disable automatic SunVox sync (for bulk operations like import/undo/redo)
void table_disable_sunvox_sync(void) {
    NativeStateLock state_lock(native_state_mutex());
    g_disable_sunvox_sync = 1;
    prnt("🔇 [TABLE] Disabled automatic SunVox sync");
}

// Re-enable automatic SunVox sync
void table_enable_sunvox_sync(void) {
    NativeStateLock state_lock(native_state_mutex());
    g_disable_sunvox_sync = 0;
    prnt("🔊 [TABLE] Enabled automatic SunVox sync");
}

void table_begin_edit_transaction(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_edit_txn_depth == 0) {
        table_txn_reset_touched_sections();
    }
    g_edit_txn_depth++;
}

void table_mark_step_touched(int step) {
    NativeStateLock state_lock(native_state_mutex());
    table_txn_mark_step_touched_internal(step);
}

void table_end_edit_transaction(int record_undo) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_edit_txn_depth <= 0) return;
    g_edit_txn_depth--;
    if (g_edit_txn_depth > 0) return;

    // Flush one section-level sync per touched section.
    if (sunvox_wrapper_is_initialized() && !g_disable_sunvox_sync) {
        for (int section = 0; section < g_table_state.sections_count; section++) {
            if (!g_edit_txn_touched_sections[section]) continue;
            sunvox_wrapper_sync_section(section);
        }
    }

    if (record_undo) {
        UndoRedoManager_record();
    }
    table_txn_reset_touched_sections();
}

// Apply a native snapshot used by Undo/Redo
void table_apply_state(const TableState* snap) {
    NativeStateLock state_lock(native_state_mutex());
    state_write_begin();

    // Copy full state
    g_table_state.sections_count = snap->sections_count;
    if (g_table_state.sections_count < 0) g_table_state.sections_count = 0;
    if (g_table_state.sections_count > MAX_SECTIONS) g_table_state.sections_count = MAX_SECTIONS;
    // table
    for (int r = 0; r < MAX_SEQUENCER_STEPS; r++) {
        for (int c = 0; c < MAX_SEQUENCER_COLS; c++) {
            g_table_state.table[r][c] = snap->table[r][c];
        }
    }
    // sections
    for (int i = 0; i < MAX_SECTIONS; i++) {
        g_table_state.sections[i] = snap->sections[i];
        g_table_state.section_ids[i] = snap->section_ids[i];
    }
    // layers
    for (int s = 0; s < MAX_SECTIONS; s++) {
        for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
            g_table_state.layers[s][l] = snap->layers[s][l];
            g_table_state.section_layer_reverb[s][l] = snap->section_layer_reverb[s][l];
            g_table_state.section_layer_eq[s][l] = snap->section_layer_eq[s][l];
            g_table_state.section_layer_delay[s][l] = snap->section_layer_delay[s][l];
            g_table_state.section_layer_volume[s][l] = snap->section_layer_volume[s][l];
            g_table_state.section_layer_drive[s][l] = {bus_gain_db(snap->section_layer_drive[s][l].gain_db), bus_distortion(snap->section_layer_drive[s][l].distortion)};
        }
    }

    state_write_end();
    table_mark_content_changed();
}
