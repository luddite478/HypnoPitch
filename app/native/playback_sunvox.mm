#include "playback.h"
#include "sunvox_wrapper.h"
#include "table.h"
#include "sample_bank.h"
#include "undo_redo.h"
#include "native_state_guard.h"
#include "playback_limiter.h"
#include <atomic>
#include <algorithm>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <pthread.h>
#include <unistd.h>

// Include SunVox for sv_rewind
#define SUNVOX_STATIC_LIB
#include "sunvox.h"

#ifdef __APPLE__
#import <AVFoundation/AVFoundation.h>
#include "ios_mic_recording.h"
#elif defined(__ANDROID__)
#include "ios_mic_recording.h"
#include <aaudio/AAudio.h>
#endif

// Include miniaudio for audio device (header only, NO implementation - that's in miniaudio_impl.mm)
#include "miniaudio/miniaudio.h"

// Include recording module
#include "recording.h"

// Include microphone input
#include "microphone_input.h"

// Platform-specific includes and logging
#ifdef __APPLE__
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "PLAYBACK"
#elif defined(__ANDROID__)
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "PLAYBACK"
#else
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "PLAYBACK"
#endif

// SunVox slot number (same as in sunvox_wrapper.mm)
#define SUNVOX_SLOT 0

// Playback state
static std::atomic<int> g_initialized{0};
static int g_sequencer_playing = 0;
static int g_current_step = 0;
static PlaybackState g_playback_state;
static std::atomic<uint32_t> g_mic_transport{120};
static_assert(ATOMIC_INT_LOCK_FREE == 2 && MAX_BPM < 512 &&
    MAX_SECTIONS < 128 && MAX_SEQUENCER_STEPS < 4096, "Mic transport layout");

MicPlaybackState playback_get_mic_state(void) {
    const uint32_t view = g_mic_transport.load(std::memory_order_acquire);
    return {(int)(view & 511), (int)((view >> 9) & 127) - 1,
        (int)((view >> 16) & 4095) - 1, (int)((view >> 28) & 1),
        (int)((view >> 29) & 1)};
}
static int g_consecutive_stopped_count = 0;  // Count consecutive "stopped" detections

// Enhanced playback logging flag (for debugging)
static int g_enhanced_playback_logging = 0;

// Audio device for output
static ma_device g_audio_device;
static PlaybackLimiter g_device_limiter;
static int g_audio_device_initialized = 0;
static std::atomic<bool> g_offline_rendering{false};
static std::atomic<uint32_t> g_render_generation{0};
static std::atomic<int> g_render_progress{0};
#ifdef __APPLE__
static std::atomic<bool> g_mic_owns_renderer{false};
#endif
static std::atomic<int> g_mic_duplex{0};
#ifdef __ANDROID__
static std::atomic<uint64_t> g_builtin_devices{0};
#endif

// Stop fade configuration and runtime state.
#define STOP_FADE_MS 80
#define STOP_FADE_STEP_MS 8
static pthread_mutex_t g_stop_fade_mutex = PTHREAD_MUTEX_INITIALIZER;
static int g_stop_fade_in_progress = 0;
static uint32_t g_stop_fade_generation = 0;

int playback_stop_fade_is_active(void) {
    NativeStateLock state_lock(native_state_mutex());
    return g_stop_fade_in_progress;
}

// Seqlock helpers
static inline void state_write_begin() { g_playback_state.version++; }
static inline void state_write_end()   { g_playback_state.version++; }
static inline void state_update_prefix() {
    g_playback_state.is_playing = g_sequencer_playing;
    g_playback_state.current_step = g_current_step;
    g_playback_state.sections_loops_num = &g_playback_state.sections_loops_num_storage[0];
    const uint32_t view = (uint32_t)g_playback_state.bpm |
        ((uint32_t)(g_playback_state.current_section + 1) << 9) |
        ((uint32_t)(g_current_step + 1) << 16) |
        ((uint32_t)(g_sequencer_playing != 0) << 28) |
        ((uint32_t)(g_playback_state.song_mode != 0) << 29);
    g_mic_transport.store(view, std::memory_order_release);
}

// Audio callback - called by miniaudio device to fill output buffer
// SIMPLIFIED: Mic is captured separately, not routed through SunVox
static void audio_callback(ma_device* device, void* output, const void* input, ma_uint32 frameCount) {
    (void)device;
#ifdef __ANDROID__
    mic_recording_render_begin(frameCount);
#endif
    
    float* pOutput = (float*)output;
    
    // SIMPLIFIED: Always use sv_audio_callback - mic stays completely separate from SunVox
    // This avoids interference/cancellation issues when samples exist before recording starts
    int result = sv_audio_callback(pOutput, frameCount, 0, sv_get_ticks());
    
    if (result < 0) {
        // SunVox failed, output silence
        memset(pOutput, 0, frameCount * 2 * sizeof(float));  // 2 channels
        // Capture still receives a silent reference on render failure.
    }
    g_device_limiter.process(pOutput, frameCount);
#ifdef __ANDROID__
    if (g_mic_duplex) mic_recording_audio_callback((const float*)input, pOutput, frameCount);
    mic_recording_render_end();
#endif
    
    // Recording file path:
    // - Mic OFF: write pattern playback only.
    // - Mic ON: write mix (pattern + mic) to file only.
    // Keep pOutput unchanged to avoid live mic monitoring on speakers.
    if (recording_is_active()) {
        if (mic_input_is_active()) {
            static float mic_buffer[8192]; // Up to 4096 frames stereo
            static float* mix_buffer = NULL;
            static ma_uint32 mix_buffer_samples = 0;
            const ma_uint32 needed_samples = frameCount * 2;
            const float mic_gain = 1.0f; // Simple v1 mix gain

            if (mix_buffer_samples < needed_samples) {
                float* new_buffer = (float*)malloc(needed_samples * sizeof(float));
                if (new_buffer) {
                    if (mix_buffer) free(mix_buffer);
                    mix_buffer = new_buffer;
                    mix_buffer_samples = needed_samples;
                } else {
                    // Allocation failure fallback: keep pattern-only recording.
                    recording_write_frames_from_callback(pOutput, frameCount);
                    return;
                }
            }

            int frames_read = mic_input_read_frames(mic_buffer, frameCount);
            if (frames_read > 0) {
                for (ma_uint32 i = 0; i < frameCount; i++) {
                    const ma_uint32 idx = i * 2;
                    mix_buffer[idx + 0] = pOutput[idx + 0] + (mic_buffer[idx + 0] * mic_gain);
                    mix_buffer[idx + 1] = pOutput[idx + 1] + (mic_buffer[idx + 1] * mic_gain);
                }
                recording_write_frames_from_callback(mix_buffer, frameCount);
            } else {
                recording_write_frames_from_callback(pOutput, frameCount);
            }
        } else {
            recording_write_frames_from_callback(pOutput, frameCount);
        }
    }
    
    // pOutput contains pattern playback for speakers.
}

#ifdef __ANDROID__
// One miniaudio device owns output and input. Reconfiguration leaves the
// SunVox transport intact; it never opens a second, drifting output clock.
int playback_set_builtin_mic_devices(int input, int output) {
    if (input <= 0 || output <= 0) return -1;
    g_builtin_devices.store(((uint64_t)(uint32_t)input << 32) | (uint32_t)output,
        std::memory_order_release);
    return 0;
}

static void builtin_route_notification(const ma_device_notification* notification) {
    if (g_mic_duplex.load() &&
        (notification->type == ma_device_notification_type_rerouted ||
         notification->type == ma_device_notification_type_stopped)) {
        mic_recording_report_route_error();
    }
}

int playback_set_mic_duplex(int enabled) {
    if (!g_initialized || g_offline_rendering || recording_is_active()) return -1;
    if (g_mic_duplex == enabled && g_audio_device_initialized) return 0;
    const uint64_t devices = g_builtin_devices.load(std::memory_order_acquire);
    const int builtin_input = (int)(devices >> 32), builtin_output = (int)(uint32_t)devices;
    if (enabled && (builtin_input <= 0 || builtin_output <= 0)) return -1;
    g_mic_duplex.store(0); // Explicit teardown is not a hardware route failure.
    if (g_audio_device_initialized) {
        ma_device_stop(&g_audio_device);
        ma_device_uninit(&g_audio_device);
        g_audio_device_initialized = 0;
    }
    ma_device_config config = ma_device_config_init(enabled ? ma_device_type_duplex : ma_device_type_playback);
    ma_device_id input_id{}, output_id{};
    config.playback.format = ma_format_f32;
    config.playback.channels = 2;
    if (enabled) {
        config.capture.format = ma_format_f32;
        config.capture.channels = 1;
        input_id.aaudio = builtin_input;
        output_id.aaudio = builtin_output;
        config.capture.pDeviceID = &input_id;
        config.playback.pDeviceID = &output_id;
        config.aaudio.noAutoStartAfterReroute = MA_TRUE;
        config.notificationCallback = builtin_route_notification;
    }
    config.sampleRate = 48000;
    config.dataCallback = audio_callback;
    const ma_backend backend = ma_backend_aaudio;
    const ma_backend normal_backend = ma_backend_opensl;
    const ma_result initialized = enabled
        ? ma_device_init_ex(&backend, 1, NULL, &config, &g_audio_device)
        : ma_device_init_ex(&normal_backend, 1, NULL, &config, &g_audio_device);
    if (initialized != MA_SUCCESS) {
        g_mic_duplex = 0;
        return -1;
    }
    if (enabled && (AAudioStream_getDeviceId((AAudioStream*)g_audio_device.aaudio.pStreamCapture) != builtin_input ||
                    AAudioStream_getDeviceId((AAudioStream*)g_audio_device.aaudio.pStreamPlayback) != builtin_output)) {
        ma_device_uninit(&g_audio_device);
        return -1; // Never silently fall back to an external/default route.
    }
    g_audio_device_initialized = 1;
    g_mic_duplex = enabled;
    g_device_limiter.reset();
    if (ma_device_start(&g_audio_device) != MA_SUCCESS) {
        ma_device_uninit(&g_audio_device);
        g_audio_device_initialized = 0;
        g_mic_duplex = 0;
        return -1;
    }
    return 0;
}
#endif

#ifdef __APPLE__
static void stop_fade_cancel_and_restore_unity(void);
int playback_suspend_device_for_mic(void) {
    if (!g_initialized || g_offline_rendering || recording_is_active()) return -1;
    stop_fade_cancel_and_restore_unity();
    // Handoff only the hardware renderer. A live MIC selection keeps the
    // SunVox transport and voices at their current position.
    if (!g_sequencer_playing) sunvox_wrapper_stop();
    g_mic_owns_renderer.store(true, std::memory_order_release);
    if (g_audio_device_initialized) ma_device_stop(&g_audio_device);
    return 0;
}

void playback_resume_device_after_mic(void) {
    @autoreleasepool {
        AVAudioSession* session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault
                    options:AVAudioSessionCategoryOptionMixWithOthers | AVAudioSessionCategoryOptionDefaultToSpeaker error:nil];
        [session setActive:YES error:nil];
    }
    g_mic_owns_renderer.store(false, std::memory_order_release);
    playback_resume_audio_device();
}

void playback_render_voice(float* output, int frames) {
    // Exactly one hardware callback owns SunVox while Mic test is enabled.
    if (sv_audio_callback(output, frames, 0, sv_get_ticks()) < 0)
        memset(output, 0, frames * 2 * sizeof(float));
}
#endif

// Recover an interrupted hardware renderer without changing transport state.
int playback_resume_audio_device(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_offline_rendering) return -1;
    if (!g_initialized || !g_audio_device_initialized) return -1;
#ifdef __APPLE__
    // AVAudioEngine is the sole renderer while MIC owns the output. Starting
    // miniaudio as well would advance SunVox from two hardware callbacks.
    if (g_mic_owns_renderer.load(std::memory_order_acquire)) return 0;
    @autoreleasepool {
        NSError* error = nil;
        if (![[AVAudioSession sharedInstance] setActive:YES error:&error]) {
            prnt_err("Audio session resume failed: %s", error.localizedDescription.UTF8String);
            return -1;
        }
    }
#endif
    // CoreAudio's interruption handler stops miniaudio but does not restart it
    // when the interruption ends. Starting an already running device is safe.
    const ma_result result = ma_device_start(&g_audio_device);
    if (result != MA_SUCCESS) {
        prnt_err("Audio output resume failed: %d", result);
        return -1;
    }
    return 0;
}

// Polling timer for state sync
static pthread_t g_poll_thread;
static std::atomic<int> g_poll_thread_running{0};

// Forward declarations
static void* poll_thread_func(void* arg);
static void update_current_step_from_sunvox(void);
static int sunvox_is_actually_playing(void);
static void audio_callback(ma_device* device, void* output, const void* input, ma_uint32 frameCount);
static void log_enhanced_playback_state(const char* event);
static void* stop_fade_thread_func(void* arg);
static void request_stop_with_fade(void);
static void stop_fade_cancel_and_restore_unity(void);

typedef struct {
    uint32_t generation;
} StopFadeThreadArgs;

// Forward for master volume
extern "C" int sv_volume(int slot, int vol);

static void stop_fade_cancel_and_restore_unity(void) {
    pthread_mutex_lock(&g_stop_fade_mutex);
    g_stop_fade_generation++;
    g_stop_fade_in_progress = 0;
    pthread_mutex_unlock(&g_stop_fade_mutex);
    sunvox_wrapper_set_final_output_gain(1.0f);
}

static void* stop_fade_thread_func(void* arg) {
    StopFadeThreadArgs* args = (StopFadeThreadArgs*)arg;
    const uint32_t generation = args ? args->generation : 0;
    if (args) free(args);

    const int steps = STOP_FADE_MS / STOP_FADE_STEP_MS;
    for (int i = steps; i >= 0; i--) {
        {
            // Check and apply under the same control owner as Start. An old
            // worker cannot pass the check, wait behind Start, then alter it.
            NativeStateLock state_lock(native_state_mutex());
            pthread_mutex_lock(&g_stop_fade_mutex);
            const int should_continue = g_stop_fade_in_progress &&
                g_stop_fade_generation == generation && g_initialized;
            pthread_mutex_unlock(&g_stop_fade_mutex);
            if (!should_continue) return NULL;
            const float gain = (float)i / (float)steps;
            sunvox_wrapper_set_final_output_gain(gain);
        }
        usleep(STOP_FADE_STEP_MS * 1000);
    }

    NativeStateLock state_lock(native_state_mutex());
    pthread_mutex_lock(&g_stop_fade_mutex);
    const int should_finalize =
        g_stop_fade_in_progress &&
        g_stop_fade_generation == generation;
    if (should_finalize) {
        g_stop_fade_in_progress = 0;
    }
    pthread_mutex_unlock(&g_stop_fade_mutex);

    if (should_finalize) {
        sunvox_wrapper_stop();
    }
    return NULL;
}

static void request_stop_with_fade(void) {
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;

    pthread_mutex_lock(&g_stop_fade_mutex);
    if (g_stop_fade_in_progress) {
        pthread_mutex_unlock(&g_stop_fade_mutex);
        return;
    }
    g_stop_fade_in_progress = 1;
    const uint32_t generation = ++g_stop_fade_generation;
    pthread_mutex_unlock(&g_stop_fade_mutex);

    StopFadeThreadArgs* args = (StopFadeThreadArgs*)malloc(sizeof(StopFadeThreadArgs));
    if (!args) {
        sunvox_wrapper_stop();
        sunvox_wrapper_set_final_output_gain(1.0f);
        pthread_mutex_lock(&g_stop_fade_mutex);
        g_stop_fade_in_progress = 0;
        pthread_mutex_unlock(&g_stop_fade_mutex);
        return;
    }
    args->generation = generation;

    pthread_t fade_thread;
    if (pthread_create(&fade_thread, NULL, stop_fade_thread_func, args) != 0) {
        free(args);
        sunvox_wrapper_stop();
        sunvox_wrapper_set_final_output_gain(1.0f);
        pthread_mutex_lock(&g_stop_fade_mutex);
        g_stop_fade_in_progress = 0;
        pthread_mutex_unlock(&g_stop_fade_mutex);
        return;
    }
    pthread_detach(fade_thread);
}

// Initialize playback system
int playback_init(void) {
    if (g_offline_rendering) return -1;
    if (g_initialized) {
        prnt_debug("🔄 [PLAYBACK] Re-initializing: running cleanup first");
        playback_cleanup();
    }
    
    prnt_debug("🎵 [PLAYBACK] Initializing playback system (SunVox backend)");
    
    // Initialize sample bank
    sample_bank_init();
    
    // Reset playback state
    g_sequencer_playing = 0;
    g_playback_state.bpm = 120;
    g_current_step = -1;
    g_playback_state.song_mode = 0;
    g_playback_state.master_gain_db = 0;
    g_playback_state.master_distortion = 0;
    g_playback_state.master_delay = {1, 25, 0};
    g_playback_state.current_section = 0;
    g_playback_state.current_section_loop = 0;
    g_playback_state.region_start = 0;
    g_playback_state.region_end = 16;
    
    // Initialize section loops
    for (int i = 0; i < MAX_SECTIONS; i++) {
        g_playback_state.sections_loops_num_storage[i] = DEFAULT_SECTION_LOOPS;
    }
    
    // Initialize FFI-visible state
    g_playback_state.version = 0;
    state_write_begin();
    state_update_prefix();
    state_write_end();
    
    // Initialize SunVox
    int result = sunvox_wrapper_init();
    if (result < 0) {
        prnt_err("❌ [PLAYBACK] Failed to initialize SunVox");
        return -1;
    }
    
    // Set initial BPM
    sunvox_wrapper_set_bpm(g_playback_state.bpm);
    sunvox_wrapper_set_master_delay(g_playback_state.master_delay);
    
    // Create patterns for existing sections (table_init() was called before SunVox init)
    int sections_count = table_get_sections_count();
    for (int i = 0; i < sections_count; i++) {
        int section_length = table_get_section_step_count(i);
        sunvox_wrapper_create_section_pattern(i, section_length);
    }
    
    
    // Pre-configure iOS audio session BEFORE miniaudio initializes.
    // Using PlayAndRecord + MixWithOthers from the start ensures that when the
    // microphone is later enabled, the session category doesn't change and iOS
    // does not send an interruption event to the miniaudio device (which would
    // silence SunVox output for the rest of the session).
#ifdef __APPLE__
    @autoreleasepool {
        AVAudioSession* session = [AVAudioSession sharedInstance];
        NSError* avErr = nil;
        [session setCategory:AVAudioSessionCategoryPlayAndRecord
                        mode:AVAudioSessionModeDefault
                     options:AVAudioSessionCategoryOptionMixWithOthers |
                             AVAudioSessionCategoryOptionDefaultToSpeaker
                       error:&avErr];
        if (avErr) {
            prnt("⚠️ [PLAYBACK] Audio session category warning: %s",
                 [[avErr localizedDescription] UTF8String]);
            avErr = nil;
        }
        [session setPreferredSampleRate:48000.0 error:&avErr];
        avErr = nil;
        [session setActive:YES error:&avErr];
        if (avErr) {
            prnt("⚠️ [PLAYBACK] Audio session activate warning: %s",
                 [[avErr localizedDescription] UTF8String]);
        }
        prnt("🔎 [PLAYBACK] Session before ma_device_init: category=%s options=0x%lx rate=%.0f",
             [[session category] UTF8String] ?: "unknown",
             (unsigned long)[session categoryOptions],
             [session sampleRate]);
        prnt("✅ [PLAYBACK] iOS audio session pre-configured: PlayAndRecord + MixWithOthers");
    }
#endif

    // Initialize audio device
    // This creates the audio output that will call our callback
    ma_device_config deviceConfig = ma_device_config_init(ma_device_type_playback);
    deviceConfig.playback.format = ma_format_f32;      // Float32 (matches SunVox)
    deviceConfig.playback.channels = 2;                 // Stereo
    deviceConfig.sampleRate = 48000;                    // 48kHz (matches SunVox)
    deviceConfig.dataCallback = audio_callback;
    deviceConfig.pUserData = NULL;
    
#ifdef __ANDROID__
    const ma_backend normal_backend = ma_backend_opensl;
    ma_result audio_result = ma_device_init_ex(&normal_backend, 1, NULL, &deviceConfig, &g_audio_device);
#else
    ma_result audio_result = ma_device_init(NULL, &deviceConfig, &g_audio_device);
#endif
    if (audio_result != MA_SUCCESS) {
        prnt_err("❌ [PLAYBACK] Failed to initialize audio device: %d", audio_result);
        sunvox_wrapper_cleanup();
        return -1;
    }
#ifdef __APPLE__
    @autoreleasepool {
        AVAudioSession* session = [AVAudioSession sharedInstance];
        prnt("🔎 [PLAYBACK] Session after ma_device_init: category=%s options=0x%lx rate=%.0f",
             [[session category] UTF8String] ?: "unknown",
             (unsigned long)[session categoryOptions],
             [session sampleRate]);
    }
#endif
    g_audio_device_initialized = 1;
    
    // Start audio device
    g_device_limiter.reset();
    audio_result = ma_device_start(&g_audio_device);
    if (audio_result != MA_SUCCESS) {
        prnt_err("❌ [PLAYBACK] Failed to start audio device: %d", audio_result);
        ma_device_uninit(&g_audio_device);
        g_audio_device_initialized = 0;
        sunvox_wrapper_cleanup();
        return -1;
    }
    
    g_initialized = 1;
    prnt("✅ [PLAYBACK] Playback system initialized (BPM: %d)", g_playback_state.bpm);
    prnt("✅ [PLAYBACK] Audio device started (48kHz, stereo, float32)");
    
    // PERFORMANCE OPTIMIZATION: Pre-initialize microphone engine at startup
    // This eliminates the ~500ms delay on first mic button press
    // The engine is created but not capturing (no permission needed yet)
    prnt("🎙️ [PLAYBACK] Pre-initializing microphone engine for instant activation...");
    int mic_result = mic_input_init();
    if (mic_result == 0) {
        prnt("✅ [PLAYBACK] Microphone engine pre-initialized (ready for instant activation)");
    } else {
        prnt("⚠️ [PLAYBACK] Microphone pre-initialization failed (code: %d) - will init on first use", mic_result);
    }
    
    // Seed undo/redo baseline
    UndoRedoManager_record();
    
    // Start polling thread for state sync
    g_poll_thread_running = 1;
    pthread_create(&g_poll_thread, NULL, poll_thread_func, NULL);
    
    return 0;
}

// Cleanup playback system
void playback_cleanup(void) {
    if (g_offline_rendering || !g_initialized) return;
#if defined(__APPLE__) || defined(__ANDROID__)
    mic_recording_shutdown();
#endif
    
    prnt("🧹 [PLAYBACK] Cleaning up playback system");
    
    // Stop playback (request fade for regular path), then force immediate stop for teardown.
    playback_stop();
    stop_fade_cancel_and_restore_unity();
    sunvox_wrapper_stop();
    
    // Stop recording if active (recording module handles its own cleanup)
    if (recording_is_active()) {
        recording_stop();
    }
    
    // Stop polling thread
    if (g_poll_thread_running) {
        g_poll_thread_running = 0;
        pthread_join(g_poll_thread, NULL);
    }
    
    // Stop and cleanup audio device
    if (g_audio_device_initialized) {
        ma_device_stop(&g_audio_device);
        ma_device_uninit(&g_audio_device);
        g_audio_device_initialized = 0;
        prnt("✅ [PLAYBACK] Audio device stopped and cleaned up");
    }
    
    // Cleanup SunVox
    sunvox_wrapper_cleanup();
    
    // Cleanup sample bank
    sample_bank_cleanup();
    
    g_initialized = 0;
    
    // Update state
    state_write_begin();
    g_sequencer_playing = 0;
    state_update_prefix();
    state_write_end();
    
    prnt("✅ [PLAYBACK] Cleanup complete");
}

// Start sequencer playback
int playback_start(int bpm, int start_step) {
    NativeStateLock state_lock(native_state_mutex());
    prnt("▶️ [PLAYBACK START] === START CALLED ===");
    prnt("▶️ [PLAYBACK START] bpm=%d, start_step=%d", bpm, start_step);
    
    if (!g_initialized) {
        prnt_err("❌ [PLAYBACK] Not initialized");
        return -1;
    }

    if (playback_resume_audio_device() != 0) return -1;

    const int start_bpm = bpm >= MIN_BPM && bpm <= MAX_BPM ? bpm : g_playback_state.bpm;
    if (bpm >= MIN_BPM && bpm <= MAX_BPM) {
        sunvox_wrapper_set_bpm(bpm);
    }
    
    // Use the currently selected section from the global state as the source of truth.
    int section_index = g_playback_state.current_section;
    const int sections_count = table_get_sections_count();
    if (sections_count <= 0) return -1;
    section_index = std::max(0, std::min(sections_count - 1, section_index));
    
    // Configure SunVox for song/loop mode, starting with our target section.
    // This will also reset the engine's internal loop counter via sv_set_pattern_loop_count()
    sunvox_wrapper_set_playback_mode(g_playback_state.song_mode, section_index, 0);
    
    const int render_lock = sunvox_wrapper_lock_state();
    if (render_lock <= 0) return -1;
    if (sunvox_wrapper_seek_section(section_index, 1) < 0) {
        sunvox_wrapper_unlock_state(render_lock);
        return -1;
    }
    // Start uses the same nonblocking, coalesced running seek as navigation.
    // Old queued STOP/PLAY commands cannot replace this accepted target.
    stop_fade_cancel_and_restore_unity();
    state_write_begin();
    g_playback_state.bpm = start_bpm;
    g_playback_state.current_section = section_index;
    g_playback_state.current_section_loop = 0;
    g_current_step = table_get_section_start_step(section_index);
    g_sequencer_playing = 1;
    g_consecutive_stopped_count = 0;  // Reset consecutive stopped counter
    state_update_prefix();
    state_write_end();
    sunvox_wrapper_unlock_state(render_lock);
    
    prnt("▶️ [PLAYBACK] Started sequencer (BPM: %d, section: %d, mode: %s)", 
         bpm, section_index, g_playback_state.song_mode ? "song" : "loop");
    
    // Log enhanced playback state on start
    log_enhanced_playback_state("PLAYBACK STARTED");
    
    return 0;
}

// Stop sequencer playback
void playback_stop(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_offline_rendering) return;
    sunvox_preview_stop();
#if defined(__APPLE__) || defined(__ANDROID__)
    mic_recording_stop();
#endif
    prnt_debug("⏹️ [PLAYBACK STOP] === STOP CALLED ===");
    prnt_debug("⏹️ [PLAYBACK STOP] Stack trace would show caller (if available)");
    
    // Log enhanced playback state before stopping
    log_enhanced_playback_state("PLAYBACK STOPPING");
    
    g_sequencer_playing = 0;
    g_current_step = -1;
    
    request_stop_with_fade();
    
    prnt_debug("⏹️ [PLAYBACK] Stopped sequencer");
    
    state_write_begin();
    g_playback_state.current_section_loop = 0;
    state_update_prefix();
    state_write_end();
}

uint32_t playback_render_generation(void) {
    g_render_progress = 0;
    return g_render_generation.load();
}

void playback_cancel_render(void) {
    ++g_render_generation;
}

int playback_render_cancelled(uint32_t generation) {
    return generation != g_render_generation;
}

int playback_render_progress(void) {
    return g_render_progress.load();
}

namespace {
constexpr int kRenderRate = 48000;
constexpr int kRenderBlock = 1024;
constexpr int kRenderTailFrames = 2 * kRenderRate;
constexpr int kRenderTailFadeFrames = kRenderRate / 2;
constexpr int kRenderClockTolerance = 2 * kRenderRate;
constexpr float kRenderSilence = .0001f;  // -80 dBFS
thread_local int* g_render_song_end_offset = nullptr;

// The device is drained before use. Consume queued transport and DSP-clean
// commands without sending the old project's tails to the output file.
void reset_offline_transport() {
    sv_lock_slot(SUNVOX_SLOT);
    sv_stop_async(SUNVOX_SLOT);
    sv_send_event(SUNVOX_SLOT, 0, NOTECMD_CLEAN_SYNTHS, 0, 0, 0, 0);
    sv_unlock_slot(SUNVOX_SLOT);
    float discarded[2]{};
    sv_audio_callback(discarded, 1, 0, sv_get_ticks());
}

struct OfflineTransport {
    bool owns_engine = false;
    bool restore_transport = false;
    ~OfflineTransport() {
        if (!owns_engine) return;
        NativeStateLock control(native_state_mutex());
        if (restore_transport) {
            reset_offline_transport();
            const int selected = g_playback_state.current_section;
            sunvox_wrapper_set_playback_mode(g_playback_state.song_mode, selected, 0);
            sunvox_wrapper_seek_section(selected, 0);
        }
        // The foreground UI resumes hardware only after this handoff.
        g_offline_rendering = false;
    }
};
}  // namespace

extern "C" void hypnopitch_song_end(int frame_offset) {
    if (g_render_song_end_offset) *g_render_song_end_offset = frame_offset;
}

int64_t playback_render_wav(const char* path, uint32_t generation) {
    OfflineTransport transport;
    int64_t estimated_frames = 0;
    {
        NativeStateLock control(native_state_mutex());
        if (generation != g_render_generation) return -2;
        if (!g_initialized || !g_audio_device_initialized || g_offline_rendering ||
            g_mic_duplex || g_sequencer_playing || recording_is_active()) return -1;
#ifdef __APPLE__
        if (g_mic_owns_renderer) return -1;
#endif
        const int sections = table_get_sections_count();
        if (sections <= 0 || g_playback_state.bpm <= 0) return -1;
        int64_t steps = 0;
        for (int section = 0; section < sections; ++section) {
            const int repeats = g_playback_state.sections_loops_num_storage[section];
            if (repeats < 1) return -1;
            steps += int64_t(table_get_section_step_count(section)) * repeats;
        }
        estimated_frames = steps * kRenderRate * 15 / g_playback_state.bpm;
        // Float32 stereo uses eight bytes per frame. Bound the scratch WAV size,
        // including the render clock tolerance and the largest possible tail.
        if (estimated_frames <= 0 ||
            (estimated_frames + kRenderClockTolerance + kRenderTailFrames + kRenderBlock) * 8 + 4096
                > UINT32_MAX) return -4;
        stop_fade_cancel_and_restore_unity();
        sunvox_preview_stop();
        g_offline_rendering = true;
        transport.owns_engine = true;
    }
    // Stopping a device can join its callback. Do that outside native ownership.
    if (ma_device_is_started(&g_audio_device) &&
        ma_device_stop(&g_audio_device) != MA_SUCCESS) return -1;

    ma_encoder encoder{};
    const auto config = ma_encoder_config_init(ma_encoding_format_wav, ma_format_f32, 2, kRenderRate);
    if (ma_encoder_init_file(path, &config, &encoder) != MA_SUCCESS) return -3;

    int64_t result = -1;
    bool started;
    {
        NativeStateLock control(native_state_mutex());
        transport.restore_transport = true;
        reset_offline_transport();
        sunvox_wrapper_set_playback_mode(1, 0, 0);
        started = sunvox_wrapper_seek_section(0, 1) == 0;
    }

    int64_t frames = 0;
    int64_t song_end = -1;
    int64_t tail_end = -1;
    int64_t audible_end = -1;
    const uint32_t epoch = sv_get_ticks();
    const uint64_t ticks_per_second = sv_get_ticks_per_second();
    float pcm[kRenderBlock * 2];
    while (started) {
        if (generation != g_render_generation) { result = -2; break; }
        const int count = song_end < 0 ? kRenderBlock : std::min<int64_t>(kRenderBlock, tail_end - frames);
        const uint32_t timestamp = epoch + frames * ticks_per_second / kRenderRate;
        int song_end_offset = -1;
        g_render_song_end_offset = &song_end_offset;
        const int rendered = sv_audio_callback(pcm, count, 0, timestamp);
        g_render_song_end_offset = nullptr;
        if (rendered < 0) break;
        if (song_end < 0 && sv_end_of_song(SUNVOX_SLOT) == 1) {
            if (song_end_offset < 0 || song_end_offset > count) break;
            song_end = frames + song_end_offset;
            if (song_end + kRenderClockTolerance < estimated_frames ||
                song_end > estimated_frames + kRenderClockTolerance) break;
            tail_end = song_end + kRenderTailFrames;
            audible_end = song_end;
        }
        if (song_end >= 0) {
            const int tail_start = std::max<int64_t>(0, song_end - frames);
            for (int frame = tail_start; frame < count; ++frame) {
                float* stereo = pcm + frame * 2;
                const int64_t remaining = tail_end - (frames + frame + 1);
                // Measure before fading so the automatic fade can reach zero.
                if (fabsf(stereo[0]) >= kRenderSilence || fabsf(stereo[1]) >= kRenderSilence)
                    audible_end = frames + frame + 1;
                if (remaining >= kRenderTailFadeFrames - 1) continue;
                const float gain = 0.5 - 0.5 * cos(3.14159265358979323846 * remaining /
                    (kRenderTailFadeFrames - 1));
                stereo[0] *= gain;
                stereo[1] *= gain;
            }
        }
        ma_uint64 written = 0;
        if (ma_encoder_write_pcm_frames(&encoder, pcm, count, &written) != MA_SUCCESS ||
            written != count) { result = -3; break; }
        frames += count;
        if (song_end >= 0 && frames == tail_end) {
            // Keep gaps between echoes and any intentional silence in the song.
            // The finalizer copies only this audible prefix of the scratch WAV.
            result = audible_end;
            break;
        }
        if (song_end < 0 && frames > estimated_frames + kRenderClockTolerance) break;
        g_render_progress = int(std::min<int64_t>(99, frames * 100 / estimated_frames));
    }
    ma_encoder_uninit(&encoder);
    return generation == g_render_generation ? result : -2;
}

// Set BPM
void playback_set_bpm(int bpm) {
    NativeStateLock state_lock(native_state_mutex());
    if (bpm >= MIN_BPM && bpm <= MAX_BPM) {
        g_playback_state.bpm = bpm;
        sunvox_wrapper_set_bpm(bpm);
        
        prnt_debug("🎵 [PLAYBACK] BPM changed to %d", bpm);
        
        state_write_begin();
        state_update_prefix();
        state_write_end();
        
        UndoRedoManager_record();
    } else {
        prnt_err("❌ [PLAYBACK] Invalid BPM: %d", bpm);
    }
}

// Set playback region
void playback_set_region(int start, int end) {
    NativeStateLock state_lock(native_state_mutex());
    g_playback_state.region_start = start;
    g_playback_state.region_end = end;
    
    // In multi-pattern mode, regions are handled via timeline
    // Just update state for UI
    
    prnt_debug("🎭 [PLAYBACK] Set playback region: %d to %d", start, end);
    
    state_write_begin();
    state_update_prefix();
    state_write_end();
    
    UndoRedoManager_record();
}

// Set playback mode
void playback_set_mode(int song_mode) {
    NativeStateLock state_lock(native_state_mutex());
    int was_loop_mode = !g_playback_state.song_mode;
    
    prnt_debug("🎵 [PLAYBACK] === PLAYBACK MODE CHANGE ===");
    prnt_debug("🎵 [PLAYBACK] Old mode: %s, New mode: %s", 
         was_loop_mode ? "loop" : "song", song_mode ? "song" : "loop");
    prnt_debug("🎵 [PLAYBACK] g_sequencer_playing: %d", g_sequencer_playing);
    prnt_debug("🎵 [PLAYBACK] Counter BEFORE mode change: section=%d, loop=%d", 
         g_playback_state.current_section, g_playback_state.current_section_loop);
    
    // If switching TO loop mode from song mode, determine which section and loop we're currently in
    // Preserve exact position so counter stays frozen at current loop value
    if (!song_mode && !was_loop_mode && g_sequencer_playing) {
        // Song → Loop: Find current section AND loop based on timeline position
        int current_line = sunvox_wrapper_get_current_line();
        if (current_line >= 0) {
            int sections_count = table_get_sections_count();
            int timeline_pos = 0;
            int found = 0;
            
            for (int i = 0; i < sections_count && !found; i++) {
                int section_steps = table_get_section_step_count(i);
                int loops = g_playback_state.sections_loops_num_storage[i];
                int section_total_lines = section_steps * loops;
                
                if (current_line >= timeline_pos && current_line < timeline_pos + section_total_lines) {
                    // We're in section i - now find which loop
                    int offset_in_section = current_line - timeline_pos;
                    int loop_num = offset_in_section / section_steps;
                    
                    g_playback_state.current_section = i;
                    g_playback_state.current_section_loop = loop_num;
                    
                    prnt_debug("🎯 [PLAYBACK] Song→Loop: Detected section %d, loop %d/%d (at line %d)", 
                         i, loop_num + 1, loops, current_line);
                    prnt("🔒 [PLAYBACK] Counter will freeze at %d/%d in loop mode", loop_num + 1, loops);
                    found = 1;
                } else {
                    timeline_pos += section_total_lines;
                }
            }
        }
    }
    
    // CRITICAL: Update SunVox FIRST, before updating our flags
    // This prevents poll thread from seeing new mode while SunVox has old state
    sunvox_wrapper_set_playback_mode(song_mode, g_playback_state.current_section, g_playback_state.current_section_loop);
    
    // Reset consecutive stopped counter (mode change might cause transient state)
    g_consecutive_stopped_count = 0;
    
    // If switching from loop to song mode, calculate the actual loop number from physical position
    // This ensures seamless transition: if we're at line 21 in a 16-line pattern, we're in loop 2/4
    if (song_mode && was_loop_mode && g_sequencer_playing) {
        int current_line = sunvox_wrapper_get_current_line();
        if (current_line >= 0) {
            // Calculate which loop we're physically in
            int section_steps = table_get_section_step_count(g_playback_state.current_section);
            int pattern_x = sunvox_wrapper_get_section_pattern_x(g_playback_state.current_section);
            int offset_from_start = current_line - pattern_x;
            int loop_num = offset_from_start / section_steps;
            
            // Update to the actual loop we're in
            g_playback_state.current_section_loop = loop_num;
            
            prnt_debug("🔄 [PLAYBACK] Loop→Song: Calculated actual loop from position: %d/%d (line=%d, offset=%d, steps=%d)",
                 loop_num + 1, g_playback_state.sections_loops_num_storage[g_playback_state.current_section],
                 current_line, offset_from_start, section_steps);
        }
    }
    
    // NOW update our state flags
    // 
    // Loop counter behavior:
    // - Song→Loop: Counter detected and frozen at current timeline position
    // - Loop→Song: Counter calculated from physical position, then updates naturally
    // - In loop mode: Counter frozen (stays at value when entering loop mode)
    // - In song mode: Counter updates naturally as playhead progresses through timeline
    
    // Update state (after SunVox is updated)
    state_write_begin();
    g_playback_state.song_mode = song_mode;
    // Note: current_section and current_section_loop were updated above based on actual position
    state_update_prefix();
    state_write_end();
    
    prnt_debug("🎵 [PLAYBACK] Counter AFTER mode change: section=%d, loop=%d", 
         g_playback_state.current_section, g_playback_state.current_section_loop);
    prnt_debug("🎵 [PLAYBACK] Mode change complete - NO stop/start called");
    prnt_debug("🎵 [PLAYBACK] === PLAYBACK MODE CHANGE DONE ===");
    
    UndoRedoManager_record();
}

// All section-navigation exports resolve current native mode/playing state here.
// Flutter's cached projection must not select a different transport algorithm.
static void switch_to_section_at_start(int section_index) {
    NativeStateLock state_lock(native_state_mutex());
    const int sections_count = table_get_sections_count();
    if (sections_count <= 0) return;
    section_index = std::max(0, std::min(sections_count - 1, section_index));
    const int was_playing = g_sequencer_playing;
    const int section_start_step = table_get_section_start_step(section_index);
    const int section_steps_num = table_get_section_step_count(section_index);
    const int render_lock = sunvox_wrapper_lock_state();
    if (render_lock <= 0) return;
    if (sunvox_wrapper_seek_section(section_index, was_playing) < 0) {
        sunvox_wrapper_unlock_state(render_lock);
        return;
    }
    state_write_begin();
    g_playback_state.current_section = section_index;
    g_playback_state.current_section_loop = 0;
    g_current_step = was_playing ? section_start_step : -1;
    g_playback_state.region_start = section_start_step;
    g_playback_state.region_end = section_start_step + section_steps_num;
    g_consecutive_stopped_count = 0;
    sunvox_wrapper_apply_section_mixer(section_index);
    state_update_prefix();
    state_write_end();
    sunvox_wrapper_unlock_state(render_lock);
}

void switch_to_section_immediate(int section_index) { switch_to_section_at_start(section_index); }
void switch_to_section_seamless_song_mode(int section_index) { switch_to_section_at_start(section_index); }
void switch_to_section(int section_index) { switch_to_section_at_start(section_index); }

// Called with native control and SunVox render exclusion during section insert.
void playback_insert_section_loops(int index, int old_count, int source) {
    auto& counts = g_playback_state.sections_loops_num_storage;
    const int copied = std::max(MIN_SECTION_LOOPS, counts[source]);
    state_write_begin();
    for (int i = old_count; i > index; --i) counts[i] = counts[i - 1];
    counts[index] = copied;
    state_update_prefix();
    state_write_end();
}

// Set section loops count
void playback_set_section_loops_num(int section, int loops) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= MAX_SECTIONS) {
        prnt_err("❌ [PLAYBACK] Invalid section index: %d", section);
        return;
    }
    
    if (loops < MIN_SECTION_LOOPS || loops > MAX_SECTION_LOOPS) {
        prnt_err("❌ [PLAYBACK] Invalid loop count: %d", loops);
        return;
    }
    
    const int render_lock = sunvox_wrapper_lock_state();
    state_write_begin();
    g_playback_state.sections_loops_num_storage[section] = loops;
    sunvox_wrapper_set_section_loop_count(section, loops);
    state_update_prefix();
    state_write_end();
    sunvox_wrapper_unlock_state(render_lock);
    
    prnt_debug("🔁 [PLAYBACK] Set section %d loops to %d", section, loops);
    UndoRedoManager_record();
}

// Get playback state pointer
const PlaybackState* playback_get_state_ptr(void) {
    return &g_playback_state;
}

double playback_get_section_position(int section) {
    NativeAudioEditLock render;
    if (!render || !g_initialized || g_offline_rendering ||
        !g_sequencer_playing || g_playback_state.current_section != section ||
        sunvox_wrapper_section_seek_pending()) {
        return -1;
    }
    const int start = sunvox_wrapper_get_section_pattern_x(section);
    const int rows = table_get_section_step_count(section);
    // Ignore display history from before a section seek or loop wrap.
    const int line = sv_get_current_line2(SUNVOX_SLOT);
    const int render_line = sv_get_render_line(SUNVOX_SLOT);
    const double row = line / 32.0 - start;
    return row >= 0 && row < rows && render_line >= start &&
        render_line < start + rows && render_line >= line / 32 &&
        render_line - line / 32 <= 1 ? row : -1;
}

const PlaybackState* playback_state_get_ptr(void) {
    return &g_playback_state;
}

// Apply playback state
static void apply_playback_state(const PlaybackState* state, int section, int step, int repeat) {
    NativeStateLock state_lock(native_state_mutex());
    if (state == NULL) return;
    SunVoxRenderLock render;
    const bool bpm_changed = g_playback_state.bpm != state->bpm;
    
    state_write_begin();
    g_playback_state.bpm = state->bpm;
    g_playback_state.region_start = state->region_start;
    g_playback_state.region_end = state->region_end;
    g_playback_state.song_mode = state->song_mode;
    // Undo restores edits, not the old transport cursor captured in history.
    // Keep the running section/repeat; the normal engine poll updates its step.
    if (!g_sequencer_playing) {
        g_playback_state.current_section = state->current_section;
        g_playback_state.current_section_loop = state->current_section_loop;
    } else if (section >= 0) {
        g_playback_state.current_section = section;
        g_playback_state.current_section_loop = g_playback_state.song_mode ? repeat : 0;
        g_current_step = step;
    }
    g_playback_state.master_gain_db = bus_gain_db(state->master_gain_db);
    g_playback_state.master_distortion = bus_distortion(state->master_distortion);
    g_playback_state.master_delay = state->master_delay;
    for (int i = 0; i < MAX_SECTIONS; i++) {
        g_playback_state.sections_loops_num_storage[i] = state->sections_loops_num_storage[i];
    }
    state_update_prefix();
    state_write_end();
    
    // Update SunVox settings
    if (bpm_changed) sunvox_wrapper_set_bpm(g_playback_state.bpm);
    // Restoring metadata is not a transport seek. set_region() sends global
    // note-offs; calling it here cuts held notes on every ordinary undo. The
    // render observer handles cells that actually disappeared or changed.
    sunvox_wrapper_set_master_drive(g_playback_state.master_gain_db, g_playback_state.master_distortion);
    sunvox_wrapper_set_master_delay(g_playback_state.master_delay);
    const int mixer_section = sunvox_wrapper_mixer_section(g_playback_state.current_section);
    sunvox_wrapper_apply_section_mixer(mixer_section);
}

void playback_apply_state(const PlaybackState* state) {
    apply_playback_state(state, -1, -1, 0);
}

void playback_apply_prepared_state(const PlaybackState* state, int section, int step, int repeat) {
    apply_playback_state(state, section, step, repeat);
}

// Dummy implementations for compatibility
ma_node_graph* playback_get_node_graph(void) { return NULL; }
void playback_set_smoothing_rise_time(float ms) {}
void playback_set_smoothing_fall_time(float ms) {}
float playback_get_smoothing_rise_time(void) { return DEFAULT_VOLUME_RISE_TIME_MS; }
float playback_get_smoothing_fall_time(void) { return DEFAULT_VOLUME_FALL_TIME_MS; }

// Recording functions are now in recording.mm module

// Helper: Check if SunVox is actually playing (single source of truth)
static int sunvox_is_actually_playing(void) {
    if (!g_initialized || !sunvox_wrapper_is_initialized()) {
        return 0;
    }
    
    // Primary check: sv_end_of_song() - checks the engine's internal playing flag
    // Returns 0 if playing, 1 if stopped
    int stopped = sv_end_of_song(0);
    
    if (stopped) {
        return 0;  // SunVox is stopped
    }
    
    // Secondary check: In song mode with autostop enabled, verify we haven't reached the end
    // This prevents false positives during mode switches
    if (g_playback_state.song_mode) {
        int autostop = sv_get_autostop(0);
        if (autostop) {
            int line = sv_get_current_line(0);
            int song_length = sv_get_song_length_lines(0);
            
            // If we're past the end of the timeline, we should be stopped
            // (but sv_end_of_song might not have updated yet)
            if (line >= song_length) {
                return 0;  // Past end, should be stopped
            }
        }
    }
    
    return 1;  // SunVox is playing
}

// Master output volume (0.0 .. 2.0; unity at 1.0).
void playback_set_master_volume(float volume01) {
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;
    // SunVox uses 256 for unity. Its float output path supports 512 for 200%.
    if (volume01 < 0.0f) volume01 = 0.0f;
    if (volume01 > 2.0f) volume01 = 2.0f;
    int vol256 = (int)(volume01 * 256.0f);
    if (vol256 < 0) vol256 = 0;
    if (vol256 > 512) vol256 = 512;
    // SunVox slot is 0
    int prev = sv_volume(0, vol256);
    (void)prev; // previous volume is not used currently
    prnt_debug("🔊 [PLAYBACK] Master volume set to %d/256 (%.3f)", vol256, volume01);
}

void playback_set_master_reverb(float wet01) {
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;
    sunvox_wrapper_set_master_reverb(wet01);
}

static DelaySettings normalized_delay(int division, int feedback, int amount) {
    return {(uint8_t)(division < 0 ? 0 : division > 4 ? 4 : division),
        (uint8_t)(feedback < 0 ? 0 : feedback > 75 ? 75 : feedback),
        (uint8_t)(amount < 0 ? 0 : amount > 100 ? 100 : amount)};
}

void playback_set_master_delay(int division, int feedback, int amount, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    DelaySettings next = normalized_delay(division, feedback, amount);
    if (memcmp(&next, &g_playback_state.master_delay, sizeof(next)) == 0) {
        if (undo_record) UndoRedoManager_record();
        return;
    }
    state_write_begin();
    g_playback_state.master_delay = next;
    state_write_end();
    sunvox_wrapper_set_master_delay(next);
    if (undo_record) UndoRedoManager_record();
}

int playback_get_master_delay(int field) {
    NativeStateLock state_lock(native_state_mutex());
    const DelaySettings d = g_playback_state.master_delay;
    return field == 0 ? d.division : field == 1 ? d.feedback : field == 2 ? d.amount : 0;
}

void playback_set_section_layer_delay(int section, int layer, int division, int feedback, int amount, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (section < 0 || section >= table_get_sections_count() || layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    {
        SunVoxRenderLock render;
        table_set_section_layer_delay(section, layer, division, feedback, amount, 0);
        if (section == sunvox_wrapper_mixer_section(g_playback_state.current_section))
            sunvox_wrapper_apply_section_layer_delay(section);
    }
    if (undo_record) UndoRedoManager_record();
}

int playback_get_section_layer_delay(int section, int layer, int field) {
    NativeStateLock state_lock(native_state_mutex());
    DelaySettings d = table_get_section_layer_delay(section, layer);
    return field == 0 ? d.division : field == 1 ? d.feedback : field == 2 ? d.amount : 0;
}

void playback_set_master_eq_band(int band, int gain_0_512) {
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;
    sunvox_wrapper_set_master_eq_band(band, gain_0_512);
}

void playback_set_section_layer_reverb(int section, int layer, float send01, float room01, float damp01) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;
    if (section < 0 || section >= MAX_SECTIONS) return;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;

    if (send01 < 0.0f) send01 = 0.0f;
    if (send01 > 1.0f) send01 = 1.0f;
    if (room01 < 0.0f) room01 = 0.0f;
    if (room01 > 1.0f) room01 = 1.0f;
    if (damp01 < 0.0f) damp01 = 0.0f;
    if (damp01 > 1.0f) damp01 = 1.0f;

    int send = (int)(send01 * 255.0f);
    int room = (int)(room01 * 255.0f);
    int damp = (int)(damp01 * 255.0f);
    SunVoxRenderLock render;
    table_set_section_layer_reverb(section, layer, send, room, damp, 0);

    // Apply immediately for currently audible section.
    if (section == sunvox_wrapper_mixer_section(g_playback_state.current_section)) {
        sunvox_wrapper_apply_section_layer_reverb(section);
    }
}

float playback_get_section_layer_reverb_send(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 0.0f;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0.0f;
    int send = table_get_section_layer_reverb_send(section, layer);
    return (float)send / 255.0f;
}

float playback_get_section_layer_reverb_room(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 0.5f;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0.5f;
    int room = table_get_section_layer_reverb_room(section, layer);
    return (float)room / 255.0f;
}

float playback_get_section_layer_reverb_damp(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 0.5f;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0.5f;
    int damp = table_get_section_layer_reverb_damp(section, layer);
    return (float)damp / 255.0f;
}

// Keep symbols exported for Dart FFI (dlsym); may otherwise be dead-stripped when only called from Dart.
void playback_set_section_layer_eq_band(int section, int layer, int band, int db) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;
    if (section < 0 || section >= MAX_SECTIONS) return;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    if (band < 0 || band > 2) return;

    SunVoxRenderLock render;
    table_set_section_layer_eq_band(section, layer, band, db, 0);

    if (section == sunvox_wrapper_mixer_section(g_playback_state.current_section)) {
        sunvox_wrapper_apply_section_layer_eq(section);
    }
}

int playback_get_section_layer_eq_band_db(int section, int layer, int band) {
    if (section < 0 || section >= MAX_SECTIONS) return 0;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 0;
    if (band < 0 || band > 2) return 0;
    return table_get_section_layer_eq_band_db(section, layer, band);
}

void playback_set_section_layer_volume(int section, int layer, float volume01) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;
    if (section < 0 || section >= MAX_SECTIONS) return;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return;
    if (volume01 < 0.0f) volume01 = 0.0f;
    if (volume01 > 2.0f) volume01 = 2.0f;
    // uint8 storage stays ABI-compatible: 128 = unity, 255 = 200%.
    int level = volume01 <= 1.0f
        ? (int)lroundf(volume01 * 128.0f)
        : 128 + (int)lroundf((volume01 - 1.0f) * 127.0f);
    SunVoxRenderLock render;
    table_set_section_layer_volume(section, layer, level, 0);
    if (section == sunvox_wrapper_mixer_section(g_playback_state.current_section)) {
        sunvox_wrapper_apply_section_layer_volume(section);
    }
}

float playback_get_section_layer_volume(int section, int layer) {
    if (section < 0 || section >= MAX_SECTIONS) return 1.0f;
    if (layer < 0 || layer >= MAX_LAYERS_PER_SECTION) return 1.0f;
    int vol = table_get_section_layer_volume(section, layer);
    return vol <= 128 ? (float)vol / 128.0f : 1.0f + (float)(vol - 128) / 127.0f;
}

void playback_set_master_drive(float gain_db, float distortion, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_initialized) return;
    state_write_begin();
    g_playback_state.master_gain_db = bus_gain_db(gain_db);
    g_playback_state.master_distortion = bus_distortion(distortion);
    state_write_end();
    sunvox_wrapper_set_master_drive(g_playback_state.master_gain_db, g_playback_state.master_distortion);
    if (undo_record) UndoRedoManager_record();
}

void playback_set_section_layer_drive(int section, int layer, float gain_db, float distortion, int undo_record) {
    NativeStateLock state_lock(native_state_mutex());
    if (!g_initialized) return;
    {
        SunVoxRenderLock render;
        table_set_section_layer_drive(section, layer, gain_db, distortion, 0);
        if (section == sunvox_wrapper_mixer_section(g_playback_state.current_section))
            sunvox_wrapper_apply_section_layer_drive(section);
    }
    if (undo_record) UndoRedoManager_record();
}

// Enhanced playback logging control (for debugging)
void playback_set_enhanced_logging(int enabled) {
    g_enhanced_playback_logging = enabled;
    prnt("🐛 [PLAYBACK] Enhanced playback logging %s", enabled ? "ENABLED" : "DISABLED");
    if (enabled) {
        prnt("🐛 [PLAYBACK] Enhanced logging will show detailed state on every step");
    }
}

// Polling owns one short control update per tick; sleeps never hold state access.
static void poll_playback_once(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (g_offline_rendering) return;
    if (!g_initialized || !sunvox_wrapper_is_initialized()) return;
    sunvox_preview_flush_pending_cell();
    if (!g_sequencer_playing) return;
    if (sunvox_wrapper_section_seek_pending()) return;
    NativeAudioEditLock render;
    if (!render) return;
    if (!sunvox_is_actually_playing()) {
        ++g_consecutive_stopped_count;
        if (g_consecutive_stopped_count == 1) {
            state_write_begin();
            g_current_step = -1;
            state_update_prefix();
            state_write_end();
        }
        if (g_consecutive_stopped_count >= 3) {
            // Preserve the final Song loop/section, as before.
            state_write_begin();
            g_sequencer_playing = 0;
            state_update_prefix();
            state_write_end();
            g_consecutive_stopped_count = 0;
        }
        return;
    }
    g_consecutive_stopped_count = 0;
    update_current_step_from_sunvox();
}

static void* poll_thread_func(void* arg) {
    (void)arg;
    while (g_poll_thread_running.load(std::memory_order_acquire)) {
        poll_playback_once();
        usleep(16000);
    }
    return NULL;
}

// Enhanced logging helper - shows comprehensive playback state
static void log_enhanced_playback_state(const char* event) {
    if (!g_enhanced_playback_logging) return;
    
    // Get current state
    int sunvox_line = sunvox_wrapper_get_current_line();
    int current_pattern_loop = sunvox_wrapper_get_pattern_current_loop(g_playback_state.current_section);
    int sections_count = table_get_sections_count();
    
    // Header
    prnt("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
    prnt("🐛 [ENHANCED PLAYBACK LOG] %s", event);
    prnt("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
    
    // Playback State Section
    prnt("📊 PLAYBACK STATE:");
    prnt("   Is Playing:       %s", g_sequencer_playing ? "YES ▶️" : "NO ⏸️");
    prnt("   Mode:             %s", g_playback_state.song_mode ? "SONG 🎵" : "LOOP 🔁");
    prnt("   BPM:              %d", g_playback_state.bpm);
    prnt("   Current Step:     %d", g_current_step);
    prnt("   Current Section:  %d / %d", g_playback_state.current_section, sections_count - 1);
    prnt("   Section Loop:     %d / %d (display: %d/%d)", 
         g_playback_state.current_section_loop,
         g_playback_state.sections_loops_num_storage[g_playback_state.current_section] - 1,
         g_playback_state.current_section_loop + 1,
         g_playback_state.sections_loops_num_storage[g_playback_state.current_section]);
    prnt("   Region:           [%d, %d)", g_playback_state.region_start, g_playback_state.region_end);
    prnt("");
    
    // SunVox Engine State Section
    prnt("🎹 SUNVOX ENGINE STATE:");
    prnt("   Current Line:     %d", sunvox_line);
    prnt("   Pattern Loop:     %d", current_pattern_loop);
    prnt("   Pattern X Pos:    %d", sunvox_wrapper_get_section_pattern_x(g_playback_state.current_section));
    prnt("");
    
    // Section Details
    if (g_playback_state.current_section >= 0 && g_playback_state.current_section < sections_count) {
        int section_start = table_get_section_start_step(g_playback_state.current_section);
        int section_steps = table_get_section_step_count(g_playback_state.current_section);
        int section_loops = g_playback_state.sections_loops_num_storage[g_playback_state.current_section];
        
        prnt("📑 CURRENT SECTION [%d] DETAILS:", g_playback_state.current_section);
        prnt("   Start Step:       %d", section_start);
        prnt("   Step Count:       %d", section_steps);
        prnt("   Total Loops:      %d", section_loops);
        prnt("");
        
        // Table Contents for Current Section
        prnt("🎼 TABLE CONTENTS (Section %d, Steps %d-%d):", 
             g_playback_state.current_section, section_start, section_start + section_steps - 1);
        
        // Show table as a grid with sample slots
        int has_any_samples = 0;
        for (int step = section_start; step < section_start + section_steps; step++) {
            char row_buffer[256] = {0};
            snprintf(row_buffer, sizeof(row_buffer), "   Step %3d: ", step);
            int row_has_samples = 0;
            
            for (int col = 0; col < MAX_SEQUENCER_COLS; col++) {
                Cell* cell = table_get_cell(step, col);
                if (cell && cell->sample_slot >= 0) {
                    char cell_str[16];
                    snprintf(cell_str, sizeof(cell_str), "[%2d]", cell->sample_slot);
                    strncat(row_buffer, cell_str, sizeof(row_buffer) - strlen(row_buffer) - 1);
                    row_has_samples = 1;
                    has_any_samples = 1;
                } else {
                    strncat(row_buffer, " -- ", sizeof(row_buffer) - strlen(row_buffer) - 1);
                }
                strncat(row_buffer, " ", sizeof(row_buffer) - strlen(row_buffer) - 1);
            }
            
            // Only print rows that have samples or the current step
            if (row_has_samples || step == g_current_step) {
                if (step == g_current_step) {
                    prnt("%s 👉 CURRENT", row_buffer);
                } else {
                    prnt("%s", row_buffer);
                }
            }
        }
        
        if (!has_any_samples) {
            prnt("   (Section is empty - no samples placed)");
        }
        prnt("");
    }
    
    // All Sections Overview
    prnt("📚 ALL SECTIONS OVERVIEW:");
    for (int i = 0; i < sections_count; i++) {
        int start = table_get_section_start_step(i);
        int steps = table_get_section_step_count(i);
        int loops = g_playback_state.sections_loops_num_storage[i];
        const char* marker = (i == g_playback_state.current_section) ? " 👉" : "   ";
        prnt("%s Section %d: Steps [%d-%d] (%d steps), Loops: %d",
             marker, i, start, start + steps - 1, steps, loops);
    }
    
    prnt("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
    prnt("");
}

// Update current step from SunVox playback position
static void update_current_step_from_sunvox(void) {
    NativeStateLock state_lock(native_state_mutex());
    // A delayed display-history position can refer to the section preceding a
    // seek. Read one coherent render position/counter while excluding rendering.
    NativeAudioEditLock render;
    if (!render || sunvox_wrapper_section_seek_pending()) return;
    int line = sv_get_render_line(SUNVOX_SLOT);
    if (line < 0) {
        return; // Not an error, just means playback is stopped
    }

    // --- Position Calculation ---
    // With the no-clone timeline, we can derive everything from the absolute line number.
    int sections_count = table_get_sections_count();
    int timeline_pos = 0;
    int current_section_from_line = -1;
    int section_start_step = 0;
    int local_line = 0;

    for (int i = 0; i < sections_count; i++) {
        int section_steps = table_get_section_step_count(i);
        if (line >= timeline_pos && line < timeline_pos + section_steps) {
            current_section_from_line = i;
            local_line = line - timeline_pos;
            section_start_step = table_get_section_start_step(i);
            prnt_debug("🎯 [PLAYBACK POS] SunVox line %d → Section %d, local_line %d, section_start_step %d",
                       line, i, local_line, section_start_step);
            break;
        }
        timeline_pos += section_steps;
    }

    if (current_section_from_line == -1) {
        prnt_debug("⚠️ [PLAYBACK POS] SunVox line %d is past end of timeline (max: %d)", line, timeline_pos);
        return; // Playhead is past the end of the known timeline
    }
    
    // --- State Update ---
    // Get the true loop number directly from the SunVox engine.
    int engine_loop = sunvox_wrapper_get_pattern_current_loop(current_section_from_line);
    
    // Calculate the final loop value for the UI. It's only non-zero in song mode.
    int final_loop = g_playback_state.song_mode ? engine_loop : 0;
    
    // Calculate the new global step.
    int new_global_step = section_start_step + local_line;

    // Update state only if something has changed.
    if (g_current_step != new_global_step ||
        g_playback_state.current_section != current_section_from_line ||
        g_playback_state.current_section_loop != final_loop)
    {
        state_write_begin();
        g_current_step = new_global_step;
        g_playback_state.current_section = current_section_from_line;
        g_playback_state.current_section_loop = final_loop;
        state_update_prefix();
        state_write_end();
        
        // Log enhanced playback state on step change
        log_enhanced_playback_state("STEP UPDATE");
    }
}
