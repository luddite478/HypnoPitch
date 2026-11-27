#ifndef SAMPLE_BANK_H
#define SAMPLE_BANK_H
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Constants
#define MAX_SAMPLE_SLOTS 101  // 100 user slots + 1 preview slot
#define SAMPLE_MAX_PATH 512
#define SAMPLE_MAX_NAME 128
#define SAMPLE_MAX_ID   128

// Mic demo: decode an unreferenced destination on a worker, then publish the
// bounded metadata change on the audio thread before its first note.
int sample_bank_prepare_mic_decoder(int slot, const char* path);
void sample_bank_publish_mic(int slot, const char* path, const char* id);
// Called before replacing a sampler's audio, including a failed/cancelled load.
// Prevents undo from reusing a decoder whose matching engine audio was replaced.
void sample_bank_invalidate_resident_sampler(int slot);

// Forward declarations
struct ma_decoder;

// Sample audio settings
typedef struct {
    float volume;                       // 0.0 to 1.0 (default: 1.0)
    float pitch;                        // 0.25 to 4.0 (default: 1.0, 2 octaves down/up)
} SampleSettings;

// Core sample data structure (POD - no heap pointers)
typedef struct {
    int loaded;                         // 0 = empty, 1 = loaded
    SampleSettings settings;            // audio settings
    int is_processing;                  // 1 while preprocessing job(s) active for this sample
    char sample_id[SAMPLE_MAX_ID];      // Stable ID for the sample (optional)
    char file_path[SAMPLE_MAX_PATH];    // Path to sample file (empty string if none)
    char display_name[SAMPLE_MAX_NAME]; // Display name for UI (empty string if none)
    int offset_frames;                  // Sample offset in frames (for precise positioning)
    int mic_mode;                       // -1 ordinary, 0 overwrite, 1 overdub, 2 sub-tracks
    int mic_pass_count;                 // Number of ordered parts in this section
    int mic_period_frames;              // Frames per part at the take's recorded rate
    int mic_total_frames;               // Exact playback asset length for sampler loop
    char mic_source_path[SAMPLE_MAX_PATH]; // Immutable continuous source for non-destructive edits
} Sample;

// Worker preparation and audio-only bounded publication of already loaded data.
int sample_bank_prepare_mic_metadata(int slot, const char* path, const char* id, Sample* output);
int sample_bank_can_publish_mic(int slot, const Sample* sample, unsigned int engine_generation);
void sample_bank_publish_prepared_mic(int slot, const Sample* sample);

// Single live sample bank state (authoritative)
typedef struct {
    // FFI-visible prefix (read directly by Dart)
    unsigned int version;       // even=stable, odd=write in progress
    int max_slots;              // number of available sample slots
    int loaded_count;           // number of slots currently loaded
    Sample* samples_ptr;        // direct pointer to samples array (&samples[0])

    // Canonical storage
    Sample samples[MAX_SAMPLE_SLOTS];
} SampleBankState;

// Sample management
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_init(void);
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_cleanup(void);
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_load(int slot, const char* file_path);
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_load_with_id(int slot, const char* file_path, const char* sample_id);
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_unload(int slot);
// Release an unreferenced, durable Mic library cache entry; never delete audio.
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_release_unused_mic(int slot);
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_play(int slot);
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_stop(int slot);
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_is_loaded(int slot);
__attribute__((visibility("default"))) __attribute__((used))
const char* sample_bank_get_file_path(int slot);
__attribute__((visibility("default"))) __attribute__((used))
struct ma_decoder* sample_bank_get_decoder(int slot);
// Worker-only duration query, for recording replacement footprints.
double sample_bank_get_duration_seconds(int slot);

// Direct sample access 
__attribute__((visibility("default"))) __attribute__((used))
Sample* sample_bank_get_sample(int slot);
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_set_sample_volume(int slot, float volume);
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_set_sample_pitch(int slot, float pitch);

// New unified settings setter
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_set_sample_settings(int slot, float volume, float pitch);
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_set_sample_settings_ex(int slot, float volume, float pitch, int undo_record);
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_set_mic_metadata(int slot, int mode, int passes, int period_frames, int total_frames,
                                 const char* source_path);

// For FFI
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_get_max_slots(void);

// Expose pointer to sample bank state (prefix-mapped by Dart)
__attribute__((visibility("default"))) __attribute__((used))
const SampleBankState* sample_bank_get_state_ptr(void);
__attribute__((visibility("default"))) __attribute__((used))
size_t sample_bank_state_size(void);
__attribute__((visibility("default"))) __attribute__((used))
int sample_bank_read_state(SampleBankState* destination, int wait);
__attribute__((visibility("default"))) __attribute__((used))
unsigned int sample_bank_get_version(void);

// Accessor mirroring table_state_get_ptr/playback_state_get_ptr
__attribute__((visibility("default"))) __attribute__((used))
const SampleBankState* sample_bank_state_get_ptr(void);

// Unified naming to mirror table_apply_state
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_apply_state(const SampleBankState* state);
// Undo fast path. Caller serializes native state; the commit additionally owns
// render exclusion. No decoding, allocation or sampler replacement is allowed.
int sample_bank_state_is_resident(const SampleBankState* state);
void sample_bank_apply_resident_state(const SampleBankState* state);

// Internal apply mode hook:
// when enabled, setters avoid expensive table-wide rescan/sync and undo recording.
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_set_apply_mode(int enabled);

// Processing state hooks used by pitch module
__attribute__((visibility("default"))) __attribute__((used))
void sample_bank_set_processing(int slot, int processing);


#ifdef __cplusplus
}
#endif

#endif // SAMPLE_BANK_H
