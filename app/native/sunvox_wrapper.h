#ifndef SUNVOX_WRAPPER_H
#define SUNVOX_WRAPPER_H

// Simple wrapper around SunVox library for our playback engine
// Maps our table-based sequencer to SunVox patterns and modules

#include <stdint.h>
#include "table.h"

#ifdef __cplusplus
extern "C" {
#endif

// Initialize SunVox engine (called from playback_init)
// Returns 0 on success, negative on error
int sunvox_wrapper_init(void);

// Cleanup SunVox engine (called from playback_cleanup)
void sunvox_wrapper_cleanup(void);
// Changes whenever the engine is initialized/closed. Resident sampler audio
// belongs to this generation; logical bank membership has a separate lifetime.
uint32_t sunvox_wrapper_get_generation(void);
// Protect short canonical mutations read by engine hooks. The control/worker
// caller already holds native_state_mutex(). Return 1 if locked, 0 if offline.
int sunvox_wrapper_lock_state(void);
void sunvox_wrapper_unlock_state(int locked);
// Same contract, but returns -1 on contention; audio must defer rather than wait.
int sunvox_wrapper_try_lock_state(void);

// Load a sample into a SunVox sampler module
// sample_slot: 0..MAX_SAMPLE_SLOTS-1
// file_path: path to audio file
// Returns 0 on success, negative on error
int sunvox_wrapper_load_sample(int sample_slot, const char* file_path);
// Worker-only: destination must have no cell references or live voices.
int sunvox_wrapper_load_unused_sample(int sample_slot, const char* file_path);
// Configure an already loaded, unreferenced mic Sampler before publication.
int sunvox_wrapper_configure_mic_sample_loop(int sample_slot, int total_frames, int enabled);

// Unload a sample from a SunVox sampler module
void sunvox_wrapper_unload_sample(int sample_slot);
void sunvox_wrapper_retire_unused_sample(int sample_slot);
int sunvox_wrapper_sample_is_idle(int sample_slot);
// Nonblocking UI snapshots: >=0 source frame, -1 inactive, -2 busy.
__attribute__((visibility("default"))) __attribute__((used))
int sunvox_wrapper_cell_source_frame(int step, int col);
__attribute__((visibility("default"))) __attribute__((used))
int sunvox_wrapper_slot_source_frame(int slot);
// Caller owns native state/render exclusion; source[] is a full permutation.
void sunvox_wrapper_remap_sample_resources(const int* source);

// Create a pattern for a section
// Returns 0 on success, negative on error
int sunvox_wrapper_create_section_pattern(int section_index, int section_length);

// Remove a pattern for a section
void sunvox_wrapper_remove_section_pattern(int section_index);

// Reset ALL SunVox patterns (used before import to ensure clean state)
__attribute__((visibility("default"))) __attribute__((used))
void sunvox_wrapper_reset_all_patterns(void);

// Sync entire section to its SunVox patter
__attribute__((visibility("default"))) __attribute__((used))
void sunvox_wrapper_sync_section(int section_index);

// Sync single cell to SunVox pattern
// Called when a single cell changes
void sunvox_wrapper_sync_cell(int step, int col);
int sunvox_wrapper_section_for_pattern(int pattern);
void sunvox_wrapper_note_pass_boundary(int pattern, int next_pattern, int next_repeat);
__attribute__((visibility("default"))) __attribute__((used))
uint32_t sunvox_wrapper_get_loop_mode_pass(void);
__attribute__((visibility("default"))) __attribute__((used))
int sunvox_wrapper_get_subtrack_lap(int section);
void sunvox_wrapper_reset_subtrack_playback(int section, int col);
// Section navigation in the current mode. Caller retains render exclusion through
// its prefix/effects update; nested locks are recursive. Audio is already prepared.
int sunvox_wrapper_seek_section(int section, int trigger_first_row);
int sunvox_wrapper_section_seek_pending(void);

// Set playback mode (updates timeline accordingly)
// current_loop: which loop to use in loop mode (0 = first loop, 1 = second, etc.)
void sunvox_wrapper_set_playback_mode(int song_mode, int current_section, int current_loop);
void sunvox_wrapper_set_section_loop_count(int section, int loops);

// Update the timeline/playback order of sections (uses internally stored mode)
void sunvox_wrapper_update_timeline(void);

// Seamless timeline update for pattern size changes (add/remove steps)
// This updates pattern X positions WITHOUT stopping playback
// section_index: which section was resized (for loop mode refresh)
__attribute__((visibility("default"))) __attribute__((used))
void sunvox_wrapper_update_timeline_seamless(int section_index);

// Seamless section reordering (called after table_reorder_section)
// Updates timeline and preserves playback position
__attribute__((visibility("default"))) __attribute__((used))
void sunvox_wrapper_reorder_section(int from_index, int to_index);

// Start playback
// Returns 0 on success, negative on error
int sunvox_wrapper_play(void);

// Stop playback
void sunvox_wrapper_stop(void);

// Set BPM
void sunvox_wrapper_set_bpm(int bpm);

// Set playback region (loop range)
// start: inclusive start step
// end: exclusive end step
void sunvox_wrapper_set_region(int start, int end);

// Get current playback line/step
// Returns current line number or -1 if not playing
int sunvox_wrapper_get_current_line(void);

// Get pattern X position for a section (for calculating local position in loop mode)
// Returns X position in timeline or 0 if pattern doesn't exist
int sunvox_wrapper_get_section_pattern_x(int section_index);

// Trigger notes at a specific step (used when starting playback mid-song)
// This manually triggers all notes at the given step
void sunvox_wrapper_trigger_step(int step);

// Render audio frames (called from audio callback)
// buf: output buffer (stereo float32 interleaved)
// frames: number of frames to render
// Returns 1 if audio rendered, 0 if silence
int sunvox_wrapper_render(float* buf, int frames);

// Check if SunVox is initialized
int sunvox_wrapper_is_initialized(void);

// Master bus reverb wet (0..1). No-op if engine not ready.
void sunvox_wrapper_set_master_reverb(float wet01);

// Apply the layer controls from the table during a control-side edit or seek.
// Reverb is shared, so only the section's send level is applied.
void sunvox_wrapper_apply_section_layer_reverb(int section_index);
void sunvox_wrapper_apply_section_layer_delay(int section_index);
void sunvox_wrapper_set_master_delay(DelaySettings settings);
void sunvox_wrapper_apply_section_layer_eq(int section_index);
void sunvox_wrapper_apply_section_layer_volume(int section_index);
void sunvox_wrapper_apply_section_mixer(int section);
// Caller holds render exclusion. A running Song uses the actual render cursor.
int sunvox_wrapper_mixer_section(int selected_section);

// Playback bridge (Dart FFI): per-section layer output volume (0.0..1.0). Implemented in playback_sunvox.mm.
__attribute__((visibility("default"))) __attribute__((used))
void playback_set_section_layer_volume(int section, int layer, float volume01);

__attribute__((visibility("default"))) __attribute__((used))
float playback_get_section_layer_volume(int section, int layer);

// Master 3-band EQ: band 0=Low, 1=Mid, 2=High; gain 0..512 (256 = unity).
void sunvox_wrapper_set_master_eq_band(int band, int gain_0_512);

// Tail gain at the end of master chain (0..1), after all FX and EQ.
// Used for click-free transport stop fades.
void sunvox_wrapper_set_final_output_gain(float gain01);
void sunvox_wrapper_set_master_drive(float gain_db, float distortion);
void sunvox_wrapper_apply_section_layer_drive(int section);

// Debug: Dump all pattern information
void sunvox_wrapper_debug_dump_patterns(const char* context);

int sunvox_wrapper_get_pattern_current_loop(int section_index);

// Live preview (SunVox-based)
// Play/stop preview for a sample slot or specific cell without altering patterns
int sunvox_preview_slot(int slot, float pitch, float volume);
int sunvox_preview_cell(int step, int column, float pitch, float volume, float pan);
void sunvox_preview_flush_pending_cell(void);
void sunvox_preview_stop(void);
void sunvox_preview_stop_cell(int step, int col);
void sunvox_preview_stop_slot(int slot);

// NOTE: Microphone Input module functions removed - mic recording now bypasses SunVox entirely
// Mic audio is captured directly to WAV file without going through SunVox
// See docs/features/microphone_dual_output_architecture.md for archived approach

// Wrapper for SunVox sv_get_module_scope2 (for waveform visualization)
// Get audio scope data from a specific module
// Returns: number of samples returned
__attribute__((visibility("default"))) __attribute__((used))
uint32_t sunvox_wrapper_get_module_scope2(int slot, int mod_num, int channel, int16_t* dest_buf, uint32_t samples_to_read);

// Set pattern event with sample offset (for precise positioning)
// Uses SunVox 09xx (coarse) and 07xx (fine) offset effects for sub-step precision
// Note: sample_slot parameter (not module ID) - looks up module internally
__attribute__((visibility("default"))) __attribute__((used))
void sunvox_wrapper_set_pattern_event_with_offset(
    int pat_id, int track, int line, int note, int velocity, 
    int sample_slot, int offset_frames
);

#ifdef __cplusplus
}
#endif

#endif // SUNVOX_WRAPPER_H


