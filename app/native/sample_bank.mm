#include "sample_bank.h"
#include "sunvox_wrapper.h"  // For SunVox integration
#include "table.h"
#include "playback.h"
#include "native_state_guard.h"
#include "prepared_sample_restore.h"
#include <memory>
#include <new>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

// Platform-specific logging
#ifdef __APPLE__
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "SAMPLE_BANK"
#elif defined(__ANDROID__)
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "SAMPLE_BANK"
#else
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "SAMPLE_BANK"
#endif

// Only include miniaudio as a header here (implementation lives elsewhere)
#include "miniaudio/miniaudio.h"
#include "undo_redo.h"
#include <unistd.h>

double sample_bank_get_duration_seconds(int slot) {
    NativeStateLock state_lock(native_state_mutex());
    ma_decoder* decoder = sample_bank_get_decoder(slot);
    ma_uint64 frames = 0;
    if (!decoder || !decoder->outputSampleRate ||
        ma_decoder_get_length_in_pcm_frames(decoder, &frames) != MA_SUCCESS) return 0;
    const Sample* sample = sample_bank_get_sample(slot);
    const ma_uint64 offset = sample && sample->offset_frames > 0 ? sample->offset_frames : 0;
    return frames > offset ? (double)(frames - offset) / decoder->outputSampleRate : 0;
}

// Unified state (authoritative) and decoders
static SampleBankState g_sample_bank_state;   // single source of truth
static std::unique_ptr<ma_decoder> g_sample_decoders[MAX_SAMPLE_SLOTS];
// During snapshot-apply we suppress expensive rescan/sync in setters.
static int g_sample_bank_apply_mode = 0;
// Physical resources outlive logical bank membership, just as SunVox retains
// sampler PCM after a logical unload. One entry per existing slot bounds this
// cache; replacement and project teardown release the decoder.
struct ResidentSample {
    bool decoder_ready = false;
    uint32_t engine_generation = 0;
    char path[SAMPLE_MAX_PATH]{};
    char id[SAMPLE_MAX_ID]{};
};
static ResidentSample g_resident_samples[MAX_SAMPLE_SLOTS];

static void release_resident_decoder(int slot) {
    auto& resident = g_resident_samples[slot];
    if (resident.decoder_ready) ma_decoder_uninit(g_sample_decoders[slot].get());
    g_sample_decoders[slot].reset();
    resident = {};
}

static bool resident_matches(int slot, const char* path, const char* id) {
    const auto& resident = g_resident_samples[slot];
    return resident.decoder_ready && strcmp(resident.path, path) == 0 &&
        strcmp(resident.id, id) == 0;
}

// Accessed only while native_state_mutex() serializes writers.
static unsigned g_write_depth = 0;
static int g_render_write_lock = 0;
static inline void state_write_begin() {
    if (g_write_depth++ != 0) return;
    g_render_write_lock = sunvox_wrapper_lock_state();
    __atomic_add_fetch(&g_sample_bank_state.version, 1, __ATOMIC_ACQ_REL);
}
static inline void state_write_end() {
    if (--g_write_depth != 0) return;
    __atomic_add_fetch(&g_sample_bank_state.version, 1, __ATOMIC_RELEASE);
    sunvox_wrapper_unlock_state(g_render_write_lock);
}
static inline void state_recompute_prefix() {
    g_sample_bank_state.max_slots = MAX_SAMPLE_SLOTS;
    g_sample_bank_state.samples_ptr = &g_sample_bank_state.samples[0];
    int loadedCount = 0;
    for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
        if (g_sample_bank_state.samples[i].loaded) loadedCount++;
    }
    g_sample_bank_state.loaded_count = loadedCount;
}

static void mic_display_name(const char* id, char* output, size_t capacity) {
    static const char prefix[] = "project_mic_rec_";
    if (id && strncmp(id, prefix, sizeof(prefix) - 1) == 0) {
        const char* number = id + sizeof(prefix) - 1;
        char* end = nullptr;
        const long index = strtol(number, &end, 10);
        if (end != number && *end == '\0' && index >= 0) {
            snprintf(output, capacity, "mic_rec_%ld", index);
            return;
        }
    }
    snprintf(output, capacity, "Mic take");
}

#ifdef __cplusplus
extern "C" {
#endif

void sample_bank_init(void) {
    NativeStateLock state_lock(native_state_mutex());
    sample_bank_cleanup();
    state_write_begin();
    
    for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
        g_sample_bank_state.samples[i].loaded = 0;
        g_sample_bank_state.samples[i].settings.volume = 1.0f;
        g_sample_bank_state.samples[i].settings.pitch = 1.0f;
        g_sample_bank_state.samples[i].is_processing = 0;
        g_sample_bank_state.samples[i].file_path[0] = '\0';
        g_sample_bank_state.samples[i].display_name[0] = '\0';
        g_sample_bank_state.samples[i].sample_id[0] = '\0';
        g_sample_bank_state.samples[i].offset_frames = 0;
        g_sample_bank_state.samples[i].mic_mode = -1;
        g_sample_bank_state.samples[i].mic_pass_count = 0;
        g_sample_bank_state.samples[i].mic_period_frames = 0;
        g_sample_bank_state.samples[i].mic_total_frames = 0;
        g_sample_bank_state.samples[i].mic_source_path[0] = '\0';
    }
    prnt("✅ [SAMPLE_BANK] Initialized with %d slots", MAX_SAMPLE_SLOTS);

    // Initialize FFI-visible prefix
    state_recompute_prefix();
    state_write_end();
    // Do not seed undo/redo baseline here; a single baseline is recorded after all modules init
}

int sample_bank_prepare_mic_decoder(int slot, const char* path) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS - 1 || !path ||
        strlen(path) >= SAMPLE_MAX_PATH || g_sample_bank_state.samples[slot].loaded) return -1;
    release_resident_decoder(slot);
    g_sample_decoders[slot].reset(new (std::nothrow) ma_decoder{});
    if (!g_sample_decoders[slot]) return -1;
    if (ma_decoder_init_file(path, NULL, g_sample_decoders[slot].get()) != MA_SUCCESS) return -1;
    auto& resident = g_resident_samples[slot];
    resident.decoder_ready = true;
    snprintf(resident.path, sizeof(resident.path), "%s", path);
    // The worker has successfully loaded all samplers before preparing this decoder.
    resident.engine_generation = sunvox_wrapper_get_generation();
    return 0;
}

void sample_bank_invalidate_resident_sampler(int slot) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot >= 0 && slot < MAX_SAMPLE_SLOTS)
        g_resident_samples[slot].engine_generation = 0;
}

void sample_bank_publish_mic(int slot, const char* path, const char* id) {
    NativeStateLock state_lock(native_state_mutex());
    state_write_begin();
    Sample* sample = &g_sample_bank_state.samples[slot];
    snprintf(sample->file_path, sizeof(sample->file_path), "%s", path);
    snprintf(sample->sample_id, sizeof(sample->sample_id), "%s", id);
    mic_display_name(id, sample->display_name, sizeof(sample->display_name));
    sample->settings.volume = 1.f; sample->settings.pitch = 1.f;
    sample->offset_frames = 0; sample->is_processing = 0; sample->loaded = 1;
    sample->mic_mode = 0; sample->mic_pass_count = 1;
    sample->mic_period_frames = 0; sample->mic_source_path[0] = '\0';
    sample->mic_total_frames = 0;
    snprintf(g_resident_samples[slot].id, SAMPLE_MAX_ID, "%s", id);
    state_recompute_prefix();
    state_write_end();
}

int sample_bank_prepare_mic_metadata(int slot, const char* path, const char* id, Sample* output) {
    NativeStateLock state_lock(native_state_mutex());
    if (!output || !path || !id || slot < 0 || slot >= MAX_SAMPLE_SLOTS - 1 ||
        strlen(path) >= SAMPLE_MAX_PATH || strlen(id) >= SAMPLE_MAX_ID ||
        g_sample_bank_state.samples[slot].loaded ||
        !g_resident_samples[slot].decoder_ready ||
        strcmp(g_resident_samples[slot].path, path) != 0) return -1;
    *output = {};
    output->loaded = 1;
    output->mic_mode = 0;
    output->mic_pass_count = 1;
    output->settings = {1.f, 1.f};
    snprintf(output->file_path, SAMPLE_MAX_PATH, "%s", path);
    snprintf(output->sample_id, SAMPLE_MAX_ID, "%s", id);
    mic_display_name(id, output->display_name, SAMPLE_MAX_NAME);
    return 0;
}

int sample_bank_can_publish_mic(int slot, const Sample* sample, unsigned int engine_generation) {
    return sample && slot >= 0 && slot < MAX_SAMPLE_SLOTS - 1 &&
        !g_sample_bank_state.samples[slot].loaded &&
        g_resident_samples[slot].decoder_ready &&
        g_resident_samples[slot].engine_generation == engine_generation &&
        strcmp(g_resident_samples[slot].path, sample->file_path) == 0;
}

void sample_bank_publish_prepared_mic(int slot, const Sample* sample) {
    // The caller already owns native state and the render guard and validated
    // the reservation. No formatters, allocation or decoder work on audio.
    state_write_begin();
    g_sample_bank_state.samples[slot] = *sample;
    memcpy(g_resident_samples[slot].id, sample->sample_id, SAMPLE_MAX_ID);
    state_recompute_prefix();
    state_write_end();
}

void sample_bank_cleanup(void) {
    NativeStateLock state_lock(native_state_mutex());
    for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
        if (g_sample_bank_state.samples[i].loaded) {
            const int apply_mode = g_sample_bank_apply_mode;
            g_sample_bank_apply_mode = 1;
            sample_bank_unload(i);
            g_sample_bank_apply_mode = apply_mode;
        }
        release_resident_decoder(i);
    }
    prnt("🧹 [SAMPLE_BANK] Cleanup complete");
}

static void sample_bank_unload_impl(int slot, bool record_undo);

static int sample_bank_load_impl(int slot, const char* file_path, const char* id, bool record_undo) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [SAMPLE_BANK] Invalid slot: %d", slot);
        return -1;
    }

    if (!file_path || strlen(file_path) >= SAMPLE_MAX_PATH || strlen(id) >= SAMPLE_MAX_ID) {
        prnt_err("❌ [SAMPLE_BANK] Null file path for slot %d", slot);
        return -1;
    }

    prnt_debug("📂 [SAMPLE_BANK] Loading sample into slot %d: %s", slot, file_path);

    const Sample previous = g_sample_bank_state.samples[slot];
    const bool retain_mic = previous.loaded && previous.mic_mode >= 0 &&
        strcmp(previous.file_path, file_path) == 0 &&
        strcmp(previous.sample_id, id) == 0;

    // A reused slot must match the actual resident asset, not just be occupied.
    if (g_sample_bank_state.samples[slot].loaded && !resident_matches(slot, file_path, id)) {
        sample_bank_unload_impl(slot, false);
    }

    if (!resident_matches(slot, file_path, id)) {
        release_resident_decoder(slot);
        g_sample_decoders[slot].reset(new (std::nothrow) ma_decoder{});
        if (!g_sample_decoders[slot]) return -1;
        const ma_result result = ma_decoder_init_file(file_path, NULL, g_sample_decoders[slot].get());
        if (result != MA_SUCCESS) {
            prnt_err("❌ [SAMPLE_BANK] Failed to initialize decoder for %s: %d", file_path, result);
            return -1;
        }
        auto& resident = g_resident_samples[slot];
        resident.decoder_ready = true;
        snprintf(resident.path, sizeof(resident.path), "%s", file_path);
        snprintf(resident.id, sizeof(resident.id), "%s", id);
    }
    auto& resident = g_resident_samples[slot];
    const uint32_t engine_generation = sunvox_wrapper_get_generation();
    if (sunvox_wrapper_is_initialized() && resident.engine_generation != engine_generation) {
        if (sunvox_wrapper_load_sample(slot, file_path) != 0) return -1;
        if (retain_mic && previous.mic_mode == 2 &&
            sunvox_wrapper_configure_mic_sample_loop(slot, previous.mic_total_frames,
                !playback_get_mic_state().song_mode) != 0) return -1;
        resident.engine_generation = engine_generation;
    }

    state_write_begin();
    // Store the file path and extract display name
    strncpy(g_sample_bank_state.samples[slot].file_path, file_path, SAMPLE_MAX_PATH - 1);
    g_sample_bank_state.samples[slot].file_path[SAMPLE_MAX_PATH - 1] = '\0';

    const char* filename = strrchr(file_path, '/');
    filename = filename ? filename + 1 : file_path;
    strncpy(g_sample_bank_state.samples[slot].display_name, filename, SAMPLE_MAX_NAME - 1);
    g_sample_bank_state.samples[slot].display_name[SAMPLE_MAX_NAME - 1] = '\0';

    // Update state
    g_sample_bank_state.samples[slot].loaded = 1;
    g_sample_bank_state.samples[slot].settings.volume = 1.0f;
    g_sample_bank_state.samples[slot].settings.pitch = 1.0f;
    g_sample_bank_state.samples[slot].is_processing = 0;
    g_sample_bank_state.samples[slot].offset_frames = 0;
    g_sample_bank_state.samples[slot].mic_mode = -1;
    g_sample_bank_state.samples[slot].mic_pass_count = 0;
    g_sample_bank_state.samples[slot].mic_period_frames = 0;
    g_sample_bank_state.samples[slot].mic_total_frames = 0;
    g_sample_bank_state.samples[slot].mic_source_path[0] = '\0';
    if (retain_mic) {
        Sample& sample = g_sample_bank_state.samples[slot];
        sample.mic_mode = previous.mic_mode;
        sample.mic_pass_count = previous.mic_pass_count;
        sample.mic_period_frames = previous.mic_period_frames;
        sample.mic_total_frames = previous.mic_total_frames;
        memcpy(sample.mic_source_path, previous.mic_source_path, SAMPLE_MAX_PATH);
        memcpy(sample.display_name, previous.display_name, SAMPLE_MAX_NAME);
    }
    snprintf(g_sample_bank_state.samples[slot].sample_id, SAMPLE_MAX_ID, "%s", id);

    prnt("✅ [SAMPLE_BANK] Sample loaded in slot %d: %s", slot, file_path);

    // Update FFI-visible prefix
    state_recompute_prefix();
    state_write_end();
    if (record_undo && !g_sample_bank_apply_mode) {
        UndoRedoManager_record();
    }
    return 0;
}

int sample_bank_load(int slot, const char* file_path) {
    return sample_bank_load_impl(slot, file_path, "", true);
}

int sample_bank_load_with_id(int slot, const char* file_path, const char* sample_id) {
    // Record only after the identity is part of the authoritative state.
    return sample_bank_load_impl(slot, file_path, sample_id ? sample_id : "", true);
}

static void sample_bank_unload_impl(int slot, bool record_undo) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [SAMPLE_BANK] Invalid slot: %d", slot);
        return;
    }

    if (!g_sample_bank_state.samples[slot].loaded) {
        return; // Already unloaded
    }

    prnt_debug("🗑️ [SAMPLE_BANK] Unloading sample from slot %d", slot);

    // Unload from SunVox sampler module
    if (sunvox_wrapper_is_initialized()) {
        sunvox_wrapper_unload_sample(slot);
    }

    // Keep matching physical audio/decoder resident for redo. They are released
    // on replacement/cleanup, and no longer visible through logical getters.

    // Clear the authoritative metadata under its seqlock.
    state_write_begin();
    g_sample_bank_state.samples[slot].loaded = 0;
    g_sample_bank_state.samples[slot].settings.volume = 1.0f;
    g_sample_bank_state.samples[slot].settings.pitch = 1.0f;
    g_sample_bank_state.samples[slot].is_processing = 0;
    g_sample_bank_state.samples[slot].file_path[0] = '\0';
    g_sample_bank_state.samples[slot].display_name[0] = '\0';
    g_sample_bank_state.samples[slot].sample_id[0] = '\0';
    g_sample_bank_state.samples[slot].offset_frames = 0;
    g_sample_bank_state.samples[slot].mic_mode = -1;
    g_sample_bank_state.samples[slot].mic_pass_count = 0;
    g_sample_bank_state.samples[slot].mic_period_frames = 0;
    g_sample_bank_state.samples[slot].mic_total_frames = 0;
    g_sample_bank_state.samples[slot].mic_source_path[0] = '\0';

    prnt("✅ [SAMPLE_BANK] Sample unloaded from slot %d", slot);

    // Update FFI-visible prefix
    state_recompute_prefix();
    state_write_end();
    if (record_undo && !g_sample_bank_apply_mode) {
        UndoRedoManager_record();
    }
}

void sample_bank_unload(int slot) { sample_bank_unload_impl(slot, true); }

int sample_bank_release_unused_mic(int slot) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS - 1) return -1;
    const Sample* sample = &g_sample_bank_state.samples[slot];
    const bool project_mic = strncmp(sample->sample_id, "project_mic_", 12) == 0;
    const bool legacy_mic = strstr(sample->file_path, "/Microphone/") != nullptr;
    const bool subtrack_asset = sample->mic_mode == 2 && sample->mic_source_path[0];
    if (!sample->loaded || sample->is_processing ||
        (!project_mic && !legacy_mic && !subtrack_asset) ||
        access(sample->file_path, R_OK) != 0) return -1;
    const char* basename = strrchr(sample->file_path, '/');
    if (!subtrack_asset && (!basename ||
        (strncmp(basename + 1, "Mic_", 4) != 0 &&
         strncmp(basename + 1, "mic_rec_", 8) != 0))) return -1;
    // Check all native cells, including sections not visible in Flutter.
    for (int row = 0; row < table_get_max_steps(); ++row)
        for (int col = 0; col < table_get_max_cols(); ++col)
            if (table_get_cell(row, col)->sample_slot == slot) return -1;
    if (sunvox_wrapper_is_initialized()) sunvox_wrapper_retire_unused_sample(slot);
    // A runtime cache eviction, not a file deletion or a user edit. Undo can
    // still reload the retained library file from an earlier snapshot.
    sample_bank_unload_impl(slot, false);
    return 0;
}

int sample_bank_play(int slot) {
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [SAMPLE_BANK] Invalid slot: %d", slot);
        return -1;
    }

    if (!g_sample_bank_state.samples[slot].loaded) {
        prnt_err("❌ [SAMPLE_BANK] No sample loaded in slot %d", slot);
        return -1;
    }

    prnt("▶️ [SAMPLE_BANK] Playing sample from slot %d", slot);

    // For preview - separate preview playback system can be implemented later
    return 0;
}

void sample_bank_stop(int slot) {
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [SAMPLE_BANK] Invalid slot: %d", slot);
        return;
    }

    prnt_debug("⏹️ [SAMPLE_BANK] Stopping sample preview for slot %d", slot);
}

int sample_bank_is_loaded(int slot) {
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) {
        return 0;
    }

    return g_sample_bank_state.samples[slot].loaded;
}

const char* sample_bank_get_file_path(int slot) {
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS || !g_sample_bank_state.samples[slot].loaded) {
        return NULL;
    }

    return g_sample_bank_state.samples[slot].file_path;
}

struct ma_decoder* sample_bank_get_decoder(int slot) {
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS || !g_sample_bank_state.samples[slot].loaded) {
        return NULL;
    }

    return g_sample_decoders[slot].get();
}

int sample_bank_get_max_slots(void) {
    return MAX_SAMPLE_SLOTS;
}

Sample* sample_bank_get_sample(int slot) {
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) {
        return NULL;
    }

    return &g_sample_bank_state.samples[slot];
}

void sample_bank_set_sample_volume(int slot, float volume) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS || !g_sample_bank_state.samples[slot].loaded) {
        return;
    }
    
    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.0f) volume = 1.0f;
    
    state_write_begin();
    g_sample_bank_state.samples[slot].settings.volume = volume;
    state_write_end();

    if (!g_sample_bank_apply_mode) {
        // Re-sync all cells using this sample with default volume
        for (int i = 0; i < table_get_max_steps(); i++) {
            for (int j = 0; j < table_get_max_cols(); j++) {
                Cell* cell = table_get_cell(i, j);
                if (cell && cell->sample_slot == slot && cell->settings.volume == DEFAULT_CELL_VOLUME) {
                    sunvox_wrapper_sync_cell(i, j);
                }
            }
        }
        UndoRedoManager_record();
    }
}

void sample_bank_set_sample_pitch(int slot, float pitch) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS || !g_sample_bank_state.samples[slot].loaded) {
        return;
    }
    
    if (pitch < 0.25f) pitch = 0.25f;
    if (pitch > 4.0f) pitch = 4.0f;
    
    state_write_begin();
    g_sample_bank_state.samples[slot].settings.pitch = pitch;
    state_write_end();

    if (!g_sample_bank_apply_mode) {
        // Re-sync all cells using this sample with default pitch
        for (int i = 0; i < table_get_max_steps(); i++) {
            for (int j = 0; j < table_get_max_cols(); j++) {
                Cell* cell = table_get_cell(i, j);
                if (cell && cell->sample_slot == slot && cell->settings.pitch == DEFAULT_CELL_PITCH) {
                    sunvox_wrapper_sync_cell(i, j);
                }
            }
        }
        UndoRedoManager_record();
    }
}

const SampleBankState* sample_bank_get_state_ptr(void) { return &g_sample_bank_state; }

size_t sample_bank_state_size(void) { return sizeof(SampleBankState); }
unsigned int sample_bank_get_version(void) {
    return __atomic_load_n(&g_sample_bank_state.version, __ATOMIC_ACQUIRE);
}

int sample_bank_read_state(SampleBankState* destination, int wait) {
    if (!destination) return 0;
    NativeStateTryLock state_lock(native_state_mutex(), std::defer_lock);
    if (wait) state_lock.lock();
    else if (!state_lock.try_lock()) return 0;
    if (destination->samples_ptr == &destination->samples[0] &&
        destination->version == g_sample_bank_state.version) return 1;
    memcpy(destination, &g_sample_bank_state, sizeof(SampleBankState));
    destination->samples_ptr = &destination->samples[0];
    return 2;
}

int sample_bank_state_is_resident(const SampleBankState* state) {
    NativeStateLock state_lock(native_state_mutex());
    if (!state) return 0;
    const bool engine_active = sunvox_wrapper_is_initialized();
    const uint32_t generation = sunvox_wrapper_get_generation();
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        const Sample& wanted = state->samples[slot];
        if (!wanted.loaded) continue;
        if (!resident_matches(slot, wanted.file_path, wanted.sample_id) ||
            (engine_active && g_resident_samples[slot].engine_generation != generation)) return 0;
    }
    return 1;
}

void sample_bank_apply_resident_state(const SampleBankState* state) {
    NativeStateLock state_lock(native_state_mutex());
    state_write_begin();
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        if (g_sample_bank_state.samples[slot].loaded && !state->samples[slot].loaded)
            sunvox_preview_stop_slot(slot);
    }
    memcpy(g_sample_bank_state.samples, state->samples, sizeof(state->samples));
    state_recompute_prefix();
    state_write_end();
}

void sample_bank_apply_state(const SampleBankState* s) {
    NativeStateLock state_lock(native_state_mutex());
    if (s == NULL) return;
    const int prev_apply_mode = g_sample_bank_apply_mode;
    g_sample_bank_apply_mode = 1;
    // Restore identity and all saved metadata, including offsets and names.
    for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
        const Sample wanted = s->samples[i];
        if (wanted.loaded) {
            if (!wanted.file_path[0] ||
                sample_bank_load_impl(i, wanted.file_path, wanted.sample_id, false) != 0) continue;
            state_write_begin();
            g_sample_bank_state.samples[i] = wanted;
            state_write_end();
        } else if (g_sample_bank_state.samples[i].loaded) {
            sample_bank_unload_impl(i, false);
        }
    }
    g_sample_bank_apply_mode = prev_apply_mode;
}

void sample_bank_set_sample_settings(int slot, float volume, float pitch) {
    sample_bank_set_sample_settings_ex(slot, volume, pitch, 1);
}

void sample_bank_set_sample_settings_ex(int slot, float volume, float pitch, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS || !g_sample_bank_state.samples[slot].loaded) {
        return;
    }

    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.0f) volume = 1.0f;
    if (pitch < 0.25f) pitch = 0.25f;
    if (pitch > 4.0f) pitch = 4.0f;

    state_write_begin();
    g_sample_bank_state.samples[slot].settings.volume = volume;
    g_sample_bank_state.samples[slot].settings.pitch = pitch;
    state_write_end();

    if (!g_sample_bank_apply_mode) {
        // Re-sync all cells using this sample with default pitch or volume
        for (int i = 0; i < table_get_max_steps(); i++) {
            for (int j = 0; j < table_get_max_cols(); j++) {
                Cell* cell = table_get_cell(i, j);
                if (cell && cell->sample_slot == slot && (cell->settings.pitch == DEFAULT_CELL_PITCH || cell->settings.volume == DEFAULT_CELL_VOLUME)) {
                    sunvox_wrapper_sync_cell(i, j);
                }
            }
        }
        if (undo_record) UndoRedoManager_record();
    }
}

int sample_bank_set_mic_metadata(int slot, int mode, int passes, int period_frames, int total_frames,
                                 const char* source_path) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS ||
        !g_sample_bank_state.samples[slot].loaded || mode < -1 || mode > 2 ||
        passes < 0 || period_frames < 0 || total_frames < 0 || !source_path ||
        strlen(source_path) >= SAMPLE_MAX_PATH) return -1;
    if (mode == 2 && (!passes || !period_frames || !total_frames)) return -1;
    if (mode == 2 && total_frames > 0 && sunvox_wrapper_is_initialized() &&
        sunvox_wrapper_configure_mic_sample_loop(slot, total_frames,
            !playback_get_mic_state().song_mode) != 0) return -1;
    state_write_begin();
    Sample& sample = g_sample_bank_state.samples[slot];
    sample.mic_mode = mode;
    sample.mic_pass_count = passes;
    sample.mic_period_frames = period_frames;
    sample.mic_total_frames = total_frames;
    snprintf(sample.mic_source_path, SAMPLE_MAX_PATH, "%s", source_path);
    state_write_end();
    return 0;
}

const SampleBankState* sample_bank_state_get_ptr(void) {
    return &g_sample_bank_state;
}

void sample_bank_set_apply_mode(int enabled) {
    NativeStateLock state_lock(native_state_mutex());
    g_sample_bank_apply_mode = enabled ? 1 : 0;
}

#ifdef __cplusplus
} // extern "C"
#endif

extern "C" void sample_bank_set_processing(int slot, int processing) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) return;
    state_write_begin();
    g_sample_bank_state.samples[slot].is_processing = processing ? 1 : 0;
    state_write_end();
}

bool sample_bank_prepare_restore(const SampleBankState& target, PreparedSampleRestore& prepared) {
    NativeStateLock state_lock(native_state_mutex());
    bool used[MAX_SAMPLE_SLOTS]{};
    const bool engine_active = sunvox_wrapper_is_initialized();
    const uint32_t generation = sunvox_wrapper_get_generation();
    auto matches = [&](int source, const Sample& wanted) {
        return resident_matches(source, wanted.file_path, wanted.sample_id) &&
            (!engine_active || g_resident_samples[source].engine_generation == generation);
    };
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) prepared.source[slot] = -1;
    // Preserve physical modules for unchanged live assets before looking in
    // other slots, so retaining a note never replaces its sounding module.
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        if (target.samples[slot].loaded && matches(slot, target.samples[slot])) {
            prepared.source[slot] = slot; used[slot] = true;
        }
    }
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        if (!target.samples[slot].loaded || prepared.source[slot] >= 0) continue;
        for (int source = 0; source < MAX_SAMPLE_SLOTS; ++source) {
            if (!used[source] && matches(source, target.samples[slot])) {
                prepared.source[slot] = source; used[source] = true; break;
            }
        }
    }
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        if (!target.samples[slot].loaded || prepared.source[slot] >= 0) continue;
        int staging = -1;
        for (int source = 0; source < MAX_SAMPLE_SLOTS - 1; ++source) {
            if (used[source] || g_sample_bank_state.samples[source].loaded ||
                g_sample_bank_state.samples[source].is_processing) continue;
            bool referenced = false;
            for (int row = 0; row < table_get_max_steps() && !referenced; ++row)
                for (int col = 0; col < table_get_max_cols(); ++col)
                    if (table_get_cell(row, col)->sample_slot == source) { referenced = true; break; }
            if (!referenced && sunvox_wrapper_sample_is_idle(source)) { staging = source; break; }
        }
        // No spare resource group: do not overwrite a live sampler or any
        // logical descriptor to make room. The caller retains the old state.
        if (staging < 0) return false;
        const Sample& wanted = target.samples[slot];
        if (engine_active && sunvox_wrapper_load_unused_sample(staging, wanted.file_path) != 0) return false;
        if (sample_bank_prepare_mic_decoder(staging, wanted.file_path) != 0) return false;
        snprintf(g_resident_samples[staging].id, SAMPLE_MAX_ID, "%s", wanted.sample_id);
        prepared.source[slot] = staging; used[staging] = true;
    }
    // Complete a full resource permutation, including displaced cached audio.
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        if (prepared.source[slot] < 0 && !used[slot]) {
            prepared.source[slot] = slot; used[slot] = true;
        }
    }
    int next = 0;
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        if (prepared.source[slot] >= 0) continue;
        while (used[next]) ++next;
        prepared.source[slot] = next; used[next] = true;
    }
    return true;
}

void sample_bank_commit_restore(const SampleBankState& target, const PreparedSampleRestore& prepared) {
    // Native ownership and render exclusion are already held. Move owning
    // pointers rather than copying ma_decoder (which contains self-pointers).
    std::unique_ptr<ma_decoder> decoders[MAX_SAMPLE_SLOTS];
    ResidentSample residents[MAX_SAMPLE_SLOTS];
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        const int source = prepared.source[slot];
        if (source != slot) sunvox_preview_stop_slot(slot);
        decoders[slot] = std::move(g_sample_decoders[source]);
        residents[slot] = g_resident_samples[source];
    }
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        g_sample_decoders[slot] = std::move(decoders[slot]);
        g_resident_samples[slot] = residents[slot];
    }
    sunvox_wrapper_remap_sample_resources(prepared.source);
    sample_bank_apply_resident_state(&target);
    if (sunvox_wrapper_is_initialized()) {
        const bool song_mode = playback_get_mic_state().song_mode;
        for (int slot = 0; slot < MAX_SAMPLE_SLOTS - 1; ++slot) {
            const Sample& sample = target.samples[slot];
            if (sample.loaded && sample.mic_mode == 2 && sample.mic_total_frames > 0)
                sunvox_wrapper_configure_mic_sample_loop(slot, sample.mic_total_frames,
                    !song_mode);
        }
    }
}



