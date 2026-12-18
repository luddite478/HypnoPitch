#include "sunvox_wrapper.h"
#include "table.h"
#include "sample_bank.h"
#include "playback.h"  // For PlaybackState and playback_get_state_ptr
#include "ios_mic_recording.h"
#include <math.h>
#include <unistd.h>
#include <atomic>

// Platform-specific logging
#ifdef __APPLE__
    #include <TargetConditionals.h>
    #import <Foundation/Foundation.h>  // For NSString, NSFileManager, etc.
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "SUNVOX"
#elif defined(__ANDROID__)
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "SUNVOX"
#else
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "SUNVOX"
#endif

// Use static linking with SunVox library
#define SUNVOX_STATIC_LIB
#include "sunvox.h"
#include "sunvox_sample_timing.h"
#include "native_state_guard.h"
#include "prepared_project_restore.h"
#include "mic_recording_publication.h"

// Forward declare our custom SunVox functions (defined in sunvox_lib.cpp)
extern "C" {
    int sv_pattern_set_flags(int slot, int pat_num, uint32_t flags, int set);
    int sv_enable_supertracks(int slot, int enable);
    int sv_set_pattern_loop(int slot, int pattern_num);  // NEW: Pattern loop mode
}

#define SV_PATTERN_FLAG_NO_NOTES_OFF  (1<<1)

// Constants
#define SUNVOX_SLOT 0                    // Use slot 0 for our project
#define SUNVOX_SAMPLE_RATE 48000         // Match our audio engine
#define SUNVOX_CHANNELS 2                // Stereo
#define SUNVOX_OUTPUT_MODULE 0           // Output module is always 0
#include "mic_song_capture.h"

// Master bus: all layer sums feed this chain; tail connects to SUNVOX_OUTPUT_MODULE.
#define MAX_MASTER_EFFECT_MODULES 8
static int g_master_effect_modules[MAX_MASTER_EFFECT_MODULES];
static int g_master_effect_module_count = 0;
// Indices into g_master_effect_modules[] (creation order = signal order for the chain).
enum {
    MASTER_FX_EQ = 0,
    MASTER_FX_FINAL_AMP = 1,
};

// SunVox module controller indices used in this wrapper.
// Reverb ctl order matches psynths_reverb.cpp psynth_register_ctl:
// Dry=0, Wet=1, Feedback=2, Damp=3, ... , RoomSize=8.
#define SV_AMP_CTL_VOL 0
#define SV_PAN_CTL 1
#define SV_REVERB_CTL_DRY 0
#define SV_REVERB_CTL_WET 1
#define SV_REVERB_CTL_DAMP 3
#define SV_REVERB_CTL_ROOM_SIZE 8
// Wet return, about 9 dB below the previous controller value of 240.
#define SV_REVERB_RETURN_TRIM 85
// Mapped from user-unit 128 with (v*128+127)/255; SunVox Reverb room is 0..128.
#define SV_REVERB_ROOM_DEFAULT 64
#define SV_REVERB_DAMP_DEFAULT 128
#define SV_DELAY_CTL_DRY 0
#define SV_DELAY_CTL_WET 1
#define SV_DELAY_CTL_LEFT 2
#define SV_DELAY_CTL_RIGHT 3
#define SV_DELAY_CTL_UNIT 8
#define SV_DELAY_CTL_FEEDBACK 10

// State
static std::atomic<int> g_sunvox_initialized{0};
static std::atomic<uint32_t> g_engine_generation{1};

uint32_t sunvox_wrapper_get_generation(void) {
    return g_engine_generation.load(std::memory_order_acquire);
}

int sunvox_wrapper_lock_state(void) {
    if (!g_sunvox_initialized) return 0;
    return sv_lock_slot(SUNVOX_SLOT) == 0 ? 1 : 0;
}

void sunvox_wrapper_unlock_state(int locked) {
    if (locked > 0) sv_unlock_slot(SUNVOX_SLOT);
}

int sunvox_wrapper_try_lock_state(void) {
    if (!g_sunvox_initialized) return 0;
    return sv_try_lock_slot(SUNVOX_SLOT) == 0 ? 1 : -1;
}
static std::atomic<int> g_section_patterns[MAX_SECTIONS]; // Pattern IDs (-1 = not created)
static int g_sampler_modules[MAX_LAYERS_PER_SECTION][MAX_SAMPLE_SLOTS]; // [layer][slot]
// Dedicated dry samplers for slot preview; bypass layer/master FX graph.
static int g_preview_dry_sampler_modules[MAX_SAMPLE_SLOTS]; // [slot]
// Reverb graph: ONE master Reverb shared by all layers, with a per-layer send
// amp so each layer can still have its own section-scoped wet amount.
//
//   layer_vol[L] -> master_eq                                        (dry)
//   layer_vol[L] -> send_amp[L] -> master_reverb -> return_amp -> master_eq (wet)
//
// Section switches update the per-layer mixer and effect sends.
// The master Reverb's controllers are written once at init and never again:
// any write flags filters_reinit_request, which recomputes comb buffer sizes
// on the next render and changes delay lengths mid-tail — producing an audible
// break if the tail is still ringing.
static int g_layer_send_amp[MAX_LAYERS_PER_SECTION];
static int g_master_reverb_mod = -1;
static int g_master_return_amp = -1;
static int g_layer_delay_mod[MAX_LAYERS_PER_SECTION];
static int g_layer_delay_send[MAX_LAYERS_PER_SECTION];
static int g_master_delay_mod = -1;
static int g_master_delay_send = -1;
static DelaySettings g_master_delay_settings = {1, 25, 0};
static int g_delay_bpm = 120;
static int g_master_final_amp = -1;
static int g_layer_eq_mod[MAX_LAYERS_PER_SECTION];
static int g_layer_post_eq_amp[MAX_LAYERS_PER_SECTION];
static int g_layer_gain_mod[MAX_LAYERS_PER_SECTION];
static int g_layer_distortion_mod[MAX_LAYERS_PER_SECTION];
static int g_layer_clip_mod[MAX_LAYERS_PER_SECTION];
static int g_master_gain_mod = -1, g_master_distortion_mod = -1, g_master_clip_mod = -1;
static std::atomic<int> g_song_mode{0}; // 0 = loop mode, 1 = song mode
static std::atomic<uint32_t> g_loop_mode_pass{0};
static std::atomic<bool> g_subtrack_started[MAX_SECTIONS][MAX_SEQUENCER_COLS]{};
static std::atomic<int> g_song_subtrack_active_slot[MAX_SEQUENCER_COLS]{};
static std::atomic<int> g_song_subtrack_section{0};
static std::atomic<bool> g_song_subtrack_restart[MAX_SEQUENCER_COLS]{};
// A later Song anchor may restart a take stopped by a cell.
static std::atomic<bool> g_song_subtrack_command[MAX_SEQUENCER_COLS]{};
static std::atomic<int> g_subtrack_lap[MAX_SECTIONS]{};
static std::atomic<bool> g_subtrack_reset_at_boundary[MAX_SECTIONS]{};
static std::atomic<bool> g_seek_retire_pattern_voices{false};
static std::atomic<int> g_seek_pending_pattern{-1};
static void refresh_mic_regions_locked(int song_mode, int current_section);
static int g_current_section = 0; // Current section for loop mode

int sunvox_wrapper_section_for_pattern(int pattern) {
    if (pattern < 0) return -1;
    for (int section = 0; section < MAX_SECTIONS; ++section)
        if (g_section_patterns[section] == pattern) return section;
    return -1;
}

namespace {
struct SectionFadeRender {
    const void* net = nullptr;
    uint32_t generation = 0;
    int end = 0;
    bool audible = false;
    float tail_gain = 1.f;
    bool playing = false;
    float gain = 1.f;
    // SunVox renders 20 ms chunks. The application rate is fixed at 48 kHz.
    float gains[SUNVOX_SAMPLE_RATE / 50]{};
};

thread_local SectionFadeRender g_section_fade;
// Written with the SunVox slot locked and consumed by its render callback.
bool g_preview_waits_for_stop = false;
bool g_reset_preview_tail_gain = false;

double fade_ramp(double position, double duration) {
    if (duration <= 0 || position >= duration) return 1.0;
    if (position <= 0) return 0.0;
    return .5 - .5 * cos(3.14159265358979323846 * position / duration);
}
}

extern "C" void hypnopitch_section_fade_range(const void* net, int offset, int frames,
    int pattern, int repeat, int repeats, int line, int lines, double in_line,
    double line_frames, int rate) {
    auto& fade = g_section_fade;
    if (offset < 0 || frames <= 0 || offset + frames > SUNVOX_SAMPLE_RATE / 50) return;
    if (pattern < 0) g_preview_waits_for_stop = false;
    const auto generation = sunvox_wrapper_get_generation();
    if (fade.net != net || fade.generation != generation) {
        fade.net = net;
        fade.generation = generation;
        fade.tail_gain = 1.f;
        fade.playing = false;
        fade.gain = 1.f;
    }
    if (offset == 0) {
        fade.audible = false;
        fade.end = 0;
    }
    if (g_reset_preview_tail_gain) {
        fade.tail_gain = 1.f;
        g_reset_preview_tail_gain = false;
    }

    double fade_in = 0, fade_out = 0, position = 0, duration = 0;
    float level = 1.f;
    const int section = sunvox_wrapper_section_for_pattern(pattern);
    const auto* table = table_get_state_ptr();
    if (section >= 0 && section < table->sections_count && line_frames > 0) {
        const auto& settings = table->sections[section];
        level = settings.volume_percent / 100.f;
        const bool looping = repeats == 0;
        const int passes = looping
            ? std::max(1, playback_get_state_ptr()->sections_loops_num_storage[section])
            : repeats;
        repeat = looping ? g_loop_mode_pass.load(std::memory_order_relaxed) % passes
                         : std::max(0, std::min(passes - 1, repeat));
        const double pass_duration = lines * line_frames;
        duration = passes * pass_duration;
        position = (repeat * lines + line) * line_frames + in_line;
        fade_in = settings.fade_in_ms * (rate / 1000.0);
        fade_out = settings.fade_out_ms * (rate / 1000.0);
        // Loop mode repeats the envelope with the same cycle shown in the UI.
        // Even long fades must fit within the first and last pass.
        if (looping && passes > 1) {
            fade_in = std::min(fade_in, pass_duration);
            fade_out = std::min(fade_out, pass_duration);
        }
        if (fade_in + fade_out > duration) {
            fade_in *= duration / (fade_in + fade_out);
            fade_out = duration - fade_in;
        }
        fade.tail_gain = repeats > 0 && section == table->sections_count - 1 &&
            position + frames >= duration - 2
                ? (fade_out > 0 ? 0.f : level) : 1.f;
    }
    const bool playing = section >= 0 && duration > 0;
    const bool starting = playing && !fade.playing;
    fade.playing = playing;
    if (pattern < 0) level = fade.tail_gain;
    if (level == 1.f && fade_in == 0 && fade_out == 0 && fade.gain == 1.f) {
        std::fill_n(fade.gains + offset, frames, 1.f);
        fade.end = offset + frames;
        return;
    }
    for (int frame = 0; frame < frames; ++frame) {
        const double at = position + frame;
        const float target =
            level * fade_ramp(at, fade_in) * fade_ramp(duration - 1 - at, fade_out);
        // Smooth discontinuities from a jump, live edit, or section boundary.
        constexpr float max_delta = 1.f / 48.f;
        if (starting && frame == 0) fade.gain = target;
        else fade.gain += std::max(-max_delta, std::min(max_delta, target - fade.gain));
        fade.gains[offset + frame] = fade.gain;
        fade.audible |= fade.gain != 1.f;
    }
    fade.end = offset + frames;
}

extern "C" const float* hypnopitch_section_fade_gains(const void* net,
    int module, int offset, int frames) {
    const auto& fade = g_section_fade;
    if (net != fade.net || module != g_master_final_amp || !fade.audible ||
        offset < 0 || frames < 0 || offset + frames > fade.end) return nullptr;
    return fade.gains + offset;
}

void sunvox_wrapper_note_pass_boundary(int pattern, int next_pattern, int next_repeat) {
    const int previous = sunvox_wrapper_section_for_pattern(pattern);
    const int next = sunvox_wrapper_section_for_pattern(next_pattern);
    if (next < 0) return;
    if (!g_song_mode) {
        if (previous == next) g_loop_mode_pass.fetch_add(1, std::memory_order_relaxed);
        else g_loop_mode_pass.store(0, std::memory_order_relaxed);
    }
    if (g_song_mode && previous == next) {
        const PlaybackState* playback = playback_get_state_ptr();
        for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
            const int active = g_song_subtrack_active_slot[col].load(std::memory_order_acquire);
            if (active < 0) continue;
            const Cell* anchor = table_get_cell(table_get_section_start_step(next), col);
            if (!anchor || anchor->sample_slot != active ||
                anchor->mic_pass_count <= next_repeat ||
                (playback && next_repeat >= playback->sections_loops_num_storage[next])) {
                // The next repeat has no recorded part. Retire the voice at
                // this exact boundary so it cannot leak into the next section.
                g_song_subtrack_restart[col].store(true, std::memory_order_release);
                g_song_subtrack_active_slot[col].store(-1, std::memory_order_release);
            }
        }
    }
    if (g_song_mode && previous != next) {
        g_song_subtrack_section.store(next, std::memory_order_release);
        const PlaybackState* playback = playback_get_state_ptr();
        for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
            g_song_subtrack_restart[col].store(false, std::memory_order_release);
            const int active = g_song_subtrack_active_slot[col].load(std::memory_order_acquire);
            if (active < 0) continue;
            const Cell* previous_anchor = previous >= 0
                ? table_get_cell(table_get_section_start_step(previous), col) : nullptr;
            const Cell* next_anchor = table_get_cell(table_get_section_start_step(next), col);
            const bool previous_length_changed = previous_anchor && playback &&
                previous_anchor->mic_pass_count > 0 &&
                previous_anchor->mic_pass_count != playback->sections_loops_num_storage[previous];
            const bool source_discontinuity = !previous_anchor || !next_anchor ||
                previous_anchor->mic_start_frame < 0 ||
                previous_anchor->mic_section_frames <= 0 ||
                next_anchor->mic_start_frame !=
                    previous_anchor->mic_start_frame + previous_anchor->mic_section_frames;
            if (!next_anchor || next_anchor->sample_slot != active ||
                next_anchor->mic_pass_count <= 0 || previous_length_changed ||
                source_discontinuity) {
                g_song_subtrack_restart[col].store(true, std::memory_order_release);
                g_song_subtrack_active_slot[col].store(-1, std::memory_order_release);
            }
        }
    }
    if (g_subtrack_reset_at_boundary[next].exchange(false, std::memory_order_acq_rel)) {
        g_subtrack_lap[next].store(0, std::memory_order_release);
        return;
    }
    if (g_song_mode) g_subtrack_lap[next].store(std::max(0, next_repeat), std::memory_order_release);
    else if (previous == next) g_subtrack_lap[next].fetch_add(1, std::memory_order_acq_rel);
    else g_subtrack_lap[next].store(0, std::memory_order_release);
}

uint32_t sunvox_wrapper_get_loop_mode_pass(void) {
    return g_loop_mode_pass.load(std::memory_order_relaxed);
}

int sunvox_wrapper_get_subtrack_lap(int section) {
    return section >= 0 && section < MAX_SECTIONS
        ? g_subtrack_lap[section].load(std::memory_order_acquire) : 0;
}

void sunvox_wrapper_reset_subtrack_playback(int section, int col) {
    if (section < 0 || section >= MAX_SECTIONS || col < 0 || col >= MAX_SEQUENCER_COLS) return;
    g_subtrack_started[section][col].store(false, std::memory_order_release);
    g_song_subtrack_active_slot[col].store(-1, std::memory_order_release);
    g_subtrack_lap[section].store(0, std::memory_order_release);
    g_subtrack_reset_at_boundary[section].store(true, std::memory_order_release);
}

int sunvox_wrapper_section_seek_pending(void) {
    return g_seek_pending_pattern.load(std::memory_order_acquire) >= 0;
}

int sunvox_wrapper_seek_section(int section, int trigger_first_row) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || section < 0 ||
        section >= table_get_sections_count() || g_section_patterns[section] < 0) return -1;
    sv_lock_slot(SUNVOX_SLOT);
    g_loop_mode_pass.store(0, std::memory_order_relaxed);
    // Song keeps its sequence. Loop changes its single pattern without a
    // stop/start or an asynchronous stop-fade worker.
    for (int index = 0; index < table_get_sections_count(); ++index) {
        const int pattern = g_section_patterns[index];
        if (pattern >= 0) sv_set_pattern_current_loop(SUNVOX_SLOT, pattern, 0);
        g_subtrack_lap[index].store(0, std::memory_order_release);
        g_subtrack_reset_at_boundary[index].store(false, std::memory_order_release);
    }
    for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
        g_song_subtrack_active_slot[col].store(-1, std::memory_order_release);
        g_song_subtrack_command[col] = false;
        g_song_subtrack_restart[col].store(false, std::memory_order_release);
        g_subtrack_started[section][col].store(false, std::memory_order_release);
    }
    g_current_section = section;
    g_song_subtrack_section.store(section, std::memory_order_release);
    const int pattern = g_section_patterns[section];
    if (!g_song_mode) {
        int sequence[] = {pattern};
        sv_set_pattern_sequence(SUNVOX_SLOT, sequence, 1);
        sv_set_pattern_loop_count(SUNVOX_SLOT, pattern, 0);
        refresh_mic_regions_locked(0, section);
    }
    sv_set_pattern_loop(SUNVOX_SLOT, pattern);
    sv_set_autostop(SUNVOX_SLOT, g_song_mode ? 1 : 0);
    const int line = sv_get_pattern_x(SUNVOX_SLOT, pattern);
    // The observer targets the original pattern voice IDs, across all columns
    // and both ordinary/mic samples. Repeated requests coalesce before rendering.
    g_seek_retire_pattern_voices.store(true, std::memory_order_release);
    g_seek_pending_pattern.store(trigger_first_row ? pattern : -1, std::memory_order_release);
    const int result = trigger_first_row
        ? sv_set_position_and_start(SUNVOX_SLOT, line)
        : sv_set_position(SUNVOX_SLOT, line);
    sv_unlock_slot(SUNVOX_SLOT);
    return result;
}

static const Cell* resolve_voice_cell(int pattern, int track, int line, int module,
                                     const Sample** resolved_sample);

extern "C" int hypnopitch_cell_should_sustain(int pattern, int track, int line, int module) {
    if (g_seek_retire_pattern_voices.load(std::memory_order_acquire)) return 0;
    const Sample* sample = nullptr;
    return resolve_voice_cell(pattern, track, line, module, &sample) != nullptr;
}

// Render-excluded read, like the sustain hook above. Update only the originating
// voice; do not change a shared Sampler's module volume or restart its position.
static const Cell* resolve_voice_cell(int pattern, int track, int line, int module,
                                     const Sample** resolved_sample) {
    const int section = sunvox_wrapper_section_for_pattern(pattern);
    if (section < 0 || track < 0 || track >= MAX_SEQUENCER_COLS ||
        line < 0 || line >= table_get_section_step_count(section)) return nullptr;
    const Cell* cell = table_get_cell(table_get_section_start_step(section) + line, track);
    const Sample* sample = cell && cell->sample_slot >= 0 && cell->sample_slot < MAX_SAMPLE_SLOTS
        ? sample_bank_get_sample(cell->sample_slot) : nullptr;
    int voice_section = section;
    // A continuous voice belongs to its current Song piece. Its original
    // anchor may have been deleted/replaced while a later piece still plays.
    if (g_song_mode) {
        const int current = g_song_subtrack_section.load(std::memory_order_acquire);
        const int active = g_song_subtrack_active_slot[track].load(std::memory_order_acquire);
        if (current >= 0 && current < table_get_sections_count() && current != section) {
            const Cell* anchor = table_get_cell(table_get_section_start_step(current), track);
            const Sample* current_sample = active >= 0 && active < MAX_SAMPLE_SLOTS
                ? sample_bank_get_sample(active) : nullptr;
            const int current_layer = table_get_layer_for_col(current, track);
            const int origin_layer = table_get_layer_for_col(section, track);
            if (anchor && anchor->sample_slot == active && anchor->mic_pass_count > 0 &&
                current_sample && current_sample->loaded && current_sample->mic_mode == 2 &&
                ((current_layer >= 0 && current_layer < MAX_LAYERS_PER_SECTION &&
                  g_sampler_modules[current_layer][active] == module) ||
                 (origin_layer >= 0 && origin_layer < MAX_LAYERS_PER_SECTION &&
                  g_sampler_modules[origin_layer][active] == module))) {
                cell = anchor;
                sample = current_sample;
                voice_section = current;
            } else if (sample && sample->mic_mode == 2 && cell->mic_pass_count > 0) {
                return nullptr;
            }
        }
        if (sample && sample->mic_mode == 2 && cell && cell->mic_pass_count > 0 &&
            g_song_subtrack_restart[track].load(std::memory_order_acquire)) return nullptr;
    }
    if (!cell || !sample || !sample->loaded || cell->sample_slot < 0 ||
        cell->sample_slot >= MAX_SAMPLE_SLOTS) return nullptr;
    const int layer = table_get_layer_for_col(voice_section, track);
    const int origin_layer = table_get_layer_for_col(section, track);
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION ||
        (g_sampler_modules[layer][cell->sample_slot] != module &&
         (voice_section == section || origin_layer < 0 ||
          origin_layer >= MAX_LAYERS_PER_SECTION ||
          g_sampler_modules[origin_layer][cell->sample_slot] != module))) return nullptr;
    *resolved_sample = sample;
    return cell;
}

extern "C" int hypnopitch_cell_velocity(int pattern, int track, int line, int module) {
    const Sample* sample = nullptr;
    const Cell* cell = resolve_voice_cell(pattern, track, line, module, &sample);
    if (!cell) return -1;
    float volume = cell->settings.volume == DEFAULT_CELL_VOLUME
        ? sample->settings.volume : cell->settings.volume;
    if (!std::isfinite(volume)) volume = 1.f;
    // Match pattern velocity encoding and SunVox's public 1..128 -> 0..254.
    const int encoded = std::max(1, std::min(128, (int)(volume * 128.f)));
    return (encoded - 1) * 2;
}

extern "C" int hypnopitch_cell_pitch(int pattern, int track, int line, int module) {
    const Sample* sample = nullptr;
    const Cell* cell = resolve_voice_cell(pattern, track, line, module, &sample);
    if (!cell) return 0x7fffffff;
    const float pitch = cell->settings.pitch == DEFAULT_CELL_PITCH
        ? sample->settings.pitch : cell->settings.pitch;
    return 30720 - (sunvox_sample_note(pitch) - 1) * 256;
}

extern "C" int sunvox_wrapper_cell_source_frame(int step, int col) {
    NativeAudioEditLock lock;
    if (!lock) return -2;
    if (sunvox_wrapper_section_seek_pending()) return -2;
    if (!g_sunvox_initialized || col < 0 || col >= MAX_SEQUENCER_COLS) return -1;
    const int section = table_get_section_at_step(step);
    const Cell* cell = table_get_cell(step, col);
    if (section < 0 || !cell || cell->sample_slot < 0) return -1;
    const Sample* sample = sample_bank_get_sample(cell->sample_slot);
    const int layer = table_get_layer_for_col(section, col);
    if (!sample || !sample->loaded || layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return -1;
    int pattern = g_section_patterns[section];
    int line = step - table_get_section_start_step(section);
    if (g_song_mode && sample->mic_mode == 2 && cell->mic_pass_count > 0) {
        if (section != g_song_subtrack_section.load(std::memory_order_acquire)) return -1;
        pattern = line = -1; // Voice may have started at an adjacent section anchor.
    }
    return sv_sampler_voice_position(SUNVOX_SLOT, g_sampler_modules[layer][cell->sample_slot], pattern, col, line);
}

extern "C" int sunvox_wrapper_slot_source_frame(int slot) {
    NativeAudioEditLock lock;
    if (!lock) return -2;
    if (sunvox_wrapper_section_seek_pending()) return -2;
    if (!g_sunvox_initialized || slot < 0 || slot >= MAX_SAMPLE_SLOTS) return -1;
    // Sample defaults affect only inheriting cells. An explicit-pitch voice
    // using the same file must not suppress audition of the sample default.
    for (int section = 0; section < table_get_sections_count(); ++section) {
        const int pattern = g_section_patterns[section];
        if (pattern < 0) continue;
        const int start = table_get_section_start_step(section);
        for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
            const int layer = table_get_layer_for_col(section, col);
            if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) continue;
            const int module = g_sampler_modules[layer][slot];
            if (sv_sampler_voice_position(SUNVOX_SLOT, module, pattern, col, -1) < 0) continue;
            for (int line = 0; line < table_get_section_step_count(section); ++line) {
                const Sample* sample = nullptr;
                const Cell* cell = resolve_voice_cell(pattern, col, line, module, &sample);
                if (!cell || cell->sample_slot != slot || cell->settings.pitch != DEFAULT_CELL_PITCH) continue;
                const int frame = sv_sampler_voice_position(SUNVOX_SLOT, module, pattern, col, line);
                if (frame >= 0) return frame;
            }
        }
    }
    return -1;
}

extern "C" int hypnopitch_cell_should_trigger(int pattern, int track, int line, int loop, int frame_offset) {
    const int pending = g_seek_pending_pattern.load(std::memory_order_acquire);
    if (pending >= 0 && pending != pattern) return 0;
    g_seek_retire_pattern_voices.store(false, std::memory_order_release);
    g_seek_pending_pattern.store(-1, std::memory_order_release);
    const int section = sunvox_wrapper_section_for_pattern(pattern);
    if (section < 0) return 1;
    const Cell* cell = table_get_cell(table_get_section_start_step(section) + line, track);
#if (defined(__APPLE__) && TARGET_OS_IPHONE) || defined(__ANDROID__)
    if (mic_recording_suppress_cell(table_get_section_start_step(section) + line, track, frame_offset)) return 0;
#endif
    if (cell && (cell->sample_slot == CELL_NOTE_OFF || cell->sample_slot == CELL_FADE)) {
        if (table_get_layer_for_col(section, track) < 0) return 0;
        g_subtrack_started[section][track].store(false, std::memory_order_release);
        if (g_song_mode) g_song_subtrack_command[track] = true;
        return cell->sample_slot == CELL_FADE ? -2 : -1;
    }
    if (!cell || cell->sample_slot < 0 || !sample_bank_is_loaded(cell->sample_slot)) return 0;
    const Sample* sample = sample_bank_get_sample(cell->sample_slot);
    if (g_song_mode && sample && sample->mic_mode == 2 && cell->mic_pass_count > 0) {
        if (loop != 0) return 0;
        if (!g_song_subtrack_command[track] &&
            g_song_subtrack_active_slot[track].load(std::memory_order_acquire) == cell->sample_slot)
            return 0;
        if (cell->mic_start_frame < 0 || cell->mic_start_frame >= sample->mic_total_frames)
            return 0;
        const int layer = table_get_layer_for_col(section, track);
        const int module = layer >= 0 && layer < MAX_LAYERS_PER_SECTION
            ? g_sampler_modules[layer][cell->sample_slot] : -1;
        if (module < 0) return 0;
        // Sampler reads start_pos on note-on. The write is bounded and runs
        // under the engine's render exclusion immediately before that event.
        sv_sampler_par(SUNVOX_SLOT, module, 0, 8, cell->mic_start_frame, 1);
        // The boundary observer has already retired the preceding voice. Its
        // retirement flag must not carry into this new anchor, or the next
        // render observer will immediately stop the replacement take too.
        g_song_subtrack_restart[track].store(false, std::memory_order_release);
        g_song_subtrack_active_slot[track].store(cell->sample_slot, std::memory_order_release);
        g_song_subtrack_command[track] = false;
        return 1;
    }
    if (!g_song_mode && sample && sample->mic_mode == 2) {
        // One Sampler voice loops the complete ordered take. Re-triggering the
        // anchor every section wrap would restart part 1 each time.
        return !g_subtrack_started[section][track].exchange(true, std::memory_order_acq_rel);
    }
    if (!g_song_mode || loop == 0) return 1;
    return !cell || mic_cell_should_trigger(true, cell->play_once != 0, loop);
}
static int g_updating_timeline = 0; // Recursion guard for update_timeline

static int clamp_0_255(int v) {
    if (v < 0) return 0;
    if (v > 255) return 255;
    return v;
}

static int clamp_0_256(int v) {
    if (v < 0) return 0;
    if (v > 256) return 256;
    return v;
}

// SunVox stores row panning as a local controller event on ctl #1 (panning).
// The high byte of ctl is controller+1, and ctl_val is the scaled 0..32768 value.
static int encode_cell_pan_controller(float pan01, uint16_t* out_ctl, uint16_t* out_ctl_val) {
    if (!out_ctl || !out_ctl_val) return 0;
    *out_ctl = 0;
    *out_ctl_val = 0;

    if (pan01 == DEFAULT_CELL_PAN) return 0;
    if (pan01 < PAN_MIN_VALUE) pan01 = PAN_MIN_VALUE;
    if (pan01 > PAN_MAX_VALUE) pan01 = PAN_MAX_VALUE;

    // Center pan sounds the same as omitting the controller and keeps the
    // single pattern-effect/controller slot free for sample offset rows.
    if (fabsf(pan01 - 0.5f) < 0.001f) return 0;

    const int pan_u8 = clamp_0_256((int)roundf(pan01 * 256.0f));
    *out_ctl = (uint16_t)((SV_PAN_CTL + 1) << 8);
    *out_ctl_val = (uint16_t)(pan_u8 << 7);
    return 1;
}

// Both paths use the same mixer values under SunVox render exclusion. The
// automatic Song handoff supplies the renderer's frame-offset event sink.
struct MixerControlWriter {
    void* context;
    void (*queue)(void*, int, int, int);

    void operator()(int module, int control, int value) const {
        if (module < 0) return;
        if (queue) queue(context, module, control, value);
        else sv_set_module_ctl_value_now(SUNVOX_SLOT, module, control, value, 0);
    }
};

static void set_layer_send_level(int layer, int level_u8, MixerControlWriter write = {}) {
    const int level = clamp_0_255(level_u8);
    // Blend linear and quadratic response. Keep both endpoints and give the
    // lower half more travel for smaller changes to the send.
    const int send = (level * (255 + level) + 255) / 510;
    write(g_layer_send_amp[layer], SV_AMP_CTL_VOL, send);
}

static int delay_time_ms(uint8_t division) {
    static const int sixteenth_units[] = {1, 2, 3, 4, 8};
    int index = division > 4 ? 1 : division;
    int bpm = g_delay_bpm < 60 ? 60 : g_delay_bpm;
    int ms = (60000 * sixteenth_units[index] + bpm * 2) / (bpm * 4);
    return ms < 1 ? 1 : ms > 2000 ? 2000 : ms;
}

// Caller holds the SunVox slot lock. The bundled Delay is preallocated for
// 2000 ms, so these bounded live controller changes cannot grow its ring.
static void apply_delay_bus(int delay_mod, int send_mod, DelaySettings settings,
                            MixerControlWriter write = {}) {
    if (delay_mod < 0 || send_mod < 0) return;
    const int ms = delay_time_ms(settings.division);
    write(delay_mod, SV_DELAY_CTL_LEFT, ms);
    write(delay_mod, SV_DELAY_CTL_RIGHT, ms);
    write(delay_mod, SV_DELAY_CTL_FEEDBACK, (int)settings.feedback * 32768 / 100);
    write(send_mod, SV_AMP_CTL_VOL, (int)settings.amount * 256 / 100);
}

static void set_layer_volume_level(int layer, int level_u8, MixerControlWriter write = {}) {
    // Stored 128 = unity; the Amplifier accepts 512 for 200%.
    int ctl = level_u8 <= 128 ? level_u8 * 2
        : 256 + (int)lroundf((level_u8 - 128) * 256.f / 127.f);
    write(g_layer_post_eq_amp[layer], SV_AMP_CTL_VOL, ctl);
}

// Match Dart PlaybackState._dbToSunvoxGain512: linear gain = ctl/256, 256 ≈ 0 dB.
static int db_to_sunvox_eq_gain512(int db) {
    if (db < SECTION_LAYER_EQ_MIN_DB) db = SECTION_LAYER_EQ_MIN_DB;
    if (db > SECTION_LAYER_EQ_MAX_DB) db = SECTION_LAYER_EQ_MAX_DB;
    double g = pow(10.0, (double)db / 20.0);
    int out = (int)round(256.0 * g);
    if (out < 0) out = 0;
    if (out > 512) out = 512;
    return out;
}

static int get_sampler_module_for_layer_slot(int layer, int sample_slot) {
    if (sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS) return -1;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) layer = 0;
    return g_sampler_modules[layer][sample_slot];
}

static int get_preview_dry_sampler_for_slot(int sample_slot) {
    if (sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS) return -1;
    return g_preview_dry_sampler_modules[sample_slot];
}

static int any_layer_solo_active() {
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
        if (table_get_layer_solo(l)) return 1;
    }
    return 0;
}

static int any_col_solo_active_for_layer(int layer) {
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    for (int c = 0; c < MAX_COLS_PER_LAYER; c++) {
        if (table_get_layer_col_solo(layer, c)) return 1;
    }
    return 0;
}

// Unified audible rule for layer/column mute+solo.
static int is_layer_column_audible(int layer, int col_in_layer) {
    if (layer < 0 || col_in_layer < 0) return 0;

    if (table_get_layer_mute(layer)) return 0;
    if (table_get_layer_col_mute(layer, col_in_layer)) return 0;

    const int any_layer_solo = any_layer_solo_active();
    if (any_layer_solo && !table_get_layer_solo(layer)) return 0;

    const int any_col_solo_for_layer = any_col_solo_active_for_layer(layer);
    if (any_col_solo_for_layer && !table_get_layer_col_solo(layer, col_in_layer)) return 0;

    return 1;
}

static int sunvox_wrapper_is_cell_audible(int section, int col) {
    return is_layer_column_audible(table_get_layer_for_col(section, col),
        table_get_col_in_layer(section, col));
}

// Sampler render hook. Mute/solo setters publish under the same slot lock.
// Preview voices have no originating pattern and bypass this host gate.
extern "C" int hypnopitch_cell_is_audible(int pattern, int track) {
    const int section = sunvox_wrapper_section_for_pattern(pattern);
    return section < 0 ? 1 : sunvox_wrapper_is_cell_audible(section, track);
}

// Create neutral drive -> saturation -> hard clip. Call with the slot locked.
static int create_drive_chain(const char* name, int* gain, int* distortion, int* clip) {
    char module_name[48];
    snprintf(module_name, sizeof(module_name), "%sGain", name);
    *gain = sv_new_module(SUNVOX_SLOT, "Amplifier", module_name, 90, 50, 0);
    snprintf(module_name, sizeof(module_name), "%sDistortion", name);
    *distortion = sv_new_module(SUNVOX_SLOT, "Distortion", module_name, 100, 50, 0);
    snprintf(module_name, sizeof(module_name), "%sHardClip", name);
    *clip = sv_new_module(SUNVOX_SLOT, "Distortion", module_name, 110, 50, 0);
    if (*gain < 0 || *distortion < 0 || *clip < 0) return -1;
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *gain, 0, 256, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *distortion, 0, 128, 0); // unity output
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *distortion, 1, 9, 0); // saturation4
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *distortion, 2, 0, 0); // neutral
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *distortion, 3, 16, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *distortion, 4, 44100, 0); // no rate reduction
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *distortion, 5, 0, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *clip, 0, 128, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *clip, 1, 0, 0); // hard clipping
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *clip, 2, 0, 0); // neutral until DIST > 50%
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *clip, 3, 16, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *clip, 4, 44100, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, *clip, 5, 0, 0);
    if (sv_connect_module(SUNVOX_SLOT, *gain, *distortion) < 0) return -1;
    return sv_connect_module(SUNVOX_SLOT, *distortion, *clip) < 0 ? -1 : 0;
}

// Master sums -> EQ -> drive -> saturation -> hard clip -> stop-fade amp -> output.
// Call with the slot locked; failure aborts initialization.
static int connect_master_effect_chain(void) {
    g_master_effect_module_count = 0;

    int eq_mod = sv_new_module(SUNVOX_SLOT, "EQ", "MasterEQ", 40, 50, 0);
    if (eq_mod < 0) {
        prnt_err("❌ [SUNVOX] Failed to create master EQ: %d", eq_mod);
        return -1;
    }
    if (g_master_effect_module_count >= MAX_MASTER_EFFECT_MODULES) {
        prnt_err("❌ [SUNVOX] MAX_MASTER_EFFECT_MODULES too small");
        return -1;
    }
    g_master_effect_modules[g_master_effect_module_count++] = eq_mod;

    int final_amp_mod = sv_new_module(SUNVOX_SLOT, "Amplifier", "MasterFinalOut", 120, 50, 0);
    if (final_amp_mod < 0) {
        prnt_err("❌ [SUNVOX] Failed to create master final amp: %d", final_amp_mod);
        return -1;
    }
    if (g_master_effect_module_count >= MAX_MASTER_EFFECT_MODULES) {
        prnt_err("❌ [SUNVOX] MAX_MASTER_EFFECT_MODULES too small");
        return -1;
    }
    g_master_effect_modules[g_master_effect_module_count++] = final_amp_mod;
    g_master_final_amp = final_amp_mod;

    if (create_drive_chain("Master", &g_master_gain_mod, &g_master_distortion_mod, &g_master_clip_mod) != 0) return -1;
    g_master_effect_modules[g_master_effect_module_count++] = g_master_gain_mod;
    g_master_effect_modules[g_master_effect_module_count++] = g_master_distortion_mod;
    g_master_effect_modules[g_master_effect_module_count++] = g_master_clip_mod;
    int result = sv_connect_module(SUNVOX_SLOT, eq_mod, g_master_gain_mod);
    if (result >= 0) result = sv_connect_module(SUNVOX_SLOT, g_master_clip_mod, final_amp_mod);
    if (result < 0) {
        prnt_err("❌ [SUNVOX] Failed to connect master EQ %d to final amp %d: %d", eq_mod, final_amp_mod, result);
        return -1;
    }
    result = sv_connect_module(SUNVOX_SLOT, final_amp_mod, SUNVOX_OUTPUT_MODULE);
    if (result < 0) {
        prnt_err("❌ [SUNVOX] Failed to connect final amp %d to output: %d", final_amp_mod, result);
        return -1;
    }

    // EQ: unity gain per band (psynths_eq.cpp: ctl 0–2, default 256).
    int eq = g_master_effect_modules[MASTER_FX_EQ];
    sv_set_module_ctl_value_now(SUNVOX_SLOT, eq, 0, 256, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, eq, 1, 256, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, eq, 2, 256, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, final_amp_mod, SV_AMP_CTL_VOL, 255, 0);
    return 0;
}

// Build the per-layer dry path + per-layer sends feeding a single shared
// master Reverb. No per-layer Reverb modules exist, so section switches never
// write to any Reverb controller and never trigger filters_reinit_request.
static int connect_layer_reverb_graph(void) {
    const int master_eq = g_master_effect_modules[MASTER_FX_EQ];

    // 1) One shared Reverb + one shared return amp, wired into master EQ.
    int master_rev = sv_new_module(SUNVOX_SLOT, "Reverb", "MasterReverb", 380, 50, 0);
    int master_ret = sv_new_module(SUNVOX_SLOT, "Amplifier", "MasterReverbRet", 460, 50, 0);
    if (master_rev < 0 || master_ret < 0) {
        prnt_err("❌ [SUNVOX] Failed to create shared reverb bus (%d %d)", master_rev, master_ret);
        return -1;
    }
    g_master_reverb_mod = master_rev;
    g_master_return_amp = master_ret;

    if (sv_connect_module(SUNVOX_SLOT, master_rev, master_ret) < 0 ||
        sv_connect_module(SUNVOX_SLOT, master_ret, master_eq) < 0) {
        prnt_err("❌ [SUNVOX] Failed to wire shared reverb bus into master EQ");
        return -1;
    }

    // Wet-only return path; dry stays on the direct layer bus to master EQ.
    // Room/damp are set once here and NEVER rewritten (any Reverb ctl write
    // flags filters_reinit_request and reshapes comb buf sizes mid-tail).
    sv_set_module_ctl_value_now(SUNVOX_SLOT, master_ret, SV_AMP_CTL_VOL, SV_REVERB_RETURN_TRIM, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, master_rev, SV_REVERB_CTL_DRY, 0, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, master_rev, SV_REVERB_CTL_WET, 256, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, master_rev, SV_REVERB_CTL_ROOM_SIZE, SV_REVERB_ROOM_DEFAULT, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, master_rev, SV_REVERB_CTL_DAMP, SV_REVERB_DAMP_DEFAULT, 0);

    // 2) Per-layer dry bus + per-layer send amp into the shared reverb.
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; layer++) {
        char eq_name[24];
        snprintf(eq_name, sizeof(eq_name), "L%dLayerEQ", layer);
        int layer_eq = sv_new_module(SUNVOX_SLOT, "EQ", eq_name, 200, 120 + layer * 140, 0);
        if (layer_eq < 0) {
            prnt_err("❌ [SUNVOX] Failed to create layer EQ L%d: %d", layer, layer_eq);
            return -1;
        }
        g_layer_eq_mod[layer] = layer_eq;
        sv_set_module_ctl_value_now(SUNVOX_SLOT, layer_eq, 0, 256, 0);
        sv_set_module_ctl_value_now(SUNVOX_SLOT, layer_eq, 1, 256, 0);
        sv_set_module_ctl_value_now(SUNVOX_SLOT, layer_eq, 2, 256, 0);

        char vol_name[24];
        snprintf(vol_name, sizeof(vol_name), "L%dLayerVol", layer);
        int layer_vol = sv_new_module(SUNVOX_SLOT, "Amplifier", vol_name, 220, 120 + layer * 140, 0);
        if (layer_vol < 0) {
            prnt_err("❌ [SUNVOX] Failed to create layer volume amp L%d: %d", layer, layer_vol);
            return -1;
        }
        g_layer_post_eq_amp[layer] = layer_vol;
        set_layer_volume_level(layer, 128);

        char drive_name[24];
        snprintf(drive_name, sizeof(drive_name), "L%d", layer);
        if (create_drive_chain(drive_name, &g_layer_gain_mod[layer], &g_layer_distortion_mod[layer], &g_layer_clip_mod[layer]) != 0) return -1;

        char send_name[32];
        snprintf(send_name, sizeof(send_name), "L%dSend", layer);
        int send_amp = sv_new_module(SUNVOX_SLOT, "Amplifier", send_name, 300, 120 + layer * 140, 0);
        if (send_amp < 0) {
            prnt_err("❌ [SUNVOX] Failed to create layer send amp L%d: %d", layer, send_amp);
            return -1;
        }
        g_layer_send_amp[layer] = send_amp;

        // Samplers → layer EQ.
        for (int slot = 0; slot < MAX_SAMPLE_SLOTS; slot++) {
            int sampler = g_sampler_modules[layer][slot];
            if (sampler < 0) continue;
            if (sv_connect_module(SUNVOX_SLOT, sampler, layer_eq) < 0) {
                prnt_err("❌ [SUNVOX] Failed to connect sampler L%d slot=%d to layer EQ", layer, slot);
                return -1;
            }
        }

        // Layer EQ → drive → saturation → hard clip → volume → dry/send.
        if (sv_connect_module(SUNVOX_SLOT, layer_eq, g_layer_gain_mod[layer]) < 0 ||
            sv_connect_module(SUNVOX_SLOT, g_layer_clip_mod[layer], layer_vol) < 0 ||
            sv_connect_module(SUNVOX_SLOT, layer_vol, master_eq) < 0 ||
            sv_connect_module(SUNVOX_SLOT, layer_vol, send_amp) < 0) {
            prnt_err("❌ [SUNVOX] Failed to wire layer dry/wet taps L%d", layer);
            return -1;
        }

        // send_amp → shared master reverb.
        if (sv_connect_module(SUNVOX_SLOT, send_amp, master_rev) < 0) {
            prnt_err("❌ [SUNVOX] Failed to connect send L%d to master reverb", layer);
            return -1;
        }

        // Start quiet; real send comes from section table on first apply.
        set_layer_send_level(layer, 0);
    }
    return 0;
}

static int connect_delay_graph(void) {
    const int master_eq = g_master_effect_modules[MASTER_FX_EQ];
    g_master_delay_mod = sv_new_module(SUNVOX_SLOT, "Delay", "MasterDelay", 390, 850, 0);
    g_master_delay_send = sv_new_module(SUNVOX_SLOT, "Amplifier", "MasterDelaySend", 310, 850, 0);
    if (g_master_delay_mod < 0 || g_master_delay_send < 0) return -1;
    if (sv_connect_module(SUNVOX_SLOT, g_master_delay_send, g_master_delay_mod) < 0 ||
        sv_connect_module(SUNVOX_SLOT, g_master_delay_mod, master_eq) < 0) return -1;
    sv_set_module_ctl_value_now(SUNVOX_SLOT, g_master_delay_mod, SV_DELAY_CTL_DRY, 0, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, g_master_delay_mod, SV_DELAY_CTL_WET, 256, 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, g_master_delay_mod, SV_DELAY_CTL_UNIT, 1, 0);
    apply_delay_bus(g_master_delay_mod, g_master_delay_send, g_master_delay_settings);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
        char delay_name[32], send_name[32];
        snprintf(delay_name, sizeof(delay_name), "L%dDelay", layer);
        snprintf(send_name, sizeof(send_name), "L%dDelaySend", layer);
        int delay = sv_new_module(SUNVOX_SLOT, "Delay", delay_name, 390, 950 + layer * 80, 0);
        int send = sv_new_module(SUNVOX_SLOT, "Amplifier", send_name, 310, 950 + layer * 80, 0);
        if (delay < 0 || send < 0) return -1;
        g_layer_delay_mod[layer] = delay;
        g_layer_delay_send[layer] = send;
        if (sv_connect_module(SUNVOX_SLOT, g_layer_post_eq_amp[layer], send) < 0 ||
            sv_connect_module(SUNVOX_SLOT, send, delay) < 0 ||
            sv_connect_module(SUNVOX_SLOT, delay, master_eq) < 0 ||
            sv_connect_module(SUNVOX_SLOT, g_layer_post_eq_amp[layer], g_master_delay_send) < 0) return -1;
        sv_set_module_ctl_value_now(SUNVOX_SLOT, delay, SV_DELAY_CTL_DRY, 0, 0);
        sv_set_module_ctl_value_now(SUNVOX_SLOT, delay, SV_DELAY_CTL_WET, 256, 0);
        sv_set_module_ctl_value_now(SUNVOX_SLOT, delay, SV_DELAY_CTL_UNIT, 1, 0);
        apply_delay_bus(delay, send, table_get_section_layer_delay(0, layer));
    }
    return 0;
}

// Initialize SunVox engine
int sunvox_wrapper_init(void) {
    NativeStateLock state_lock(native_state_mutex());
    prnt_debug("🎵 [SUNVOX] Initializing SunVox wrapper (NEW LIBRARY - Oct 14 2025)");
    
    // WORKAROUND for crash bug: Pre-create config files before sv_init()
    // SunVox's smisc_global_init() tries to load config files and crashes if they don't exist
    // when using USER_AUDIO_CALLBACK mode
    #ifdef __APPLE__
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docsDir = [paths firstObject];
    NSString *configPath = [docsDir stringByAppendingPathComponent:@"sunvox_dll_config.ini"];
    
    // Create empty config file if it doesn't exist
    if (![[NSFileManager defaultManager] fileExistsAtPath:configPath]) {
        [@"" writeToFile:configPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        prnt_debug("🔧 [SUNVOX] Created empty config file at: %s", [configPath UTF8String]);
    }
    #endif
    
    // Initialize SunVox in OFFLINE mode (USER_AUDIO_CALLBACK)
    // This disables SunVox's built-in audio - we'll manage it ourselves via miniaudio
    // This prevents double audio consumption and enables clean recording
    // Rendering, FFI edits and the polling/fade workers use different threads.
    // ONE_THREAD disables the locks those callers rely on.
    uint32_t flags = SV_INIT_FLAG_USER_AUDIO_CALLBACK |
                     SV_INIT_FLAG_AUDIO_FLOAT32;
#if !defined(__APPLE__) && !defined(__ANDROID__)
    // The iOS and Android app both render, edit and prepare samples on different
    // threads. Their existing SunVox slot locks must remain enabled.
    flags |= SV_INIT_FLAG_ONE_THREAD;
#endif
    
    int result = sv_init(NULL, SUNVOX_SAMPLE_RATE, SUNVOX_CHANNELS, flags);
    if (result < 0) {
        prnt_err("❌ [SUNVOX] Failed to initialize SunVox: %d", result);
        return -1;
    }
    
    prnt("✅ [SUNVOX] sv_init succeeded in OFFLINE mode (USER_AUDIO_CALLBACK)");
    
    // Open slot 0 for our project
    result = sv_open_slot(SUNVOX_SLOT);
    if (result < 0) {
        prnt_err("❌ [SUNVOX] Failed to open slot: %d", result);
        sv_deinit();
        return -1;
    }
    
    prnt("✅ [SUNVOX] sv_open_slot succeeded");
    
    // Enable supertracks mode - required for NO_NOTES_OFF flag to work properly
    sv_lock_slot(SUNVOX_SLOT);
    result = sv_enable_supertracks(SUNVOX_SLOT, 1);
    sv_unlock_slot(SUNVOX_SLOT);
    
    if (result == 0) {
        prnt("✅ [SUNVOX] Supertracks mode enabled (required for seamless looping)");
    } else {
        prnt_err("⚠️ [SUNVOX] Failed to enable supertracks mode: %d", result);
        prnt_err("❌ [SUNVOX] Without supertracks, seamless looping will NOT work!");
    }
    
    // Check if SunVox created any default patterns
    int num_pattern_slots = sv_get_number_of_patterns(SUNVOX_SLOT);
    
    int actual_patterns = 0;
    for (int i = 0; i < num_pattern_slots; i++) {
        int lines = sv_get_pattern_lines(SUNVOX_SLOT, i);
        if (lines > 0) {
            actual_patterns++;
            const char* name = sv_get_pattern_name(SUNVOX_SLOT, i);
            int tracks = sv_get_pattern_tracks(SUNVOX_SLOT, i);
            int x = sv_get_pattern_x(SUNVOX_SLOT, i);
            int y = sv_get_pattern_y(SUNVOX_SLOT, i);
            prnt("🔧   Default pattern %d: \"%s\" - %d x %d lines, position (%d, %d)", 
                 i, name ? name : "???", tracks, lines, x, y);
        }
    }
    
    if (actual_patterns > 0) {
        prnt("⚠️ [SUNVOX] WARNING: SunVox created %d default pattern(s)!", actual_patterns);
        prnt_debug("🗑️ [SUNVOX] Deleting default patterns to start clean...");
        
        // Delete all default patterns
        sv_lock_slot(SUNVOX_SLOT);
        for (int i = 0; i < num_pattern_slots; i++) {
            int lines = sv_get_pattern_lines(SUNVOX_SLOT, i);
            if (lines > 0) {
                prnt_debug("🗑️ [SUNVOX] Deleting default pattern %d", i);
                sv_remove_pattern(SUNVOX_SLOT, i);
            }
        }
        sv_unlock_slot(SUNVOX_SLOT);
        
        prnt("✅ [SUNVOX] Deleted all default patterns");
    } else {
        prnt("✅ [SUNVOX] No default patterns, starting clean");
    }
    
    // Initialize arrays
    g_master_reverb_mod = -1;
    g_master_return_amp = -1;
    g_master_delay_mod = g_master_delay_send = -1;
    g_master_delay_settings = {1, 25, 0};
    g_delay_bpm = 120;
    g_master_final_amp = -1;
    g_preview_waits_for_stop = false;
    g_reset_preview_tail_gain = false;
    g_master_gain_mod = g_master_distortion_mod = g_master_clip_mod = -1;
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
        g_layer_send_amp[l] = -1;
        g_layer_delay_mod[l] = g_layer_delay_send[l] = -1;
        g_layer_eq_mod[l] = -1;
        g_layer_post_eq_amp[l] = -1;
        g_layer_gain_mod[l] = g_layer_distortion_mod[l] = g_layer_clip_mod[l] = -1;
        for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
            g_sampler_modules[l][i] = -1; // No module yet
        }
    }
    for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
        g_preview_dry_sampler_modules[i] = -1;
    }
    for (int i = 0; i < MAX_SECTIONS; i++) {
        g_section_patterns[i] = -1; // No pattern yet
    }
    
    // Create per-layer sampler modules.
    sv_lock_slot(SUNVOX_SLOT);
    
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; layer++) {
        for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
            int x = 100 + (i % 8) * 100;
            int y = 100 + (i / 8) * 100 + layer * 360;

            char name[40];
            snprintf(name, sizeof(name), "L%dSampler%d", layer, i);

            int mod_id = sv_new_module(SUNVOX_SLOT, "Sampler", name, x, y, 0);
            if (mod_id < 0) {
                prnt_err("❌ [SUNVOX] Failed to create sampler L%d S%d: %d", layer, i, mod_id);
                sv_unlock_slot(SUNVOX_SLOT);
                sunvox_wrapper_cleanup();
                return -1;
            }
            g_sampler_modules[layer][i] = mod_id;
        }
    }

    // Create dedicated dry samplers for slot preview and connect straight to output.
    // These modules are not part of the layer/master FX graph.
    for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
        int x = 100 + (i % 8) * 100;
        int y = 100 + (i / 8) * 100 + MAX_LAYERS_PER_SECTION * 360 + 140;
        char name[40];
        snprintf(name, sizeof(name), "PreviewDryS%d", i);

        int mod_id = sv_new_module(SUNVOX_SLOT, "Sampler", name, x, y, 0);
        if (mod_id < 0) {
            prnt_err("❌ [SUNVOX] Failed to create dry preview sampler S%d: %d", i, mod_id);
            sv_unlock_slot(SUNVOX_SLOT);
            sunvox_wrapper_cleanup();
            return -1;
        }
        if (sv_connect_module(SUNVOX_SLOT, mod_id, SUNVOX_OUTPUT_MODULE) < 0) {
            prnt_err("❌ [SUNVOX] Failed to connect dry preview sampler S%d to output", i);
            sv_unlock_slot(SUNVOX_SLOT);
            sunvox_wrapper_cleanup();
            return -1;
        }
        g_preview_dry_sampler_modules[i] = mod_id;
    }

    if (connect_master_effect_chain() != 0) {
        sv_unlock_slot(SUNVOX_SLOT);
        sunvox_wrapper_cleanup();
        return -1;
    }
    if (connect_layer_reverb_graph() != 0) {
        sv_unlock_slot(SUNVOX_SLOT);
        sunvox_wrapper_cleanup();
        return -1;
    }
    if (connect_delay_graph() != 0) {
        sv_unlock_slot(SUNVOX_SLOT);
        sunvox_wrapper_cleanup();
        return -1;
    }
    
    sv_unlock_slot(SUNVOX_SLOT);
    
    // Patterns will be created on-demand as sections are added
    // (via sunvox_wrapper_create_section_pattern)
    
    // Set autostop off (patterns will loop automatically)
    sv_set_autostop(SUNVOX_SLOT, 0);

    // Get initial BPM (unused but kept for reference)
    int initial_bpm = sv_get_song_bpm(SUNVOX_SLOT);
    (void)initial_bpm;
    
    // NOTE: Input module removed - mic recording now bypasses SunVox entirely
    // See docs/features/microphone_dual_output_architecture.md for the archived approach
    
    g_engine_generation.fetch_add(1, std::memory_order_release);
    g_sunvox_initialized = 1;
    return 0;
}

// Cleanup SunVox engine
void sunvox_wrapper_cleanup(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    g_engine_generation.fetch_add(1, std::memory_order_release);
    
    prnt("🧹 [SUNVOX] Cleaning up");
    
    // Stop playback
    sv_stop(SUNVOX_SLOT);
    
    // Close slot (this automatically removes all modules including Input)
    sv_close_slot(SUNVOX_SLOT);
    
    // Deinit SunVox
    sv_deinit();
    
    g_sunvox_initialized = 0;

    g_master_effect_module_count = 0;
    
    // Clear section patterns array
    for (int i = 0; i < MAX_SECTIONS; i++) {
        g_section_patterns[i] = -1;
    }
    g_master_reverb_mod = -1;
    g_master_return_amp = -1;
    g_master_delay_mod = g_master_delay_send = -1;
    g_master_final_amp = -1;
    g_master_gain_mod = g_master_distortion_mod = g_master_clip_mod = -1;
    for (int l = 0; l < MAX_LAYERS_PER_SECTION; l++) {
        g_layer_eq_mod[l] = -1;
        g_layer_post_eq_amp[l] = -1;
        g_layer_gain_mod[l] = g_layer_distortion_mod[l] = g_layer_clip_mod[l] = -1;
        g_layer_send_amp[l] = -1;
        g_layer_delay_mod[l] = g_layer_delay_send[l] = -1;
        for (int s = 0; s < MAX_SAMPLE_SLOTS; s++) {
            g_sampler_modules[l][s] = -1;
        }
    }
    for (int s = 0; s < MAX_SAMPLE_SLOTS; s++) {
        g_preview_dry_sampler_modules[s] = -1;
    }
    
    prnt("✅ [SUNVOX] Cleanup complete");
}

// Master EQ band gain (band 0..2, gain 0..512). See MASTER_FX_EQ.
extern "C" void sunvox_wrapper_set_master_eq_band(int band, int gain_0_512) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    if (band < 0 || band > 2) return;
    if (g_master_effect_module_count <= MASTER_FX_EQ) return;
    if (gain_0_512 < 0) gain_0_512 = 0;
    if (gain_0_512 > 512) gain_0_512 = 512;
    int eq_mod = g_master_effect_modules[MASTER_FX_EQ];
    sv_lock_slot(SUNVOX_SLOT);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, eq_mod, band, gain_0_512, 0);
    sv_unlock_slot(SUNVOX_SLOT);
}

extern "C" void sunvox_wrapper_set_final_output_gain(float gain01) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    if (g_master_final_amp < 0) return;
    if (gain01 < 0.0f) gain01 = 0.0f;
    if (gain01 > 1.0f) gain01 = 1.0f;
    int level = (int)(gain01 * 255.0f);
    sv_lock_slot(SUNVOX_SLOT);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, g_master_final_amp, SV_AMP_CTL_VOL, clamp_0_255(level), 0);
    sv_unlock_slot(SUNVOX_SLOT);
}

void sunvox_wrapper_set_master_drive(float gain_db, float distortion) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || g_master_gain_mod < 0 || g_master_distortion_mod < 0 || g_master_clip_mod < 0) return;
    sv_lock_slot(SUNVOX_SLOT);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, g_master_gain_mod, 0, bus_distortion_drive_controller(distortion), 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, g_master_distortion_mod, 2, bus_distortion_controller(distortion), 0);
    sv_set_module_ctl_value_now(SUNVOX_SLOT, g_master_clip_mod, 2, bus_distortion_clip_controller(distortion), 0);
    sv_unlock_slot(SUNVOX_SLOT);
}

static void apply_layer_drive(int section, int layer, MixerControlWriter write = {}) {
    const float distortion = table_state_get_ptr()->section_layer_drive[section][layer].distortion;
    write(g_layer_gain_mod[layer], 0, bus_distortion_drive_controller(distortion));
    write(g_layer_distortion_mod[layer], 2, bus_distortion_controller(distortion));
    write(g_layer_clip_mod[layer], 2, bus_distortion_clip_controller(distortion));
}

void sunvox_wrapper_apply_section_layer_drive(int section) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || section < 0 || section >= table_get_sections_count()) return;
    sv_lock_slot(SUNVOX_SLOT);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
        apply_layer_drive(section, layer);
    sv_unlock_slot(SUNVOX_SLOT);
}

// Compatibility shim: maps master reverb control to every layer's send amp.
extern "C" void sunvox_wrapper_set_master_reverb(float wet01) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    if (wet01 < 0.0f) wet01 = 0.0f;
    if (wet01 > 1.0f) wet01 = 1.0f;
    const int send = (int)(wet01 * 255.0f);
    sv_lock_slot(SUNVOX_SLOT);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; layer++) {
        set_layer_send_level(layer, send);
    }
    sv_unlock_slot(SUNVOX_SLOT);
}

// Per-section `room` and `damp` in table state are intentionally ignored at
// runtime: the shared master Reverb is configured once at init (see
// connect_layer_reverb_graph). Only the per-layer send amp is section-scoped.
void sunvox_wrapper_apply_section_layer_reverb(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    sv_lock_slot(SUNVOX_SLOT);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; layer++) {
        int send_target = table_get_section_layer_reverb_send(section_index, layer);
        set_layer_send_level(layer, send_target);
    }
    sv_unlock_slot(SUNVOX_SLOT);
}

void sunvox_wrapper_apply_section_layer_delay(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || section_index < 0 || section_index >= MAX_SECTIONS) return;
    sv_lock_slot(SUNVOX_SLOT);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
        apply_delay_bus(g_layer_delay_mod[layer], g_layer_delay_send[layer],
            table_get_section_layer_delay(section_index, layer));
    sv_unlock_slot(SUNVOX_SLOT);
}

void sunvox_wrapper_set_master_delay(DelaySettings settings) {
    NativeStateLock state_lock(native_state_mutex());
    g_master_delay_settings = settings;
    if (!g_sunvox_initialized) return;
    sv_lock_slot(SUNVOX_SLOT);
    apply_delay_bus(g_master_delay_mod, g_master_delay_send, settings);
    sv_unlock_slot(SUNVOX_SLOT);
}

static void apply_layer_eq(int section, int layer, MixerControlWriter write = {}) {
    const int eq = g_layer_eq_mod[layer];
    if (eq < 0) return;
    for (int band = 0; band < 3; ++band)
        write(eq, band, db_to_sunvox_eq_gain512(table_get_section_layer_eq_band_db(section, layer, band)));
}

void sunvox_wrapper_apply_section_layer_eq(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    if (section_index < 0 || section_index >= MAX_SECTIONS) return;
    sv_lock_slot(SUNVOX_SLOT);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
        apply_layer_eq(section_index, layer);
    sv_unlock_slot(SUNVOX_SLOT);
}

void sunvox_wrapper_apply_section_layer_volume(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    if (section_index < 0 || section_index >= MAX_SECTIONS) return;
    sv_lock_slot(SUNVOX_SLOT);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; layer++) {
        int level = table_get_section_layer_volume(section_index, layer);
        set_layer_volume_level(layer, level);
    }
    sv_unlock_slot(SUNVOX_SLOT);
    sunvox_wrapper_apply_section_layer_drive(section_index);
}

// Keep the shared Reverb and each Delay's history live across the handoff.
static void apply_section_mixer_locked(int section, MixerControlWriter write = {}) {
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
        set_layer_send_level(layer, table_get_section_layer_reverb_send(section, layer), write);
        apply_delay_bus(g_layer_delay_mod[layer], g_layer_delay_send[layer],
            table_get_section_layer_delay(section, layer), write);
        set_layer_volume_level(layer, table_get_section_layer_volume(section, layer), write);
        apply_layer_drive(section, layer, write);
        apply_layer_eq(section, layer, write);
    }
}

void sunvox_wrapper_apply_section_mixer(int section) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || section < 0 || section >= table_get_sections_count()) return;
    sv_lock_slot(SUNVOX_SLOT);
    apply_section_mixer_locked(section);
    sv_unlock_slot(SUNVOX_SLOT);
}

extern "C" void hypnopitch_song_section_mixer(int next_pattern, void* context,
        void (*set_control)(void*, int, int, int)) {
    // The renderer already owns the slot. Table writes and graph edits use
    // that same exclusion, so this path can read them without control ownership.
    if (!g_sunvox_initialized || !g_song_mode) return;
    const int section = sunvox_wrapper_section_for_pattern(next_pattern);
    if (section < 0) return;
    apply_section_mixer_locked(section, {context, set_control});
}

int sunvox_wrapper_mixer_section(int selected_section) {
    if (g_sunvox_initialized && g_song_mode && sv_end_of_song(SUNVOX_SLOT) == 0) {
        const int rendered_section = table_get_section_at_step(sv_get_render_line(SUNVOX_SLOT));
        if (rendered_section >= 0) return rendered_section;
    }
    return selected_section;
}

// Load a sample into a SunVox sampler module
int sunvox_wrapper_load_sample(int sample_slot, const char* file_path) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) {
        prnt_err("❌ [SUNVOX] Not initialized");
        return -1;
    }
    
    if (sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [SUNVOX] Invalid sample slot: %d", sample_slot);
        return -1;
    }
    
    prnt_debug("📂 [SUNVOX] Loading sample %d: %s", sample_slot, file_path);
    
    // Even a partial/failed replacement invalidates the old resident identity.
    sample_bank_invalidate_resident_sampler(sample_slot);
    // Lock slot for sample loading
    sv_lock_slot(SUNVOX_SLOT);

    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; layer++) {
        int mod_id = get_sampler_module_for_layer_slot(layer, sample_slot);
        if (mod_id < 0) {
            sv_unlock_slot(SUNVOX_SLOT);
            prnt_err("❌ [SUNVOX] No sampler module for layer=%d slot=%d", layer, sample_slot);
            return -1;
        }

        // Load sample into each layer clone (sample_slot -1 means replace entire sampler)
        int result = sunvox_load_timed_sample(SUNVOX_SLOT, mod_id, file_path, -1);
        if (result < 0) {
            sv_unlock_slot(SUNVOX_SLOT);
            prnt_err("❌ [SUNVOX] Failed to load sample into sampler L%d S%d: %d", layer, sample_slot, result);
            return -1;
        }

        // Force one-shot playback for imported loops.
        const int kSamplerParLoopType = 2;
        const int kMaxSamplesPerSamplerModule = 128;
        for (int s = 0; s < kMaxSamplesPerSamplerModule; s++) {
            sv_sampler_par(SUNVOX_SLOT, mod_id, s, kSamplerParLoopType, 0, 1);
        }

        sv_set_module_ctl_value_now(SUNVOX_SLOT, mod_id, 4, 256, 0);
    }

    // Mirror sample into dry preview sampler so slot preview bypasses all FX.
    int dry_mod_id = get_preview_dry_sampler_for_slot(sample_slot);
    if (dry_mod_id < 0) {
        sv_unlock_slot(SUNVOX_SLOT);
        prnt_err("❌ [SUNVOX] No dry preview sampler for slot=%d", sample_slot);
        return -1;
    }
    int dry_result = sunvox_load_timed_sample(SUNVOX_SLOT, dry_mod_id, file_path, -1);
    if (dry_result < 0) {
        sv_unlock_slot(SUNVOX_SLOT);
        prnt_err("❌ [SUNVOX] Failed to load sample into dry preview sampler S%d: %d", sample_slot, dry_result);
        return -1;
    }
    const int kSamplerParLoopType = 2;
    const int kMaxSamplesPerSamplerModule = 128;
    for (int s = 0; s < kMaxSamplesPerSamplerModule; s++) {
        sv_sampler_par(SUNVOX_SLOT, dry_mod_id, s, kSamplerParLoopType, 0, 1);
    }
    sv_set_module_ctl_value_now(SUNVOX_SLOT, dry_mod_id, 4, 256, 0);
    
    sv_unlock_slot(SUNVOX_SLOT);
    
    prnt("✅ [SUNVOX] Loaded sample %d into %d layer samplers", sample_slot, MAX_LAYERS_PER_SECTION);
    return 0;
}

// Unload a sample from a SunVox sampler module
int sunvox_wrapper_load_unused_sample(int sample_slot, const char* file_path) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS - 1 ||
        sample_bank_is_loaded(sample_slot)) return -1;
    sample_bank_invalidate_resident_sampler(sample_slot);
    auto configure = [](int module) {
        const int lock = sunvox_wrapper_lock_state();
        // Match the ordinary importer even for WAVs carrying loop metadata.
        for (int sample = 0; sample < 128; ++sample)
            sv_sampler_par(SUNVOX_SLOT, module, sample, 2, 0, 1);
        sv_set_module_ctl_value_now(SUNVOX_SLOT, module, 4, 256, 0);
        sunvox_wrapper_unlock_state(lock);
    };
    // Modules and graph were allocated at init. Each Sampler protects its own
    // chunk loading with a mutex; rendering try-locks that *unused* module.
    // Decode the sample without holding the global slot lock.
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
        int module = get_sampler_module_for_layer_slot(layer, sample_slot);
        if (module < 0 || sunvox_load_timed_sample(SUNVOX_SLOT, module, file_path, -1) < 0) return -1;
        configure(module);
    }
    int preview = get_preview_dry_sampler_for_slot(sample_slot);
    if (preview < 0 || sunvox_load_timed_sample(SUNVOX_SLOT, preview, file_path, -1) < 0) return -1;
    configure(preview);
    return 0;
}

static int configure_mic_sample_region_locked(int sample_slot, int start_frame,
        int frame_count, bool enabled) {
    if (sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS - 1 ||
        start_frame < 0 || frame_count <= 0 || start_frame > INT_MAX - frame_count) return -1;
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
        const int module = get_sampler_module_for_layer_slot(layer, sample_slot);
        if (module < 0) return -1;
        if (enabled) {
            sv_sampler_par(SUNVOX_SLOT, module, 0, 1, 0, 1);
            sv_sampler_par(SUNVOX_SLOT, module, 0, 0, start_frame, 1);
            sv_sampler_par(SUNVOX_SLOT, module, 0, 1, frame_count, 1);
            sv_sampler_par(SUNVOX_SLOT, module, 0, 8, start_frame, 1);
        }
        if (sv_sampler_par(SUNVOX_SLOT, module, 0, 2, enabled ? 1 : 0, 1) < 0) return -1;
    }
    return 0;
}

static int configure_mic_sample_loop_locked(int sample_slot, int total_frames, bool enabled) {
    return configure_mic_sample_region_locked(sample_slot, 0, total_frames, enabled);
}

// Caller owns the SunVox slot lock. A Song take can share one physical sample
// across sections, while Loop mode needs only the selected section's range.
static void refresh_mic_regions_locked(int song_mode, int current_section) {
    int starts[MAX_SAMPLE_SLOTS]{}, frames[MAX_SAMPLE_SLOTS]{};
    bool found[MAX_SAMPLE_SLOTS]{};
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS - 1; ++slot) {
        const Sample* sample = sample_bank_get_sample(slot);
        if (!sample || !sample->loaded || sample->mic_mode != 2 || sample->mic_total_frames <= 0)
            continue;
        frames[slot] = sample->mic_total_frames;
    }
    // Find each slot's first anchor in one scan, rather than scanning the
    // complete section again for every loaded mic slot while audio is excluded.
    if (!song_mode && current_section >= 0 && current_section < table_get_sections_count()) {
        const int start = table_get_section_start_step(current_section);
        const int end = start + table_get_section_step_count(current_section);
        for (int row = start; row < end; ++row) {
            for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
                const Cell* cell = table_get_cell(row, col);
                const int slot = cell ? cell->sample_slot : -1;
                if (slot >= 0 && slot < MAX_SAMPLE_SLOTS - 1 && frames[slot] > 0 &&
                    !found[slot] && cell->mic_pass_count > 0 && cell->mic_section_frames > 0) {
                    starts[slot] = cell->mic_start_frame;
                    frames[slot] = cell->mic_section_frames;
                    found[slot] = true;
                }
            }
        }
    }
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS - 1; ++slot)
        if (frames[slot] > 0)
            configure_mic_sample_region_locked(slot, starts[slot], frames[slot], !song_mode);
}

int sunvox_wrapper_configure_mic_sample_loop(int sample_slot, int total_frames, int enabled) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return -1;
    sv_lock_slot(SUNVOX_SLOT);
    const int result = configure_mic_sample_loop_locked(sample_slot, total_frames, enabled != 0);
    sv_unlock_slot(SUNVOX_SLOT);
    return result;
}

// Only used after the native table confirms that no cell references the slot.
// Retire any lingering voice before a worker later replaces its sample chunks.
void sunvox_wrapper_retire_unused_sample(int sample_slot) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS - 1) return;
    sv_lock_slot(SUNVOX_SLOT);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer) {
        const int module = g_sampler_modules[layer][sample_slot];
        if (module >= 0) sv_send_event(SUNVOX_SLOT, 0, NOTECMD_CLEAN_MODULE, 0, module + 1, 0, 0);
    }
    const int preview = get_preview_dry_sampler_for_slot(sample_slot);
    if (preview >= 0) sv_send_event(SUNVOX_SLOT, 0, NOTECMD_CLEAN_MODULE, 0, preview + 1, 0, 0);
    sv_unlock_slot(SUNVOX_SLOT);
}

void sunvox_wrapper_unload_sample(int sample_slot) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    if (sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS) {
        return;
    }
    sunvox_preview_stop_slot(sample_slot);

    // SunVox public API does not expose sampler sample-count/remove functions.
    // Keep this as a lightweight logical unload; the next load replaces sampler content.
    prnt_debug("🗑️ [SUNVOX] Logical unload for sample %d (content replaced on next load)", sample_slot);
}

int sunvox_wrapper_sample_is_idle(int slot) {
    NativeStateLock state_lock(native_state_mutex());
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) return 0;
    if (!g_sunvox_initialized) return 1;
    const int lock = sunvox_wrapper_lock_state();
    bool idle = true;
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
        if (sv_sampler_has_active_voices(SUNVOX_SLOT, g_sampler_modules[layer][slot]) != 0) idle = false;
    if (sv_sampler_has_active_voices(SUNVOX_SLOT, g_preview_dry_sampler_modules[slot]) != 0) idle = false;
    sunvox_wrapper_unlock_state(lock);
    return idle;
}

void sunvox_wrapper_remap_sample_resources(const int* source) {
    int modules[MAX_LAYERS_PER_SECTION][MAX_SAMPLE_SLOTS], previews[MAX_SAMPLE_SLOTS];
    for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) {
        for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
            modules[layer][slot] = g_sampler_modules[layer][source[slot]];
        previews[slot] = g_preview_dry_sampler_modules[source[slot]];
    }
    memcpy(g_sampler_modules, modules, sizeof(modules));
    memcpy(g_preview_dry_sampler_modules, previews, sizeof(previews));
}

// Drop a deleted lane's render cache too. A surviving copy in another section
// or column keeps its own state and sample resources.
static void reconcile_subtrack_anchor_locked(int section, int col) {
    const int start = table_get_section_start_step(section);
    const int end = start + table_get_section_step_count(section);
    for (int row = start; row < end; ++row) {
        const Cell* cell = table_get_cell(row, col);
        const Sample* sample = cell && cell->sample_slot >= 0
            ? sample_bank_get_sample(cell->sample_slot) : nullptr;
        if (sample && sample->loaded && sample->mic_mode == 2) return;
    }
    g_subtrack_started[section][col].store(false, std::memory_order_release);
    if (g_song_mode && g_song_subtrack_section.load(std::memory_order_acquire) == section &&
        g_song_subtrack_active_slot[col].load(std::memory_order_acquire) >= 0) {
        g_song_subtrack_restart[col].store(true, std::memory_order_release);
        g_song_subtrack_active_slot[col].store(-1, std::memory_order_release);
    }
}

// Sync single cell to SunVox pattern
void sunvox_wrapper_sync_cell(int step, int col) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    // Find which section this step belongs to
    int section_index = table_get_section_at_step(step);
    if (section_index < 0 || section_index >= MAX_SECTIONS) {
        prnt_err("❌ [SUNVOX] Invalid section index for step %d", step);
        return;
    }
    
    int pat_id = g_section_patterns[section_index];
    if (pat_id < 0) {
        prnt_err("❌ [SUNVOX] Pattern doesn't exist for section %d (step %d) - was playback_init() called?", 
                 section_index, step);
        return;
    }
    
    // Convert global step to local line within section
    int section_start = table_get_section_start_step(section_index);
    int local_line = step - section_start;
    
    Cell* cell = table_get_cell(step, col);
    if (!cell) return;
    
    sv_lock_slot(SUNVOX_SLOT);
    
    // Keep muted notes on the timeline: their running voices are smoothly
    // gated by the Sampler so unmute can resume at the correct position.
    if (cell->sample_slot >= 0 && cell->sample_slot < MAX_SAMPLE_SLOTS) {
        // Cell has a sample - write note event
        int layer = table_get_layer_for_col(section_index, col);
        int mod_id = get_sampler_module_for_layer_slot(layer, cell->sample_slot);
        if (mod_id >= 0) {
            // Resolve volume from cell or sample settings
            float volume = cell->settings.volume;
            if (volume == DEFAULT_CELL_VOLUME) {
                Sample* s = sample_bank_get_sample(cell->sample_slot);
                volume = (s && s->loaded) ? s->settings.volume : 1.0f;
            }
            
            // Convert volume (0..1) to velocity (1..128)
            int velocity = (int)(volume * 128.0f);
            if (velocity < 1) velocity = 1;
            if (velocity > 128) velocity = 128;

            // Resolve pitch from cell or sample settings
            float pitch = cell->settings.pitch;
            if (pitch == DEFAULT_CELL_PITCH) {
                Sample* s = sample_bank_get_sample(cell->sample_slot);
                pitch = (s && s->loaded) ? s->settings.pitch : 1.0f;
            }

            // Guard against non-positive pitch values for log2f
            if (pitch <= 0.0f) {
                pitch = 1.0f;
            }

            // Convert pitch ratio to semitones
            int final_note = sunvox_sample_note(pitch);
            
            // Get sample offset from sample bank (if any)
            int offset_frames = 0;
            Sample* sample = sample_bank_get_sample(cell->sample_slot);
            if (sample && sample->loaded) {
                offset_frames = sample->offset_frames;
            }

            uint16_t pan_ctl = 0;
            uint16_t pan_ctl_val = 0;
            const int has_pan = encode_cell_pan_controller(cell->settings.pan, &pan_ctl, &pan_ctl_val);
            
            // Use offset-aware event setter if offset is non-zero
            if (offset_frames > 0) {
                if (has_pan) {
                    prnt_debug("🎚️ [SUNVOX] Ignoring cell pan for offset row [section=%d, line=%d, col=%d]; sample offset keeps the single controller slot",
                        section_index, local_line, col);
                }
                // Unlock before calling the offset function (it locks internally)
                sv_unlock_slot(SUNVOX_SLOT);
                sunvox_wrapper_set_pattern_event_with_offset(
                    pat_id, col, local_line, final_note, velocity,
                    cell->sample_slot, offset_frames  // Pass sample slot, not mod_id
                );
                sv_lock_slot(SUNVOX_SLOT);
                prnt_debug("📝 [SUNVOX] Set pattern event with offset [section=%d, line=%d, col=%d]: note=%d, vel=%d, slot=%d, offset=%d",
                     section_index, local_line, col, final_note, velocity, cell->sample_slot, offset_frames);
            } else {
                // Regular event without offset
                int result = sv_set_pattern_event(
                    SUNVOX_SLOT,
                    pat_id,              // section's pattern
                    col,                 // track
                    local_line,          // line within pattern
                    final_note,          // note
                    velocity,            // velocity
                    mod_id + 1,          // module (1-indexed)
                    pan_ctl,
                    pan_ctl_val
                );
                
                if (result == 0) {
                    prnt_debug("📝 [SUNVOX] Set pattern event [section=%d, line=%d, col=%d]: note=%d, vel=%d, mod=%d",
                         section_index, local_line, col, final_note, velocity, mod_id + 1);
                } else {
                    prnt_err("❌ [SUNVOX] Failed to set pattern event: %d", result);
                }
            }
        }
    } else {
        // Empty cell - clear event
        sv_set_pattern_event(
            SUNVOX_SLOT,
            pat_id,
            col,
            local_line,
            0, 0, 0, 0, 0
        );
    }
    
    if (cell->sample_slot < 0) reconcile_subtrack_anchor_locked(section_index, col);
    sv_unlock_slot(SUNVOX_SLOT);
}

// Set pattern event with sample offset effects (09xx coarse, 07xx fine)
// This enables precise sample positioning with sub-step accuracy
// Accepts sample_slot instead of mod_id, looks up the module internally
void sunvox_wrapper_set_pattern_event_with_offset(
    int pat_id, 
    int track, 
    int line, 
    int note,
    int velocity, 
    int sample_slot,  // Changed: now accepts sample slot, not module ID
    int offset_frames
) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    // Look up the module ID for this sample slot
    if (sample_slot < 0 || sample_slot >= MAX_SAMPLE_SLOTS) {
        prnt_err("❌ [SUNVOX] Invalid sample slot for offset: %d", sample_slot);
        return;
    }
    
    int section_index = 0;
    for (int s = 0; s < MAX_SECTIONS; s++) {
        if (g_section_patterns[s] == pat_id) {
            section_index = s;
            break;
        }
    }
    int layer = table_get_layer_for_col(section_index, track);
    int mod_id = get_sampler_module_for_layer_slot(layer, sample_slot);
    if (mod_id < 0) {
        prnt_err("❌ [SUNVOX] No sampler module for slot %d", sample_slot);
        return;
    }
    
    // Split offset into coarse and fine components
    // Coarse (09xx): multiplied by 256 internally by SunVox
    // Fine (07xx): direct frame count (0-255)
    int coarse = offset_frames / 256;
    int fine = offset_frames % 256;
    
    // Clamp to valid ranges (0-255 for both)
    if (coarse > 255) coarse = 255;
    if (fine > 255) fine = 255;
    
    sv_lock_slot(SUNVOX_SLOT);
    
    // Set main note with coarse offset (effect 09xx)
    if (coarse > 0) {
        sv_set_pattern_event(
            SUNVOX_SLOT, pat_id, track, line,
            note, velocity, mod_id + 1,
            0x0900, // Effect 09 (coarse offset)
            coarse  // Multiplied by 256 internally
        );
        prnt_debug("🎯 [SUNVOX] Set note with coarse offset 09%02X at line=%d track=%d slot=%d mod=%d", 
                   coarse, line, track, sample_slot, mod_id);
    } else {
        // No offset, just regular note
        sv_set_pattern_event(
            SUNVOX_SLOT, pat_id, track, line,
            note, velocity, mod_id + 1, 0, 0
        );
    }
    
    // Set fine offset on next track if needed and available
    if (fine > 0 && track + 1 < table_get_max_cols()) {
        sv_set_pattern_event(
            SUNVOX_SLOT, pat_id, track + 1, line,
            0, 0, mod_id + 1, // Same module, no note
            0x0700, // Effect 07 (fine offset)
            fine
        );
        prnt_debug("🎯 [SUNVOX] Set fine offset 07%02X at line=%d track=%d", fine, line, track + 1);
    }
    
    sv_unlock_slot(SUNVOX_SLOT);
    
    prnt_debug("🎯 [SUNVOX] Set event with offset: slot=%d mod=%d line=%d frames=%d (coarse=%d, fine=%d)",
               sample_slot, mod_id, line, offset_frames, coarse, fine);
}

// Sync entire table to SunVox pattern
// Create a pattern for a section
int sunvox_wrapper_create_section_pattern(int section_index, int section_length) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return -1;
    if (section_index < 0 || section_index >= MAX_SECTIONS) return -1;
    
    // Check if pattern already exists - if so, just resize it seamlessly
    int existing_pat_id = g_section_patterns[section_index];
    if (existing_pat_id >= 0) {
        // Pattern exists - resize it instead of recreating
        sv_lock_slot(SUNVOX_SLOT);
        
        int max_cols = table_get_max_cols();
        int old_lines = sv_get_pattern_lines(SUNVOX_SLOT, existing_pat_id);
        int result = sv_set_pattern_size(SUNVOX_SLOT, existing_pat_id, max_cols, section_length);
        
        // CRITICAL FIX: Verify the resize actually worked by reading back the size
        int actual_lines = sv_get_pattern_lines(SUNVOX_SLOT, existing_pat_id);
        int actual_tracks = sv_get_pattern_tracks(SUNVOX_SLOT, existing_pat_id);
        
        if (result == 0 && actual_lines == section_length && actual_tracks == max_cols) {
            prnt("📏 [SUNVOX] Resized existing pattern %d for section %d from %d to %d lines (seamless, verified)", 
                 existing_pat_id, section_index, old_lines, section_length);
            
            // Sync the section data to the resized pattern
            sunvox_wrapper_sync_section(section_index);
            
            sv_unlock_slot(SUNVOX_SLOT);
            
            // SEAMLESS FIX: Update timeline positions without stopping playback
            sunvox_wrapper_update_timeline_seamless(section_index);
            
            return 0;
        } else {
            prnt_err("❌ [SUNVOX] Pattern resize FAILED verification: result=%d, expected %dx%d, got %dx%d", 
                     result, max_cols, section_length, actual_tracks, actual_lines);
            prnt_err("❌ [SUNVOX] sv_set_pattern_size() returned success but pattern wasn't actually resized!");
            prnt_err("❌ [SUNVOX] Falling back to pattern recreation to ensure correct size");
            sv_unlock_slot(SUNVOX_SLOT);
            // Fall through to recreation logic
        }
    }
    
    // Pattern doesn't exist or resize failed - create new one
    // The engine stop command may still be queued during a control edit.
    // Resume only when the app transport still intends to play.
    int was_playing = playback_get_mic_state().is_playing;
    
    // If pattern already exists, remove it first (this is the fallback case)
    if (g_section_patterns[section_index] >= 0) {
        sunvox_wrapper_remove_section_pattern(section_index);
    }
    
    sv_lock_slot(SUNVOX_SLOT);
    
    int max_cols = table_get_max_cols();
    
    char name[32];
    snprintf(name, sizeof(name), "Section%d", section_index);
    
    
    int pat_id = sv_new_pattern(
        SUNVOX_SLOT,
        -1,              // clone = -1 (create new)
        0,               // x position (will be set via timeline)
        section_index,   // y position (for visual ordering)
        max_cols,        // tracks = columns
        section_length,  // lines = section length
        0,               // icon seed
        name             // name
    );
    
    if (pat_id < 0) {
        prnt_err("❌ [SUNVOX] Failed to create pattern for section %d: %d", section_index, pat_id);
        sv_unlock_slot(SUNVOX_SLOT);
        return -1;
    }
    
    g_section_patterns[section_index] = pat_id;
    
    // Verify pattern was created with correct size
    int actual_lines = sv_get_pattern_lines(SUNVOX_SLOT, pat_id);
    int actual_tracks = sv_get_pattern_tracks(SUNVOX_SLOT, pat_id);
    
    prnt("✅ [SUNVOX] Created pattern %d for section %d (requested: %d x %d, actual: %d x %d)", 
         pat_id, section_index, max_cols, section_length, actual_tracks, actual_lines);
    
    // Force pattern size if SunVox rounded it
    if (actual_lines != section_length || actual_tracks != max_cols) {
        prnt("⚠️ [SUNVOX] Pattern size mismatch, forcing to %d x %d", max_cols, section_length);
        sv_set_pattern_size(SUNVOX_SLOT, pat_id, max_cols, section_length);
        
        // Verify again
        actual_lines = sv_get_pattern_lines(SUNVOX_SLOT, pat_id);
        actual_tracks = sv_get_pattern_tracks(SUNVOX_SLOT, pat_id);
    }
    
    sv_unlock_slot(SUNVOX_SLOT);
    
    // CRITICAL FIX: Set NO_NOTES_OFF flag to prevent samples from being cut off at loop boundary
    // This allows seamless looping - notes continue playing when pattern wraps around
    sv_lock_slot(SUNVOX_SLOT);
    int result = sv_pattern_set_flags(SUNVOX_SLOT, pat_id, SV_PATTERN_FLAG_NO_NOTES_OFF, 1);
    sv_unlock_slot(SUNVOX_SLOT);
    
    if (result == 0) {
        prnt("✅ [SUNVOX] Set NO_NOTES_OFF flag on pattern %d for seamless looping", pat_id);
    } else {
        prnt_err("❌ [SUNVOX] Failed to set NO_NOTES_OFF flag on pattern %d (error: %d)", pat_id, result);
    }
    
    // Sync section content to pattern
    sunvox_wrapper_sync_section(section_index);
    
    
    // Update timeline (unless we're already updating it - prevent recursion)
    if (!g_updating_timeline) {
        sunvox_wrapper_update_timeline();
        
        // If playback was active, restart it to apply new timeline
        // Note: This only happens when a pattern is recreated, not resized
        if (was_playing) {
            prnt_debug("🔄 [SUNVOX] Restarting playback to apply new pattern (pattern was recreated)");
            sv_stop(SUNVOX_SLOT);
            sv_rewind(SUNVOX_SLOT, 0);
            sv_play(SUNVOX_SLOT);
        }
    }
    
    return 0;
}

// Remove a pattern for a section
void sunvox_wrapper_remove_section_pattern(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    if (section_index < 0 || section_index >= MAX_SECTIONS) return;
    
    int pat_id = g_section_patterns[section_index];
    if (pat_id < 0) return; // No pattern to remove
    
    sv_lock_slot(SUNVOX_SLOT);
    sv_remove_pattern(SUNVOX_SLOT, pat_id);
    sv_unlock_slot(SUNVOX_SLOT);
    
    g_section_patterns[section_index] = -1;
    prnt_debug("🗑️ [SUNVOX] Removed pattern for section %d", section_index);
    
    // Update timeline
    sunvox_wrapper_update_timeline();
}

// Reset ALL SunVox patterns (used before import to ensure clean state)
void sunvox_wrapper_reset_all_patterns(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    prnt_debug("🔄 [SUNVOX] === RESETTING ALL PATTERNS ===");
    
    // Stop playback first
    sv_stop(SUNVOX_SLOT);
    sv_rewind(SUNVOX_SLOT, 0);
    
    // Lock before removing all patterns
    sv_lock_slot(SUNVOX_SLOT);
    
    // Get number of pattern slots
    int num_pattern_slots = sv_get_number_of_patterns(SUNVOX_SLOT);
    prnt_debug("🔍 [SUNVOX] Found %d pattern slots", num_pattern_slots);
    
    // Remove all existing patterns
    int removed_count = 0;
    for (int i = 0; i < num_pattern_slots; i++) {
        int lines = sv_get_pattern_lines(SUNVOX_SLOT, i);
        if (lines > 0) {
            prnt_debug("🗑️ [SUNVOX] Removing pattern %d (%d lines)", i, lines);
            sv_remove_pattern(SUNVOX_SLOT, i);
            removed_count++;
        }
    }
    
    sv_unlock_slot(SUNVOX_SLOT);
    
    // Clear all section pattern mappings
    for (int i = 0; i < MAX_SECTIONS; i++) {
        g_section_patterns[i] = -1;
    }
    
    // Reset SunVox state variables
    g_song_mode = 0; // Loop mode
    g_current_section = 0;
    
    prnt("✅ [SUNVOX] Reset complete: removed %d patterns, cleared all mappings", removed_count);
}

// Sync entire section to its pattern
void sunvox_wrapper_sync_section(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) {
        prnt_err("❌ [SUNVOX] Cannot sync section %d - SunVox not initialized", section_index);
        return;
    }
    if (section_index < 0 || section_index >= MAX_SECTIONS) {
        prnt_err("❌ [SUNVOX] Invalid section index: %d", section_index);
        return;
    }
    
    int pat_id = g_section_patterns[section_index];
    if (pat_id < 0) {
        prnt_err("❌ [SUNVOX] Cannot sync section %d - pattern doesn't exist (pat_id=%d)", 
                 section_index, pat_id);
        return; // Pattern doesn't exist
    }
    
    int section_start = table_get_section_start_step(section_index);
    int section_length = table_get_section_step_count(section_index);
    int max_cols = table_get_max_cols();
    
    prnt_debug("🔄 [SUNVOX] Syncing section %d (start=%d, length=%d, pat_id=%d)", 
         section_index, section_start, section_length, pat_id);
    
    int synced_cells = 0;
    int empty_cells = 0;
    
    for (int local_line = 0; local_line < section_length; local_line++) {
        int global_step = section_start + local_line;
        for (int col = 0; col < max_cols; col++) {
            // Sync this cell
            Cell* cell = table_get_cell(global_step, col);
            
            sv_lock_slot(SUNVOX_SLOT);

            // Muted notes remain scheduled; the per-voice render gate controls audibility.
            if (!cell || cell->sample_slot < 0) {
                // Empty cell - clear pattern event
                sv_set_pattern_event(SUNVOX_SLOT, pat_id, col, local_line, 
                                    0, 0, 0, 0, 0);
                empty_cells++;
            } else {
                // Set note event
                int layer = table_get_layer_for_col(section_index, col);
                int mod_id = get_sampler_module_for_layer_slot(layer, cell->sample_slot);
                if (mod_id >= 0) {
                    synced_cells++;
                    float volume = (cell->settings.volume == DEFAULT_CELL_VOLUME) 
                        ? sample_bank_get_sample(cell->sample_slot)->settings.volume 
                        : cell->settings.volume;
                    int velocity = (int)(volume * 128.0f);
                    if (velocity < 1) velocity = 1;
                    if (velocity > 128) velocity = 128;
                    
                    // Resolve pitch
                    float pitch = (cell->settings.pitch == DEFAULT_CELL_PITCH)
                        ? sample_bank_get_sample(cell->sample_slot)->settings.pitch
                        : cell->settings.pitch;
                    
                    // Guard for log2f
                    if (pitch <= 0.0f) {
                        pitch = 1.0f;
                    }
                    // Convert pitch ratio to semitones
                    int final_note = sunvox_sample_note(pitch);

                    int offset_frames = 0;
                    Sample* sample = sample_bank_get_sample(cell->sample_slot);
                    if (sample && sample->loaded) {
                        offset_frames = sample->offset_frames;
                    }

                    uint16_t pan_ctl = 0;
                    uint16_t pan_ctl_val = 0;
                    const int has_pan = encode_cell_pan_controller(cell->settings.pan, &pan_ctl, &pan_ctl_val);

                    if (offset_frames > 0) {
                        if (has_pan) {
                            prnt_debug("🎚️ [SUNVOX] Ignoring cell pan for offset row [section=%d, line=%d, col=%d]; sample offset keeps the single controller slot",
                                section_index, local_line, col);
                        }
                        sv_unlock_slot(SUNVOX_SLOT);
                        sunvox_wrapper_set_pattern_event_with_offset(
                            pat_id, col, local_line, final_note, velocity,
                            cell->sample_slot, offset_frames
                        );
                        sv_lock_slot(SUNVOX_SLOT);
                    } else {
                        sv_set_pattern_event(
                            SUNVOX_SLOT, 
                            pat_id, 
                            col, 
                            local_line, 
                            final_note,        // note
                            velocity,          // velocity
                            mod_id + 1,        // module
                            pan_ctl,
                            pan_ctl_val
                        );
                    }
                } else {
                    // Cell has data but module doesn't exist
                    prnt_err("⚠️ [SUNVOX] Cell [%d, %d] slot=%d but module doesn't exist (mod_id=%d)", 
                             global_step, col, cell->sample_slot, mod_id);
                }
            }
            
            sv_unlock_slot(SUNVOX_SLOT);
        }
    }
    
    sv_lock_slot(SUNVOX_SLOT);
    for (int col = 0; col < max_cols; ++col)
        reconcile_subtrack_anchor_locked(section_index, col);
    sv_unlock_slot(SUNVOX_SLOT);
    prnt("✅ [SUNVOX] Section %d sync complete: %d notes synced, %d cells cleared", 
         section_index, synced_cells, empty_cells);
}

static bool prepare_pattern_events(MicPreparedPublication& prepared,
    const TableState& table, const SampleBankState& bank, const PreparedSampleRestore* resources = nullptr) {
    if (!g_sunvox_initialized || prepared.section < 0 || prepared.section >= MAX_SECTIONS ||
        prepared.replacement.size() != (size_t)prepared.rows * prepared.cols) return false;
    if (prepared.pattern < 0) return false;
    prepared.events.assign(prepared.replacement.size(), MicPatternEvent{});
    for (int line = 0; line < prepared.rows; ++line) {
        for (int col = 0; col < prepared.cols; ++col) {
            const size_t index = (size_t)line * prepared.cols + col;
            const Cell& cell = prepared.replacement[index];
            MicPatternEvent& event = prepared.events[index];
            // Match normal section sync, including clearing a previous row's
            // fine-offset event when this column's own cell is encoded.
            event = {};
            int layer = 0, local_col = col;
            while (layer < MAX_LAYERS_PER_SECTION && local_col >= table.layers[prepared.section][layer].len) {
                local_col -= table.layers[prepared.section][layer].len;
                ++layer;
            }
            if (cell.sample_slot < 0 || cell.sample_slot >= MAX_SAMPLE_SLOTS ||
                layer >= MAX_LAYERS_PER_SECTION) continue;
            const int physical_slot = resources ? resources->source[cell.sample_slot] : cell.sample_slot;
            const int module = get_sampler_module_for_layer_slot(layer, physical_slot);
            if (module < 0) return false;
            const Sample* sample = cell.sample_slot == prepared.slot
                ? &prepared.sample : &bank.samples[cell.sample_slot];
            if (!sample) return false;
            const float volume = cell.settings.volume == DEFAULT_CELL_VOLUME
                ? sample->settings.volume : cell.settings.volume;
            const float pitch = cell.settings.pitch == DEFAULT_CELL_PITCH
                ? sample->settings.pitch : cell.settings.pitch;
            event.note = (uint8_t)sunvox_sample_note(pitch);
            event.velocity = (uint8_t)std::max(1, std::min(128, (int)(volume * 128.f)));
            event.module = (uint16_t)(module + 1);
            if (sample->loaded && sample->offset_frames > 0) {
                const int coarse = std::min(255, sample->offset_frames / 256);
                const int fine = sample->offset_frames % 256;
                if (coarse > 0) { event.controller = 0x0900; event.value = coarse; }
                if (fine > 0 && col + 1 < prepared.cols) {
                    prepared.events[index + 1] = {0, 0, (uint16_t)(module + 1), 0x0700, (uint16_t)fine};
                }
            } else {
                encode_cell_pan_controller(cell.settings.pan, &event.controller, &event.value);
            }
        }
    }
    return true;
}

bool sunvox_wrapper_prepare_mic_pattern(MicPreparedPublication& prepared) {
    NativeStateLock state_lock(native_state_mutex());
    if (prepared.section < 0 || prepared.section >= MAX_SECTIONS) return false;
    prepared.pattern = g_section_patterns[prepared.section];
    return prepare_pattern_events(prepared, *table_get_state_ptr(), *sample_bank_get_state_ptr());
}

PreparedProjectPatterns::~PreparedProjectPatterns() {
    release_resources();
}

void PreparedProjectPatterns::release_resources() {
    NativeStateLock state_lock(native_state_mutex());
    const auto& release = committed ? retired : created;
    if (!release.empty() && g_sunvox_initialized && engine_generation == sunvox_wrapper_get_generation()) {
        const int lock = sunvox_wrapper_lock_state();
        const int line = sv_get_render_line(SUNVOX_SLOT);
        for (int pattern : release) sv_remove_pattern(SUNVOX_SLOT, pattern);
        // Removal leaves sorted IDs stale until the timeline is refreshed.
        sv_set_position(SUNVOX_SLOT, line);
        sunvox_wrapper_unlock_state(lock);
    }
    created.clear(); retired.clear(); committed = false;
}

bool sunvox_wrapper_prepare_project_patterns(const TableState& table,
    const SampleBankState& bank, PreparedProjectPatterns& prepared) {
    NativeStateLock state_lock(native_state_mutex());
    prepared.release_resources();
    prepared.sections.clear();
    prepared.layout_changed = false;
    prepared.transport_changed = false;
    prepared.restored_section = prepared.restored_step = -1;
    if (!g_sunvox_initialized) return true;
    const TableState& current = *table_get_state_ptr();
    if (table.sections_count <= 0 ||
        table.sections_count > MAX_SECTIONS) return false;
    prepared.engine_generation = sunvox_wrapper_get_generation();
    prepared.previous_count = current.sections_count;
    for (int section = 0; section < current.sections_count; ++section) {
        prepared.previous_patterns[section] = g_section_patterns[section];
        prepared.previous_ids[section] = current.section_ids[section];
    }
    prepared.layout_changed = table.sections_count != current.sections_count;
    prepared.identity_changed = prepared.layout_changed;
    if (prepared.playback) {
        const PlaybackState* live = playback_get_state_ptr();
        prepared.transport_changed = (prepared.playback->song_mode != g_song_mode);
        for (int section = 0; section < table.sections_count; ++section)
            if (!live || prepared.playback->sections_loops_num_storage[section] != live->sections_loops_num_storage[section])
                prepared.transport_changed = true;
    }
    int start = 0;
    for (int section = 0; section < table.sections_count; ++section) {
        const Section& wanted = table.sections[section];
        if (wanted.start_step != start || wanted.num_steps <= 0 ||
            wanted.start_step + wanted.num_steps > MAX_SEQUENCER_STEPS) return false;
        start += wanted.num_steps;
        if (wanted.start_step != current.sections[section].start_step ||
            wanted.num_steps != current.sections[section].num_steps ||
            table.section_ids[section] != current.section_ids[section]) prepared.layout_changed = true;
        if (!table.section_ids[section]) return false;
        if (table.section_ids[section] != current.section_ids[section]) prepared.identity_changed = true;
        for (int other = 0; other < section; ++other)
            if (table.section_ids[section] == table.section_ids[other]) return false;
        prepared.target_ids[section] = table.section_ids[section];
    }
    prepared.sections.resize(table.sections_count);
    prepared.created.reserve(table.sections_count);
    prepared.retired.reserve(current.sections_count);
    for (int section = 0; section < table.sections_count; ++section) {
        auto& pattern = prepared.sections[section];
        pattern.section = section;
        pattern.rows = table.sections[section].num_steps;
        pattern.cols = MAX_SEQUENCER_COLS;
        pattern.start = table.sections[section].start_step;
        for (int old = 0; old < current.sections_count; ++old) {
            if (current.section_ids[old] == table.section_ids[section]) {
                pattern.pattern = g_section_patterns[old];
                break;
            }
        }
        {
            const int lock = sunvox_wrapper_lock_state();
            if (pattern.pattern < 0) {
                // Not on the audible timeline while its storage is prepared.
                pattern.pattern = sv_new_pattern(SUNVOX_SLOT, -1,
                    -1000000 - section * MAX_SEQUENCER_STEPS, section,
                    pattern.cols, pattern.rows, 0, "Section");
                if (pattern.pattern >= 0) {
                    prepared.created.push_back(pattern.pattern);
                    sv_pattern_set_flags(SUNVOX_SLOT, pattern.pattern, SV_PATTERN_FLAG_NO_NOTES_OFF, 1);
                    // Pre-grow the engine's sorting storage before commit.
                    sv_set_position(SUNVOX_SLOT, sv_get_render_line(SUNVOX_SLOT));
                }
            } else if (sv_get_pattern_capacity_lines(SUNVOX_SLOT, pattern.pattern) < pattern.rows) {
                const int visible = sv_get_pattern_lines(SUNVOX_SLOT, pattern.pattern);
                // Allocate only during preparation. The old arrangement's
                // visible length stays unchanged throughout this lock interval.
                sv_set_pattern_size(SUNVOX_SLOT, pattern.pattern, pattern.cols, pattern.rows);
                sv_set_pattern_size(SUNVOX_SLOT, pattern.pattern, pattern.cols, visible);
            }
            sunvox_wrapper_unlock_state(lock);
        }
        pattern.replacement.resize((size_t)pattern.rows * pattern.cols);
        memcpy(pattern.replacement.data(), &table.table[pattern.start][0],
            pattern.replacement.size() * sizeof(Cell));
        if (!prepare_pattern_events(pattern, table, bank, prepared.samples)) return false;
    }
    for (int old = 0; old < current.sections_count; ++old) {
        const int pattern = g_section_patterns[old];
        bool retained = false;
        for (const auto& target : prepared.sections) if (target.pattern == pattern) retained = true;
        if (!retained && pattern >= 0) prepared.retired.push_back(pattern);
    }
    return true;
}

bool sunvox_wrapper_validate_project_patterns(const PreparedProjectPatterns& prepared) {
    if (!prepared.sections.empty() && prepared.engine_generation != sunvox_wrapper_get_generation()) return false;
    for (int old = 0; old < prepared.previous_count; ++old)
        if (prepared.previous_patterns[old] != g_section_patterns[old]) return false;
    for (const auto& pattern : prepared.sections) {
        if (pattern.events.size() != (size_t)pattern.rows * pattern.cols ||
            sv_get_pattern_tracks(SUNVOX_SLOT, pattern.pattern) != pattern.cols ||
            sv_get_pattern_capacity_lines(SUNVOX_SLOT, pattern.pattern) < pattern.rows ||
            !sv_get_pattern_data(SUNVOX_SLOT, pattern.pattern)) return false;
    }
    return true;
}

void sunvox_wrapper_commit_project_patterns(PreparedProjectPatterns& prepared) {
    int playing_section = 0, local_line = 0, previous_section = -1;
    bool retained_section = false;
    if (prepared.layout_changed || prepared.transport_changed) {
        const int render_line = sv_get_render_line(SUNVOX_SLOT);
        for (int old = 0; old < prepared.previous_count; ++old) {
            const int id = prepared.previous_patterns[old];
            const int x = sv_get_pattern_x(SUNVOX_SLOT, id);
            const int lines = sv_get_pattern_lines(SUNVOX_SLOT, id);
            if (render_line >= x && render_line < x + lines) {
                previous_section = old;
                local_line = render_line - x;
                break;
            }
        }
        // Follow section identity, including identical empty sections. If it
        // disappeared, start its nearest surviving predecessor at step one.
        bool found = false;
        for (int old = previous_section; old >= 0 && !found; --old) {
            for (size_t target = 0; target < prepared.sections.size(); ++target) {
                if (prepared.previous_ids[old] != prepared.target_ids[target]) continue;
                playing_section = (int)target;
                retained_section = old == previous_section;
                if (!retained_section) local_line = 0;
                found = true;
                break;
            }
        }
        if (!found) local_line = 0; // No predecessor: first remaining section.
        local_line = std::min(local_line, prepared.sections[playing_section].rows - 1);
        for (int pattern : prepared.retired)
            sv_set_pattern_xy(SUNVOX_SLOT, pattern, -2000000 - pattern * MAX_SEQUENCER_STEPS, 0);
        for (int index = 0; index < MAX_SECTIONS; ++index)
            g_section_patterns[index] = index < (int)prepared.sections.size() ? prepared.sections[index].pattern : -1;
    }
    for (const auto& pattern : prepared.sections) {
        if (prepared.layout_changed) {
            // Validation proved sufficient retained capacity: these calls do
            // not allocate, seek the clock, or send note-off to any module.
            sv_set_pattern_size(SUNVOX_SLOT, pattern.pattern, pattern.cols, pattern.rows);
            sv_set_pattern_xy(SUNVOX_SLOT, pattern.pattern, pattern.start, pattern.section);
        }
        memcpy(sv_get_pattern_data(SUNVOX_SLOT, pattern.pattern), pattern.events.data(),
            pattern.events.size() * sizeof(MicPatternEvent));
    }
    if (prepared.layout_changed || prepared.transport_changed) {
        // Re-sort the existing contiguous patterns and update project end.
        // set_position preserves speed/tick counters and sounding voices.
        const int position = prepared.sections[playing_section].start + local_line;
        if (prepared.identity_changed || prepared.transport_changed) {
            const bool mode_changed = prepared.playback && prepared.playback->song_mode != g_song_mode;
            if (prepared.playback) g_song_mode = prepared.playback->song_mode != 0;
            int sequence[MAX_SECTIONS];
            for (size_t index = 0; index < prepared.sections.size(); ++index) {
                sequence[index] = prepared.sections[index].pattern;
                const int repeat = sv_get_pattern_current_loop(SUNVOX_SLOT, sequence[index]);
                const int loops = g_song_mode
                    ? std::max(1, prepared.playback ? prepared.playback->sections_loops_num_storage[index] : 1) : 0;
                sv_set_pattern_loop_count(SUNVOX_SLOT, sequence[index], loops);
                if (retained_section && !mode_changed && (int)index == playing_section)
                    sv_set_pattern_current_loop(SUNVOX_SLOT, sequence[index],
                        loops > 0 ? std::min(repeat, loops - 1) : 0);
            }
            sv_set_pattern_sequence(SUNVOX_SLOT, sequence, (int)prepared.sections.size());
            sv_set_pattern_loop(SUNVOX_SLOT, prepared.sections[playing_section].pattern);
            sv_set_autostop(SUNVOX_SLOT, g_song_mode ? 1 : 0);
        }
        g_current_section = playing_section;
        prepared.restored_section = playing_section;
        prepared.restored_step = position;
        prepared.restored_repeat = sv_get_pattern_current_loop(SUNVOX_SLOT,
            prepared.sections[playing_section].pattern);
        if (prepared.layout_changed && previous_section >= 0 && !retained_section)
            sv_set_position_and_trigger(SUNVOX_SLOT, position);
        else if (prepared.layout_changed) sv_set_position(SUNVOX_SLOT, position);
    }
    refresh_mic_regions_locked(g_song_mode, g_current_section);
    prepared.committed = true;
}

void* sunvox_wrapper_validate_mic_pattern(const MicPreparedPublication& prepared) {
    static_assert(sizeof(MicPatternEvent) == sizeof(sunvox_note) &&
        offsetof(MicPatternEvent, module) == offsetof(sunvox_note, module) &&
        offsetof(MicPatternEvent, value) == offsetof(sunvox_note, ctl_val), "Prepared event ABI");
    if (!g_sunvox_initialized || prepared.section < 0 || prepared.section >= MAX_SECTIONS ||
        prepared.pattern != g_section_patterns[prepared.section] ||
        prepared.events.size() != (size_t)prepared.rows * prepared.cols ||
        sv_get_pattern_lines(SUNVOX_SLOT, prepared.pattern) != prepared.rows ||
        sv_get_pattern_tracks(SUNVOX_SLOT, prepared.pattern) != prepared.cols) return nullptr;
    return sv_get_pattern_data(SUNVOX_SLOT, prepared.pattern);
}

// A live Song edit changes the next repeat decision without seeking or resetting
// the elapsed repeat. Loop mode deliberately keeps its infinite pattern loop.
void sunvox_wrapper_set_section_loop_count(int section, int loops) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || !g_song_mode || section < 0 ||
        section >= table_get_sections_count() || loops < 1) return;
    const int pattern = g_section_patterns[section];
    if (pattern < 0) return;
    sv_lock_slot(SUNVOX_SLOT);
    const int repeat = sv_get_pattern_current_loop(SUNVOX_SLOT, pattern);
    sv_set_pattern_loop_count(SUNVOX_SLOT, pattern, loops);
    if (repeat >= 0) sv_set_pattern_current_loop(SUNVOX_SLOT, pattern, repeat);
    sv_unlock_slot(SUNVOX_SLOT);
}

// Set playback mode and update timeline
void sunvox_wrapper_set_playback_mode(int song_mode, int current_section, int current_loop) {
    NativeStateLock state_lock(native_state_mutex());
    int mode_changed = (g_song_mode != song_mode);
    int was_loop_mode = !g_song_mode;
    
    g_song_mode = song_mode;
    g_current_section = current_section;
    g_song_subtrack_section.store(current_section, std::memory_order_release);
    for (int section = 0; section < MAX_SECTIONS; ++section)
        for (int col = 0; col < MAX_SEQUENCER_COLS; ++col)
            g_subtrack_started[section][col].store(false, std::memory_order_release);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_subtrack_lap[section].store(0);
    for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
        g_song_subtrack_active_slot[col].store(-1);
        g_song_subtrack_command[col].store(false);
    }
    for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) g_song_subtrack_restart[col].store(false);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_subtrack_reset_at_boundary[section].store(false);
    sv_lock_slot(SUNVOX_SLOT);
    g_loop_mode_pass.store(0, std::memory_order_relaxed);
    refresh_mic_regions_locked(song_mode, current_section);
    sv_unlock_slot(SUNVOX_SLOT);
    
    // ===== NO-CLONE SOLUTION: Use pattern loop counting =====
    
    if (song_mode) {
        // Song mode: Setup pattern sequence and loop counts
        prnt_debug("🎵 [SUNVOX] Entering SONG MODE");
        
        // Get sections and their loop counts from playback state
        const PlaybackState* pb_state = playback_get_state_ptr();
        int sections_count = table_get_sections_count();
        
        // Build pattern sequence array
        int pattern_sequence[64];
        int seq_count = 0;
        
        for (int i = 0; i < sections_count && seq_count < 64; i++) {
            int pat_id = g_section_patterns[i];
            if (pat_id < 0) continue;
            
            int loops = pb_state ? pb_state->sections_loops_num_storage[i] : 1;
            
            // Set loop count for this pattern
            sv_set_pattern_loop_count(SUNVOX_SLOT, pat_id, loops);
            prnt("  📍 [SUNVOX] Pattern %d (section %d): %d loops", pat_id, i, loops);
            
            // Add to sequence
            pattern_sequence[seq_count++] = pat_id;
        }
        
        sv_set_pattern_sequence(SUNVOX_SLOT, pattern_sequence, seq_count);
        prnt("  📋 [SUNVOX] Pattern sequence: %d patterns", seq_count);
        
        // Find the pattern corresponding to the *current_section* to start from.
        int start_pat = -1;
        if (current_section >= 0 && current_section < sections_count) {
            start_pat = g_section_patterns[current_section];
        }

        // Fallback to the first pattern in the sequence if the current section has no pattern.
        if (start_pat < 0 && seq_count > 0) {
            start_pat = pattern_sequence[0];
        }

        if (start_pat >= 0) {
            sv_set_pattern_loop(SUNVOX_SLOT, start_pat);
            sv_set_autostop(SUNVOX_SLOT, 1);
            prnt("  ▶️ [SUNVOX] Starting song mode from pattern %d (section %d)", start_pat, current_section);
        }
    } else {
        // Loop mode: Enable infinite loop for current section
        prnt_debug("🔁 [SUNVOX] Entering LOOP MODE (section %d)", current_section);
        
        int pat_id = g_section_patterns[current_section];
        if (pat_id >= 0) {
            // CRITICAL FIX: Clear pattern sequence to prevent advancement
            prnt("  🗑️ [SUNVOX] Clearing pattern sequence for loop mode");
            int empty_sequence[1] = {pat_id};
            sv_set_pattern_sequence(SUNVOX_SLOT, empty_sequence, 1);
            
            // Set infinite loop (0 = infinite)
            sv_set_pattern_loop_count(SUNVOX_SLOT, pat_id, 0);
            prnt("  ⚙️ [SUNVOX] Set pattern %d loop_count=0 (infinite)", pat_id);
            
            // Calculate seamless position if switching from song mode
            int current_line = sv_get_current_line(SUNVOX_SLOT);
            int pat_lines = sv_get_pattern_lines(SUNVOX_SLOT, pat_id);
            int pat_x = sv_get_pattern_x(SUNVOX_SLOT, pat_id);
            
            int offset_from_start = current_line - pat_x;
            int local_offset = offset_from_start % pat_lines;
            int target_line = pat_x + local_offset;
            
            if (mode_changed && !was_loop_mode) {
                // CRITICAL: Set position FIRST, then enable pattern loop
                prnt("  🔄 [SUNVOX] Setting position to line %d (step %d within pattern)", 
                     target_line, local_offset);
                sv_set_position(SUNVOX_SLOT, target_line);
            }
            
            // Enable pattern loop (playhead is now in valid range)
            sv_set_pattern_loop(SUNVOX_SLOT, pat_id);
            sv_set_autostop(SUNVOX_SLOT, 0);  // Infinite loop
            prnt("  🔁 [SUNVOX] Looping pattern %d infinitely", pat_id);
        }
    }
    sunvox_wrapper_apply_section_mixer(current_section);
}

// SEAMLESS timeline update for pattern size changes (add/remove steps)
// Updates pattern positions and forces boundary recalculation WITHOUT stopping playback
void sunvox_wrapper_update_timeline_seamless(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized || g_updating_timeline) {
        prnt("⚠️ [SUNVOX TIMELINE SEAMLESS] Skipped: initialized=%d, updating=%d", 
             g_sunvox_initialized.load(), g_updating_timeline);
        return;
    }
    g_updating_timeline = 1;
    
    int sections_count = table_get_sections_count();
    int was_playing = (sv_end_of_song(SUNVOX_SLOT) == 0);
    int current_line = sv_get_current_line(SUNVOX_SLOT);
    
    prnt("🗺️ [SUNVOX TIMELINE SEAMLESS] === RECALCULATING PATTERN POSITIONS ===");
    prnt("🗺️ [SUNVOX TIMELINE SEAMLESS] section_index=%d, sections_count=%d, was_playing=%d", 
         section_index, sections_count, was_playing);
    
    // CRITICAL: Track by pattern ID, not section index (for reordering support)
    int playing_pattern_id = -1;
    int pattern_local_offset = 0;
    if (was_playing) {
        for (int i = 0; i < sections_count; i++) {
            int pat_id = g_section_patterns[i];
            if (pat_id < 0) continue;
            int pat_x = sv_get_pattern_x(SUNVOX_SLOT, pat_id);
            int pat_lines = sv_get_pattern_lines(SUNVOX_SLOT, pat_id);
            if (current_line >= pat_x && current_line < pat_x + pat_lines) {
                playing_pattern_id = pat_id;  // Save pattern ID, not section index
                pattern_local_offset = current_line - pat_x;
                break;
            }
        }
    }
    
    // Save loop counter before refreshing (song mode only)
    int saved_loop_counter = -1;
    if (was_playing && g_song_mode && playing_pattern_id >= 0) {
        saved_loop_counter = sv_get_pattern_current_loop(SUNVOX_SLOT, playing_pattern_id);
    }
    
    // Update pattern X positions and recalculate proj_lines atomically (within lock)
    sv_lock_slot(SUNVOX_SLOT);
    
    prnt("🗺️ [SUNVOX TIMELINE SEAMLESS] Recalculating X positions for all patterns:");
    int timeline_x = 0;
    int mismatches = 0;
    for (int i = 0; i < sections_count; i++) {
        int pat_id = g_section_patterns[i];
        if (pat_id < 0) {
            prnt("  ⚠️ Section %d: NO PATTERN (skipped)", i);
            continue;
        }
        int pat_lines = sv_get_pattern_lines(SUNVOX_SLOT, pat_id);
        int table_steps = table_get_section_step_count(i);
        int table_start = table_get_section_start_step(i);
        
        sv_set_pattern_xy(SUNVOX_SLOT, pat_id, timeline_x, i);
        
        // Verify consistency between table and SunVox
        if (pat_lines != table_steps) {
            prnt("  ❌ Section %d: MISMATCH! Pattern %d has %d lines but table has %d steps!", 
                 i, pat_id, pat_lines, table_steps);
            mismatches++;
        } else if (timeline_x != table_start) {
            prnt("  ⚠️ Section %d: Position mismatch! Pattern X=%d but table start=%d (diff=%d)", 
                 i, timeline_x, table_start, timeline_x - table_start);
        } else {
            prnt("  ✅ Section %d: Pattern %d at x=%d (%d lines, ends at %d) [table consistent]", 
                 i, pat_id, timeline_x, pat_lines, timeline_x + pat_lines);
        }
        timeline_x += pat_lines;
    }
    prnt("🗺️ [SUNVOX TIMELINE SEAMLESS] Total timeline length: %d lines", timeline_x);
    if (mismatches > 0) {
        prnt("⚠️ [SUNVOX TIMELINE SEAMLESS] WARNING: Found %d pattern/table size mismatches!", mismatches);
    }
    prnt("🗺️ [SUNVOX TIMELINE SEAMLESS] ==========================================");
    
    // Calculate new playhead position
    int new_line = 0;
    if (playing_pattern_id >= 0) {
        int new_pat_x = sv_get_pattern_x(SUNVOX_SLOT, playing_pattern_id);
        int new_pat_lines = sv_get_pattern_lines(SUNVOX_SLOT, playing_pattern_id);
        // Clamp offset if pattern shrank
        if (pattern_local_offset >= new_pat_lines) {
            pattern_local_offset = new_pat_lines - 1;
        }
        new_line = new_pat_x + pattern_local_offset;
    }
    
    // CRITICAL: Call sv_set_position() WHILE LOCK HELD to prevent race condition
    // This forces proj_lines recalculation atomically with pattern position updates
    // sv_set_position() -> sunvox_set_position() -> sunvox_sort_patterns() -> proj_lines updated
    // Without atomic execution, audio callback can see stale proj_lines between updates
    sv_set_position(SUNVOX_SLOT, new_line);
    
    sv_unlock_slot(SUNVOX_SLOT);
    
    // Refresh mode-specific settings
    if (was_playing) {
        if (g_song_mode && playing_pattern_id >= 0) {
            // Song mode: Refresh loop counts and restore counter
            const PlaybackState* pb_state = playback_get_state_ptr();
            for (int i = 0; i < sections_count; i++) {
                int pat_id = g_section_patterns[i];
                if (pat_id < 0) continue;
                int loops = pb_state ? pb_state->sections_loops_num_storage[i] : 1;
                sv_set_pattern_loop_count(SUNVOX_SLOT, pat_id, loops);
            }
            
            // Restore loop counter for currently playing pattern
            if (saved_loop_counter >= 0) {
                sv_set_pattern_current_loop(SUNVOX_SLOT, playing_pattern_id, saved_loop_counter);
            }
            
            sv_set_pattern_loop(SUNVOX_SLOT, playing_pattern_id);
            sv_set_autostop(SUNVOX_SLOT, 1);
            
        } else if (section_index == g_current_section && g_section_patterns[section_index] >= 0) {
            // Loop mode: Refresh infinite loop on resized pattern
            int loop_pat_id = g_section_patterns[section_index];
            sv_set_pattern_loop_count(SUNVOX_SLOT, loop_pat_id, 0);  // 0 = infinite
            sv_set_pattern_loop(SUNVOX_SLOT, loop_pat_id);
            sv_set_autostop(SUNVOX_SLOT, 0);
        }
    }
    
    g_updating_timeline = 0;
}

// Seamless section reordering
// Called after table_reorder_section has already moved the data
void sunvox_wrapper_reorder_section(int from_index, int to_index) {
    NativeStateLock state_lock(native_state_mutex());
    prnt_debug("🔄 [SUNVOX] Seamless reorder: section %d → %d", from_index, to_index);
    
    // CRITICAL: Reorder the pattern associations to match the new section order
    // Save the pattern ID being moved
    int moving_pattern_id = g_section_patterns[from_index];
    
    // Shift pattern associations to match table reorder
    if (from_index < to_index) {
        // Moving down: shift patterns [from+1..to] up by one
        for (int i = from_index; i < to_index; i++) {
            g_section_patterns[i] = g_section_patterns[i + 1].load();
        }
        g_section_patterns[to_index] = moving_pattern_id;
    } else {
        // Moving up: shift patterns [to..from-1] down by one
        for (int i = from_index; i > to_index; i--) {
            g_section_patterns[i] = g_section_patterns[i - 1].load();
        }
        g_section_patterns[to_index] = moving_pattern_id;
    }
    
    prnt("  ↪️ [SUNVOX] Pattern associations reordered");
    
    // Use seamless update - it now tracks by pattern ID so reordering works correctly
    // Pass -1 as section_index since we don't need loop mode refresh (reorder affects all modes)
    sunvox_wrapper_update_timeline_seamless(-1);
}

// Update timeline with current section order
// NEW: Always use song mode layout (all patterns + clones)
// Mode switching handled by sv_set_pattern_loop(), NOT by rebuilding timeline!
void sunvox_wrapper_update_timeline(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    // Prevent recursion
    if (g_updating_timeline) {
        prnt("⚠️ [SUNVOX] update_timeline called recursively, skipping");
        return;
    }
    g_updating_timeline = 1;
    
    int sections_count = table_get_sections_count();
    
    // Check if playback is active
    // sv_stop() is processed by the render callback. During an edit the
    // engine can still report playing after the app transport has stopped.
    int was_playing = playback_get_mic_state().is_playing;
    
    // Stop playback before timeline rebuild to avoid glitches
    // (Note: This only happens during initial setup or section structure changes,
    //  NOT during mode switching which is now seamless!)
    if (was_playing) {
        prnt("⏸️ [SUNVOX] Stopping playback for timeline rebuild");
        sv_stop(SUNVOX_SLOT);
    }
    
    // ===== NO-CLONE APPROACH: Simple linear layout =====
    // One pattern per section, placed sequentially
    // Loop counting is handled in SunVox engine via sv_set_pattern_loop_count()
    prnt_debug("📋 [SUNVOX] Building simple timeline: %d sections (NO CLONES)", sections_count);
    
    sv_lock_slot(SUNVOX_SLOT);
    
    // Layout patterns sequentially
    prnt("🗺️ [SUNVOX TIMELINE] === BUILDING PATTERN LAYOUT ===");
    int timeline_x = 0;
    for (int i = 0; i < sections_count; i++) {
        int pat_id = g_section_patterns[i];
        if (pat_id < 0) continue;
        
        int pat_lines = sv_get_pattern_lines(SUNVOX_SLOT, pat_id);
        
        // Place pattern at current X position
        sv_set_pattern_xy(SUNVOX_SLOT, pat_id, timeline_x, i);
        prnt("  📍 [SUNVOX] Section %d: Pattern %d at x=%d (%d lines, ends at %d)", 
             i, pat_id, timeline_x, pat_lines, timeline_x + pat_lines);
        
        timeline_x += pat_lines;
    }
    
    sv_unlock_slot(SUNVOX_SLOT);
    prnt("✅ [SUNVOX] Simple timeline built: %d lines total (0 clones)", timeline_x);
    prnt("🗺️ [SUNVOX TIMELINE] ===================================");
    
    g_updating_timeline = 0;
    
    
    // Always rewind to beginning after timeline rebuild
    sv_rewind(SUNVOX_SLOT, 0);
    
    if (was_playing) {
        // Resume playback from beginning
        prnt("▶️ [SUNVOX] Restarting playback from beginning (timeline rebuild)");
        sv_play(SUNVOX_SLOT);
        
    } else {
        // Playback was stopped
        prnt_debug("⏮️ [SUNVOX] Rewound to beginning (playback stopped)");
    }
}

// Start playback
int sunvox_wrapper_play(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) {
        prnt_err("❌ [SUNVOX] Not initialized");
        return -1;
    }
    g_loop_mode_pass.store(0, std::memory_order_relaxed);
    g_seek_retire_pattern_voices.store(true, std::memory_order_release);
    g_seek_pending_pattern.store(g_section_patterns[g_current_section], std::memory_order_release);
    for (int section = 0; section < MAX_SECTIONS; ++section)
        for (int col = 0; col < MAX_SEQUENCER_COLS; ++col)
            g_subtrack_started[section][col].store(false, std::memory_order_release);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_subtrack_lap[section].store(0);
    for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
        g_song_subtrack_active_slot[col].store(-1);
        g_song_subtrack_command[col].store(false);
    }
    for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) g_song_subtrack_restart[col].store(false);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_subtrack_reset_at_boundary[section].store(false);
    
    prnt("▶️ [SUNVOX] Starting playback from current position");
    
    // Debug: Check audio status
    int audio_callback = sv_get_sample_rate();
    prnt_debug("🔊 [SUNVOX] Audio sample rate: %d Hz", audio_callback);
    
    // Debug: Check module volume and mute status
    for (int i = 0; i < 3; i++) {
        int mod_id = get_sampler_module_for_layer_slot(0, i);
        if (mod_id >= 0) {
            uint32_t flags = sv_get_module_flags(SUNVOX_SLOT, mod_id);
            int muted = (flags & SV_MODULE_FLAG_MUTE) != 0;
            prnt_debug("🔍 [SUNVOX] Module %d: exists=%d, muted=%d", 
                 mod_id, (flags & SV_MODULE_FLAG_EXISTS) != 0, muted);
        }
    }
    
    // Use sv_play() to start from current position (set by sv_rewind)
    int result = sv_play(SUNVOX_SLOT);
    if (result < 0) {
        prnt_err("❌ [SUNVOX] Failed to start playback: %d", result);
        return -1;
    }
    
    // Verify playback status
    int status = sv_end_of_song(SUNVOX_SLOT);
    prnt_debug("🎵 [SUNVOX] Playback status after start: %d (0=playing)", status);
    
    return 0;
}

// Stop playback
void sunvox_wrapper_stop(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    g_seek_retire_pattern_voices.store(true, std::memory_order_release);
    g_seek_pending_pattern.store(-1, std::memory_order_release);
    for (int section = 0; section < MAX_SECTIONS; ++section)
        for (int col = 0; col < MAX_SEQUENCER_COLS; ++col)
            g_subtrack_started[section][col].store(false, std::memory_order_release);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_subtrack_lap[section].store(0);
    for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) {
        g_song_subtrack_active_slot[col].store(-1);
        g_song_subtrack_command[col].store(false);
    }
    for (int col = 0; col < MAX_SEQUENCER_COLS; ++col) g_song_subtrack_restart[col].store(false);
    for (int section = 0; section < MAX_SECTIONS; ++section) g_subtrack_reset_at_boundary[section].store(false);
    
    prnt_debug("⏹️ [SUNVOX] Stopping playback");
    
    // The renderer accepts the latest Stop after older queued commands. Avoid
    // sv_stop's unsynchronized playing-flag polling and note-off queue floods.
    sv_lock_slot(SUNVOX_SLOT);
    sv_stop_async(SUNVOX_SLOT);
    g_preview_waits_for_stop = true;
    sv_unlock_slot(SUNVOX_SLOT);
    
    prnt_debug("✅ [SUNVOX] Stopped playback and sent all notes off");
}

// Set BPM
void sunvox_wrapper_set_bpm(int bpm) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    // Clamp BPM to valid SunVox range (1-16000)
    if (bpm < 1) bpm = 1;
    if (bpm > 16000) bpm = 16000;
    sv_lock_slot(SUNVOX_SLOT);
    g_delay_bpm = bpm;
    apply_delay_bus(g_master_delay_mod, g_master_delay_send, g_master_delay_settings);
    const PlaybackState* delay_playback = playback_get_state_ptr();
    const int delay_section = sunvox_wrapper_mixer_section(delay_playback ? delay_playback->current_section : 0);
    for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; ++layer)
        apply_delay_bus(g_layer_delay_mod[layer], g_layer_delay_send[layer],
            table_get_section_layer_delay(delay_section, layer));
    sv_unlock_slot(SUNVOX_SLOT);
    
    prnt_debug("🎵 [SUNVOX] Setting BPM to %d", bpm);
    
    // Set BPM using SunVox effect 0x1F
    // sv_send_event(slot, track_num, note, vel, module, ctl, ctl_val)
    // - slot: SUNVOX_SLOT (0)
    // - track_num: 0 (first track)
    // - note: 0 (no note)
    // - vel: 0 (no velocity)
    // - module: 0 (no specific module)
    // - ctl: 0x1F (BPM effect code)
    // - ctl_val: bpm (the BPM value)
    
    sv_lock_slot(SUNVOX_SLOT);
    int result = sv_send_event(SUNVOX_SLOT, 0, 0, 0, 0, 0x1F, bpm);
    sv_unlock_slot(SUNVOX_SLOT);
    
    if (result < 0) {
        prnt_err("❌ [SUNVOX] Failed to set BPM: sv_send_event returned %d", result);
    } else {
        // Verify the BPM was actually set by reading it back
        int actual_bpm = sv_get_song_bpm(SUNVOX_SLOT);
        if (actual_bpm == bpm) {
            prnt("✅ [SUNVOX] BPM set to %d successfully (verified)", bpm);
        } else {
            prnt("⚠️ [SUNVOX] BPM set command sent, but verification shows %d instead of %d", actual_bpm, bpm);
        }
    }
}

// Set playback region (loop range)
void sunvox_wrapper_set_region(int start, int end) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    prnt_debug("🎭 [SUNVOX] Setting region: %d to %d", start, end);
    
    // Stop all currently playing notes by sending note-off to all samplers
    // Only needed if playback is active
    int is_playing = (sv_end_of_song(SUNVOX_SLOT) == 0);
    
    if (is_playing) {
        sv_lock_slot(SUNVOX_SLOT);
        
        int max_cols = table_get_max_cols();
        for (int track = 0; track < max_cols; track++) {
            for (int layer = 0; layer < MAX_LAYERS_PER_SECTION; layer++) {
                for (int i = 0; i < MAX_SAMPLE_SLOTS; i++) {
                    int mod_id = get_sampler_module_for_layer_slot(layer, i);
                    if (mod_id >= 0) {
                        sv_send_event(SUNVOX_SLOT, track, 128, 0, mod_id + 1, 0, 0);
                    }
                }
            }
        }
        
        sv_unlock_slot(SUNVOX_SLOT);
        
        prnt("🔇 [SUNVOX] Stopped all playing notes for region change");
    }
}

// Get current playback line/step
int sunvox_wrapper_get_current_line(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return -1;
    
    return sv_get_current_line(SUNVOX_SLOT);
}

// Get pattern X position for a section (for calculating local position in loop mode)
int sunvox_wrapper_get_section_pattern_x(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return 0;
    if (section_index < 0 || section_index >= MAX_SECTIONS) return 0;
    
    int pat_id = g_section_patterns[section_index];
    if (pat_id < 0) return 0;
    
    return sv_get_pattern_x(SUNVOX_SLOT, pat_id);
}

// Trigger notes at a specific step
void sunvox_wrapper_trigger_step(int step) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return;
    
    prnt_debug("🎯 [SUNVOX] Triggering notes at step %d", step);
    
    int section = table_get_section_at_step(step);
    if (section < 0) return;

    sv_lock_slot(SUNVOX_SLOT);
    
    int max_cols = table_get_max_cols();
    for (int col = 0; col < max_cols; col++) {
        Cell* cell = table_get_cell(step, col);
        if (!cell || cell->sample_slot < 0) {
            continue; // Empty cell
        }

        if (!sunvox_wrapper_is_cell_audible(section, col)) continue;
        
        int layer = table_get_layer_for_col(section, col);
        int mod_id = get_sampler_module_for_layer_slot(layer, cell->sample_slot);
        if (mod_id < 0) {
            continue; // Sample not loaded
        }
        
        // Calculate velocity
        float volume = (cell->settings.volume == DEFAULT_CELL_VOLUME) 
            ? sample_bank_get_sample(cell->sample_slot)->settings.volume 
            : cell->settings.volume;
        int velocity = (int)(volume * 128.0f);
        if (velocity < 1) velocity = 1;
        if (velocity > 128) velocity = 128;
        
        // Resolve and convert pitch to note
        float pitch = (cell->settings.pitch == DEFAULT_CELL_PITCH)
            ? sample_bank_get_sample(cell->sample_slot)->settings.pitch
            : cell->settings.pitch;
        
        if (pitch <= 0.0f) {
            pitch = 1.0f;
        }
        int final_note = sunvox_sample_note(pitch);

        uint16_t pan_ctl = 0;
        uint16_t pan_ctl_val = 0;
        encode_cell_pan_controller(cell->settings.pan, &pan_ctl, &pan_ctl_val);

        // Send note-on event
        // sv_send_event(slot, track, note, vel, module, ctl, ctl_val)
        sv_send_event(
            SUNVOX_SLOT,        // slot
            col,                // track/column
            final_note,         // note
            velocity,           // velocity
            mod_id + 1,         // module (sampler ID + 1)
            pan_ctl,
            pan_ctl_val
        );
        
        prnt_debug("🎵 [SUNVOX] Triggered note [step=%d, col=%d]: mod=%d, vel=%d, note=%d", 
             step, col, mod_id, velocity, final_note);
    }
    
    sv_unlock_slot(SUNVOX_SLOT);
}

// Render audio frames (called from audio callback)
int sunvox_wrapper_render(float* buf, int frames) {
    if (!g_sunvox_initialized) return 0;
    
    // Call SunVox audio callback to render audio
    uint32_t out_time = sv_get_ticks();
    return sv_audio_callback(buf, frames, 0, out_time);
}

// Check if SunVox is initialized
int sunvox_wrapper_is_initialized(void) {
    return g_sunvox_initialized;
}

// Debug: Dump all pattern information (disabled to reduce log noise)
// void sunvox_wrapper_debug_dump_patterns(const char* context) {
//     if (!g_sunvox_initialized) return;
//
//     prnt_debug("🔍 [SUNVOX DEBUG DUMP] ========== %s ==========", context);
//
//     // Get number of pattern slots from SunVox
//     int num_pattern_slots = sv_get_number_of_patterns(SUNVOX_SLOT);
//     prnt_debug("🔍 [SUNVOX DEBUG] SunVox has %d pattern slots", num_pattern_slots);
//
//     // List all patterns that exist (slots that contain patterns)
//     int actual_patterns = 0;
//     for (int i = 0; i < num_pattern_slots; i++) {
//         int lines = sv_get_pattern_lines(SUNVOX_SLOT, i);
//         if (lines > 0) {
//             actual_patterns++;
//             int tracks = sv_get_pattern_tracks(SUNVOX_SLOT, i);
//             int x = sv_get_pattern_x(SUNVOX_SLOT, i);
//             int y = sv_get_pattern_y(SUNVOX_SLOT, i);
//             const char* name = sv_get_pattern_name(SUNVOX_SLOT, i);
//
//             prnt("🔍   Pattern %d: \"%s\" - %d x %d lines, position (%d, %d)",
//                  i, name ? name : "???", tracks, lines, x, y);
//         }
//     }
//     prnt_debug("🔍 [SUNVOX DEBUG] %d actual patterns exist (out of %d slots)", actual_patterns, num_pattern_slots);
//
//     // Show our mapping
//     prnt_debug("🔍 [SUNVOX DEBUG] Our section->pattern mapping:");
//     for (int i = 0; i < MAX_SECTIONS; i++) {
//         if (g_section_patterns[i] >= 0) {
//             int lines = sv_get_pattern_lines(SUNVOX_SLOT, g_section_patterns[i]);
//             prnt("🔍   Section %d -> Pattern %d (%d lines)", i, g_section_patterns[i], lines);
//         }
//     }
//
//     // Get song length
//     int song_length = sv_get_song_length_lines(SUNVOX_SLOT);
//     prnt_debug("🔍 [SUNVOX DEBUG] Song length (from sv_get_song_length_lines): %d lines", song_length);
//
//     // Get current line
//     int current_line = sv_get_current_line(SUNVOX_SLOT);
//     prnt_debug("🔍 [SUNVOX DEBUG] Current playback line: %d", current_line);
//
//     // Get autostop setting
//     int autostop = sv_get_autostop(SUNVOX_SLOT);
//     prnt_debug("🔍 [SUNVOX DEBUG] Autostop: %d (0=loop, 1=stop at end)", autostop);
//
//     // Get playback status
//     int playing = (sv_end_of_song(SUNVOX_SLOT) == 0);
//     prnt_debug("🔍 [SUNVOX DEBUG] Playing: %s", playing ? "YES" : "NO");
//
//     prnt_debug("🔍 [SUNVOX DEBUG] ================================");
// }

int sunvox_wrapper_get_pattern_current_loop(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return 0;
    if (section_index < 0 || section_index >= MAX_SECTIONS) return 0;
    
    int pat_id = g_section_patterns[section_index];
    if (pat_id < 0) return 0;
    
    return sv_get_pattern_current_loop(SUNVOX_SLOT, pat_id);
}


// ===== Live Preview (SunVox-based) =====
// Plays short notes for sample slots or specific cells without touching patterns.
// Always overlays current playback and sustains until the next change/end.
// Track selection is derived from current table columns to remain valid if max columns changes.

static int g_preview_active = 0;
static int g_preview_module = -1; // sampler module id
static int g_preview_track = 0;   // track used for preview note-on/off
static int g_preview_note = 0;    // last note triggered
static int g_preview_slot = -1, g_preview_step = -1, g_preview_col = -1;
static struct {
    int step;
    int column;
    float pitch;
    float volume;
    float pan;
} g_pending_cell_preview = {-1, -1, 1.f, 1.f, .5f};

static inline int preview_compute_track(void) {
    int max_cols = table_get_max_cols();
    if (max_cols <= 0) return 0;
    // Use the last available track to avoid collisions with visible lanes
    return max_cols - 1;
}

static inline int preview_velocity_from_volume(float volume01) {
    if (volume01 <= 0.0f) return 0;
    int velocity = (int)(volume01 * 128.0f);
    if (velocity < 1) velocity = 1;
    if (velocity > 128) velocity = 128;
    return velocity;
}

static inline int preview_note_from_pitch(float ratio) {
    return sunvox_sample_note(ratio);
}

static void preview_stop_internal(void) {
    g_pending_cell_preview.step = -1;
    if (!g_sunvox_initialized) return;
    if (!g_preview_active || g_preview_module < 0) return;

    int track = g_preview_track;
    int module_plus = g_preview_module + 1;

    // Fade this voice through Sampler's velocity smoothing before note-off,
    // which alone can leave a long release tail.
    sv_send_event(SUNVOX_SLOT, track, 0, 1, module_plus, 0, 0);
    sv_send_event(SUNVOX_SLOT, track, 128 /* NOTE_OFF */, 0, module_plus, 0, 0);

    g_preview_active = 0;
    g_preview_module = -1;
    g_preview_note = 0;
    g_preview_slot = g_preview_step = g_preview_col = -1;
}

void sunvox_wrapper_finish_mic_preview(const MicPreparedPublication& prepared) {
    // Already inside the publication's native/render guards; stop only a
    // preview whose originating cell was actually replaced.
    if (!g_preview_active || g_preview_col != prepared.column) return;
    for (const auto& edit : prepared.edits) {
        if (edit.row == g_preview_step) { preview_stop_internal(); return; }
    }
}

extern "C" void sunvox_preview_stop(void) {
    NativeStateLock state_lock(native_state_mutex());
    preview_stop_internal();
}
void sunvox_preview_stop_cell(int step, int col) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_pending_cell_preview.step == step && g_pending_cell_preview.column == col)
        g_pending_cell_preview.step = -1;
    if (g_preview_step == step && g_preview_col == col) preview_stop_internal();
}
void sunvox_preview_stop_slot(int slot) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_preview_slot == slot) preview_stop_internal();
}

extern "C" int sunvox_preview_slot(int slot, float pitch, float volume) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return -1;
    if (slot < 0 || slot >= MAX_SAMPLE_SLOTS) return -1;

    // Volume 0 => stop preview, don't play
    if (volume <= 0.0f) {
        preview_stop_internal();
        return 0;
    }

    int mod_id = get_preview_dry_sampler_for_slot(slot);
    if (mod_id < 0) return -1;

    // Stop previous preview (if any)
    preview_stop_internal();

    int track = preview_compute_track();
    int note = preview_note_from_pitch(pitch);
    int vel = preview_velocity_from_volume(volume);

    int res = sv_send_event(SUNVOX_SLOT, track, note, vel, mod_id + 1, 0, 0);
    if (res < 0) return res;

    g_preview_active = 1;
    g_preview_module = mod_id;
    g_preview_track = track;
    g_preview_note = note;
    g_preview_slot = slot;
    return 0;
}

extern "C" int sunvox_preview_cell(int step, int column, float pitch, float volume, float pan) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_sunvox_initialized) return -1;
    if (step < 0 || column < 0) return -1;

    // Resolve cell
    Cell* cell = table_get_cell(step, column);
    if (!cell || cell->sample_slot < 0 || cell->sample_slot >= MAX_SAMPLE_SLOTS) return -1;

    // Resolve effective volume
    float resolved_volume = volume;
    if (resolved_volume == DEFAULT_CELL_VOLUME) {
        Sample* s = sample_bank_get_sample(cell->sample_slot);
        resolved_volume = (s && s->loaded) ? s->settings.volume : 1.0f;
    }
    if (resolved_volume <= 0.0f) {
        preview_stop_internal();
        return 0;
    }

    // Resolve effective pitch
    float resolved_pitch = pitch;
    if (resolved_pitch == DEFAULT_CELL_PITCH) {
        Sample* s = sample_bank_get_sample(cell->sample_slot);
        resolved_pitch = (s && s->loaded) ? s->settings.pitch : 1.0f;
    }

    int section = table_get_section_at_step(step);
    int layer = table_get_layer_for_col(section, column);
    int mod_id = get_sampler_module_for_layer_slot(layer, cell->sample_slot);
    if (mod_id < 0) return -1;

    // Stop previous preview
    preview_stop_internal();

    if (playback_stop_fade_is_active()) {
        g_pending_cell_preview = {step, column, pitch, volume, pan};
        return 0;
    }
    SunVoxRenderLock render_lock;
    if (g_preview_waits_for_stop && !playback_get_mic_state().is_playing) {
        // The coalesced Stop is processed after queued note events. Wait for
        // that callback so its All Notes Off cannot cut the new preview short.
        g_pending_cell_preview = {step, column, pitch, volume, pan};
        return 0;
    }
    if (sv_end_of_song(SUNVOX_SLOT) == 1) {
        if (g_master_final_amp >= 0 &&
            sv_get_module_ctl_value(SUNVOX_SLOT, g_master_final_amp, SV_AMP_CTL_VOL, 0) == 0) {
            // Discard the previous transport's muted effect tails before
            // reopening the master output for this audition.
            sv_send_event(SUNVOX_SLOT, 0, NOTECMD_CLEAN_SYNTHS, 0, 0, 0, 0);
            sunvox_wrapper_set_final_output_gain(1.f);
        }
        g_reset_preview_tail_gain = true;
    }

    int track = preview_compute_track();
    int note = preview_note_from_pitch(resolved_pitch);
    int vel = preview_velocity_from_volume(resolved_volume);
    uint16_t pan_ctl = 0;
    uint16_t pan_ctl_val = 0;
    encode_cell_pan_controller(pan, &pan_ctl, &pan_ctl_val);

    int res = sv_send_event(SUNVOX_SLOT, track, note, vel, mod_id + 1, pan_ctl, pan_ctl_val);
    if (res < 0) return res;

    g_preview_active = 1;
    g_preview_module = mod_id;
    g_preview_track = track;
    g_preview_note = note;
    g_preview_slot = cell->sample_slot;
    g_preview_step = step;
    g_preview_col = column;
    return 0;
}

void sunvox_preview_flush_pending_cell(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_pending_cell_preview.step < 0 || playback_stop_fade_is_active()) return;
    NativeAudioEditLock render_lock;
    if (!render_lock || (g_preview_waits_for_stop && !playback_get_mic_state().is_playing)) return;
    const auto request = g_pending_cell_preview;
    g_pending_cell_preview.step = -1;
    sunvox_preview_cell(request.step, request.column, request.pitch, request.volume, request.pan);
}

// ===== Microphone Input Module Management =====
// NOTE: Input module removed - mic recording now bypasses SunVox entirely
// Mic audio is captured directly to WAV file without going through SunVox
// See docs/features/microphone_dual_output_architecture.md for archived approach

// Wrapper for SunVox sv_get_module_scope2 (for waveform visualization)
// This wrapper is needed to expose the SunVox function through FFI with proper visibility
uint32_t sunvox_wrapper_get_module_scope2(int slot, int mod_num, int channel, int16_t* dest_buf, uint32_t samples_to_read) {
    // Forward call to actual SunVox function (already available from sunvox.h)
    return sv_get_module_scope2(slot, mod_num, channel, dest_buf, samples_to_read);
}
