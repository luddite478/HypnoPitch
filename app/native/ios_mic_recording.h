#pragma once
#include <stdint.h>
#ifdef __cplusplus
#include <atomic>
#endif

// One native-owned module state, with the same versioned prefix/view pattern as
// TableState and PlaybackState. The worker alone publishes the FFI prefix;
// callback/worker atomics are canonical storage in this same module object.
typedef struct MicRecordingNativeState {
#ifdef __cplusplus
    std::atomic<uint32_t> version{0};
#else
    uint32_t version;
#endif
    int32_t phase;
    float level;
    float seconds;
    int32_t progress;
    int32_t model;
    int32_t input;
    int32_t backing_db;
    int32_t calibrating;
    int32_t take_section;
    int32_t take_start_step; // Fixed punch-in row; later Song sections start at their first row.
    int32_t recording_column;
    uint64_t rendered_frames;
    uint64_t input_frames;
    uint32_t available_models;
    uint32_t generation;
    const char* take_path;
    const char* error;
    int32_t loop_mode; // 0 overwrite, 1 overdub, 2 sub-tracks.
    char path_view[1024];
    char error_view[256];
#ifdef __cplusplus
    std::atomic<int> capture_phase{0};
    std::atomic<float> input_level{0};
    std::atomic<int> processing_progress{0};
    std::atomic<int> model_choice{2};
    std::atomic<int> loop_mode_choice{2};
    std::atomic<int> input_choice{0};
    std::atomic<int> backing_choice{0};
    std::atomic<uint64_t> output_frames{0};
    std::atomic<uint64_t> received_frames{0};
    std::atomic<int> first_step{-1};
    std::atomic<int> saved_step{-1};
    std::atomic<int> target_column{-1};
#endif
} MicRecordingNativeState;
#ifdef __cplusplus
extern "C" {
#endif
#define MIC_RECORDING_API __attribute__((visibility("default"))) __attribute__((used))
MIC_RECORDING_API int mic_recording_prepare(void);
#ifdef __ANDROID__
// Hardware notification only sets an atomic fault; worker owns error publication.
void mic_recording_report_route_error(void);
#endif
MIC_RECORDING_API const MicRecordingNativeState* mic_recording_get_state_ptr(void);
MIC_RECORDING_API void mic_recording_shutdown(void);
MIC_RECORDING_API int mic_recording_start(const char* path);
// Circular overwrite anchored at punch-in; Stop retains the newest audio at each position.
MIC_RECORDING_API int mic_recording_start_loop(const char* path);
MIC_RECORDING_API int mic_recording_start_song(const char* path, int first_section);
MIC_RECORDING_API int mic_recording_set_target_column(int col);
MIC_RECORDING_API void mic_recording_stop(void);
MIC_RECORDING_API uint32_t mic_recording_cancel(void);
// Stop input immediately and request cancellation; retain worker/project buffers
// until the returned generation acknowledges Ready/Off, then call shutdown.
MIC_RECORDING_API uint32_t mic_recording_begin_shutdown(void);
MIC_RECORDING_API int mic_recording_state(void);
MIC_RECORDING_API int mic_recording_calibrating(void);
MIC_RECORDING_API float mic_recording_level(void);
MIC_RECORDING_API float mic_recording_seconds(void);
MIC_RECORDING_API int mic_recording_processing_progress(void);
MIC_RECORDING_API uint64_t mic_recording_rendered_frames(void);
MIC_RECORDING_API uint64_t mic_recording_input_frames(void);
// Recording-only speaker attenuation; valid levels: 0, -6, -12, -18 dB.
// Change outside an active take; UI settings remain locked during playback.
MIC_RECORDING_API int mic_recording_set_backing_db(int db);
// 0: v1.3; 1: v1.4 echo-only; 2: DTLN 512; 3: MDX vocals; 4: DTLN -> MDX.
// 5: adaptive subtraction (wideband); 6: adaptive subtraction -> MDX vocals.
// 7: one quiet-loop acoustic calibration -> MDX vocals (Loop mode only).
// 8: adaptive NKF; 9: NKF -> MDX. Immediate recording, no calibration loop.
// 10: no app cleanup; save captured microphone audio at 48 kHz.
MIC_RECORDING_API int mic_recording_set_model(int model);
MIC_RECORDING_API int mic_recording_set_loop_mode(int mode);
#ifdef __ANDROID__
MIC_RECORDING_API int mic_recording_set_model_directory(const char* path);
#endif
// Enabled processing choices come from the built app's model profile.
MIC_RECORDING_API int mic_recording_model_available(int model);
// Input: 0 built-in bottom, 1 built-in front, 2 wired, 3 prefer wired when available (iOS).
MIC_RECORDING_API int mic_recording_set_input(int input);
// Output: 0 speaker, 1 wired. Availability bits: 1 wired input, 2 wired output.
MIC_RECORDING_API int mic_recording_set_output(int output);
MIC_RECORDING_API int mic_recording_route_availability(void);
MIC_RECORDING_API const char* mic_recording_error(void);
MIC_RECORDING_API int mic_recording_publish(int slot, int step, int col,
                                 const char* path, const char* sample_id);
MIC_RECORDING_API int mic_recording_acknowledge(void);
// Development-device diagnostic: async main-queue prepare/play/stop, JSON report
// in Documents/mic_recording_output_check.json. Never called by normal app startup.
MIC_RECORDING_API int mic_recording_run_output_check(void);
MIC_RECORDING_API int mic_recording_run_neural_check(void);
// Transfer hardware rendering without restarting the SunVox transport.
int playback_suspend_device_for_mic(void);
void playback_resume_device_after_mic(void);
void playback_render_voice(float* output, int frames);
// Called by the vendored engine at its exact pattern boundary.
void hypnopitch_mic_loop_boundary(int frame_offset);
void hypnopitch_mic_pattern_boundary(int frame_offset, int pattern, int next_pattern);
void hypnopitch_mic_pass_boundary(int frame_offset, int pattern, int next_pattern, int next_repeat);
int hypnopitch_mic_overwrite_column(void);
int mic_recording_suppress_cell(int step, int col, int frame_offset);
#ifdef __ANDROID__
int playback_set_mic_duplex(int enabled);
void mic_recording_render_begin(uint32_t frames);
void mic_recording_render_end(void);
// During capture, downmix output in place so both speakers and the mono echo
// reference carry the same waveform, matching the iOS capture policy.
void mic_recording_audio_callback(const float* input, float* output, uint32_t frames);
#endif
#ifdef __cplusplus
}
#endif
