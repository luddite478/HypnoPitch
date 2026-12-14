#import <AVFoundation/AVFoundation.h>
#include <atomic>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <cstddef>
#include <climits>
#include <pthread.h>
#include <unistd.h>
#include <mach/mach_time.h>
#include "ios_mic_recording.h"
#include "native_state_guard.h"
#include "mic_recording_publication.h"
#include "mic_recording_overdub.h"
#include "mic_audio_buffer.h"
#include "mic_subtracks.h"
#include "mic_recording_timing.h"
#include "mic_recording_overwrite.h"
#include "mic_recording_speaker.h"
#include "playback_limiter.h"
#include "mic_song_capture.h"
#include "mic_neural_audio.h"
#include "mic_calibration.h"
#include "mic_calibration_comparison.h"
#include "ios_mic_neural.h"
#include "ios_mic_echo_only.h"
#include "ios_mic_dtln.h"
#include "ios_mic_nkf.h"
#include "ios_mic_vocals.h"
#include "sample_bank.h"
#include "sunvox_wrapper.h"
#include "table.h"
#include "playback.h"

static_assert(sizeof(Cell) == 36 && offsetof(Cell, play_once) == 20,
              "Keep lib/ffi/table_bindings.dart aligned with Cell");
static_assert(offsetof(MicRecordingNativeState, take_start_step) == 40 &&
              offsetof(MicRecordingNativeState, recording_column) == 44 &&
              offsetof(MicRecordingNativeState, take_path) == 72 &&
              offsetof(MicRecordingNativeState, error) == 80,
              "Keep lib/ffi/mic_recording_bindings.dart aligned with the native prefix");

// 0 off, 1 ready, 2 capturing, 3 writing, 4 captured, 5 loading,
// 6 pending audio commit, 7 published, 8 error. One producer per handoff.
static MicRecordingNativeState s_mic_state{};
static std::atomic<uint64_t> s_start{0}, s_end{0}, s_first_input{0};
static std::atomic<uint64_t> s_calibration_start{0}, s_calibration_end{0};
static std::atomic<bool> s_calibration_full_loop{false};
static MicCalibrationDiagnostics s_calibration_diagnostics;
static uint32_t s_calibration_expected_frames = 0; // set by first loop boundary
static std::atomic<uint64_t> s_count{0};
static std::atomic<uint32_t> s_generation{0};
static std::atomic<uint32_t> s_ready_generation{0};
static std::atomic<uint64_t> s_origin{0}, s_first_reference{0};
static std::atomic<uint64_t> s_reference_count{0};
static std::atomic<bool> s_input_done{false}, s_reference_done{false};
static MicInputContinuity s_reference_continuity;
static std::atomic<uint32_t> s_reference_gaps{0};
static float* s_reference;
static double s_processing_seconds = 0;
static uint32_t s_clean_frames = 0;
static uint32_t s_clean_rate = 16000;
static float s_clean_peak = 0, s_clean_gain = 1;
static float s_clean_loud_window_rms = 0;


static int s_configured_input_choice = -1;
static int s_configured_output_choice = -1;
static std::atomic<int> s_output_choice{0}; // 0 speaker, 1 wired
static NSDictionary* s_route_attempt;
static bool s_wired_output_available = false; // iOS main queue only

static bool wired_port(NSString* type) {
    return [type isEqualToString:AVAudioSessionPortHeadsetMic] ||
        [type isEqualToString:AVAudioSessionPortHeadphones] ||
        [type isEqualToString:AVAudioSessionPortUSBAudio] ||
        [type isEqualToString:AVAudioSessionPortLineIn] ||
        [type isEqualToString:AVAudioSessionPortLineOut];
}

int mic_recording_route_availability(void) {
    __block int mask = 0;
    void (^read)(void) = ^{
        AVAudioSession* session = AVAudioSession.sharedInstance;
        static id discovery_observer;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            // Keep discovery alive while the recording graph is shut down too.
            // Otherwise unplugging then reopening settings leaves a stale cable.
            discovery_observer = [[NSNotificationCenter defaultCenter]
                addObserverForName:AVAudioSessionRouteChangeNotification object:session
                queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification* note) {
                    const NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
                    if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable ||
                        reason == AVAudioSessionRouteChangeReasonNewDeviceAvailable) {
                        s_wired_output_available = false;
                        for (AVAudioSessionPortDescription* port in session.currentRoute.outputs)
                            if (wired_port(port.portType)) s_wired_output_available = true;
                    }
                }];
        });
        bool headset_output = false;
        for (AVAudioSessionPortDescription* port in session.availableInputs) {
            if (wired_port(port.portType)) mask |= 1;
            if ([port.portType isEqualToString:AVAudioSessionPortHeadsetMic]) headset_output = true;
        }
        for (AVAudioSessionPortDescription* port in session.currentRoute.outputs)
            if (wired_port(port.portType)) s_wired_output_available = true;
        if (s_wired_output_available || headset_output) mask |= 2;
    };
    if (NSThread.isMainThread) read(); else dispatch_sync(dispatch_get_main_queue(), read);
    return mask;
}

static void save_route_attempt(NSString* error) {
    AVAudioSession* session = AVAudioSession.sharedInstance;
    NSDictionary* report = @{
        @"timestamp": @([[NSDate date] timeIntervalSince1970]),
        @"requestedInput": @(s_mic_state.input_choice.load()),
        @"requestedOutput": @(s_output_choice.load()),
        @"route": session.currentRoute.description,
        @"availableInputs": session.availableInputs.description ?: @"none",
        @"attempt": s_route_attempt ?: @{},
        @"error": error ?: @""
    };
    NSString* directory = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSData* json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    [json writeToFile:[directory stringByAppendingPathComponent:@"mic_recording_route_check.json"] atomically:YES];
}

int mic_recording_set_output(int output) {
    const int phase = s_mic_state.capture_phase.load();
    if ((output != 0 && output != 1) || (phase != 0 && phase != 1 && phase != 8)) return -1;
    s_output_choice.store(output);
    return 0;
}
static int s_take_model = 2;
static MicEchoOnlyDiagnostics s_echo_diagnostics;
static NSString* s_archive_current;
static bool s_pair_archived = false;
static bool s_comparison_exported = false;
static constexpr double kContextTailSeconds = 0.1;


static std::atomic<uint32_t> s_input_timestamp_flags{0};
// Per-take diagnostics. No logging, allocation, or file work on audio threads.
static std::atomic<uint32_t> s_input_gaps{0}, s_input_missing_timestamps{0};
static std::atomic<uint64_t> s_discontinuous_frames{0}, s_input_clipped{0};
static std::atomic<uint64_t> s_render_max_ticks{0}, s_render_over_budget{0};
static std::atomic<float> s_take_peak{0};
static std::atomic<float> s_output_peak{0}, s_scaled_output_peak{0};
static std::atomic<uint64_t> s_output_over_full_scale{0};

static std::atomic<float> s_backing_gain{1.f};
static int s_take_backing_db = 0, s_take_microphone_mode = -1;
static double s_take_hardware_volume;
static MicSpeakerEnvelope s_speaker_envelope; // output callback owns this
static PlaybackLimiter s_output_limiter;
static uint32_t s_speaker_take_generation = 0;
static MicInputContinuity s_continuity; // input callback owns this
static std::atomic<uint64_t> s_session_input_gaps{0};
static double s_io_duration, s_input_latency, s_output_latency, s_output_volume;
static bool s_previous_haptics = false;
static std::atomic<bool> s_haptics_configured{false};

static void restore_ready_haptics(uint32_t generation);

static std::atomic<bool> s_worker_running{false};
static std::atomic<int> s_input_callbacks{0};
static pthread_t s_worker;
static AVAudioEngine* s_engine;
static AVAudioSourceNode* s_source;
static AVAudioSinkNode* s_sink;
static bool s_device_suspended = false;
static NSArray* s_available_input_sources = @[];
static id s_interruption, s_route_change;
static float* s_capture;
static MicAudioBuffer s_loaded_mic, s_loaded_reference;
static std::atomic<bool> s_song{false};
static std::atomic<bool> s_subtracks{false};
static std::atomic<uint32_t> s_pass_repeat{0};
static bool s_loop_latched = false;
static MicLoopTape s_loop_tape;
static uint64_t s_loop_rotation = 0;
static bool s_loop_full = false;
static bool s_song_loaded = false;
static MicAudioSpool s_song_mic_spool, s_song_ref_spool;
static MicSubtrackBoundarySpool s_pass_spool;
static MicSongTimeline s_song_timeline;
static FILE *s_song_mic_file = nullptr, *s_song_ref_file = nullptr, *s_pass_file = nullptr;
static char s_song_base[1024], s_song_mic_path[1100], s_song_ref_path[1100], s_pass_path[1100];
static std::atomic<uint32_t> s_song_index{0};
static uint64_t s_song_mic_frames = 0, s_song_ref_frames = 0;
static uint64_t s_song_origin = 0, s_song_end = 0, s_song_first_mic = 0, s_song_first_ref = 0;
static double s_rate = 48000, s_ticks_per_second = 1;
static char s_path[1024], s_error[256];
static char s_asset_path[SAMPLE_MAX_PATH], s_sample_id[SAMPLE_MAX_ID];
static char s_subtrack_source_path[SAMPLE_MAX_PATH];
static int s_subtrack_pass_count = 0, s_subtrack_period_frames = 0, s_subtrack_total_frames = 0;
static int s_slot, s_step, s_col;
static Cell s_original_cell;
static MicPreparedPublication s_publication;
static std::vector<MicPreparedPublication> s_song_publications;
static std::vector<MicSubtrackSongSection> s_song_layout;
static MicOverdub s_overdub;
static std::atomic<bool> s_ready_requested{false};
static Cell s_original_column[MAX_SEQUENCER_STEPS];
static MicOverwriteCoverage<MAX_SEQUENCER_STEPS> s_overwrite_coverage;
static bool s_overwrite_erase[MAX_SEQUENCER_STEPS];
static int s_overwrite_rows = 0, s_overwrite_section = -1;
static uint32_t s_job_generation;
static std::atomic<uint32_t> s_work_generation{0};
static std::atomic<int> s_fault{0};
// Render-thread-only anchor, valid during playback_render_voice().
static uint64_t s_render_host;
static float s_render_scratch[4096 * 2];
struct MicCallbackScope {
    MicCallbackScope() { s_input_callbacks.fetch_add(1); }
    ~MicCallbackScope() { s_input_callbacks.fetch_sub(1); }
};

static void state_update_prefix();

static void fail(const char* message) {
    snprintf(s_error, sizeof(s_error), "%s", message);
    s_mic_state.capture_phase.store(8, std::memory_order_release);
    if (!s_worker_running.load()) state_update_prefix();
}

static void fail_in_phase(int phase, const char* message) {
    snprintf(s_error, sizeof(s_error), "%s", message);
    s_mic_state.capture_phase.compare_exchange_strong(phase, 8, std::memory_order_release);
}

static void interrupt_capture(int fault) {
    s_fault.store(fault);
    int phase = s_mic_state.capture_phase.load();
    while (phase != 0 && phase != 8 && phase != 9) {
        if (s_mic_state.capture_phase.compare_exchange_weak(phase, 8)) {
            s_generation.fetch_add(1);
            return;
        }
    }
}

static bool write_wav(const char* path, const float* samples, uint32_t frames,
                      uint32_t rate, bool fade, float scale = 1.f) {
    // RIFF's data size is 32-bit; reject an unrepresentable file rather than
    // wrapping its header. This is a file-format bound, not a take timer.
    if (frames > (UINT32_MAX - 36u) / 2u) return false;
    FILE* file = fopen(path, "wb");
    if (!file) return false;
    const uint32_t bytes = frames * 2, riff_size = 36 + bytes, fmt_size = 16;
    const uint16_t pcm = 1, mono = 1, align = 2, bits = 16;
    const uint32_t byte_rate = rate * 2;
    bool ok = true;
    auto put = [&](const void* data, size_t n) { ok &= fwrite(data, 1, n, file) == n; };
    put("RIFF", 4); put(&riff_size, 4); put("WAVEfmt ", 8); put(&fmt_size, 4);
    put(&pcm, 2); put(&mono, 2); put(&rate, 4); put(&byte_rate, 4);
    put(&align, 2); put(&bits, 2); put("data", 4); put(&bytes, 4);
    int16_t block[1024];
    for (uint32_t base = 0; base < frames; base += 1024) {
        uint32_t n = std::min<uint32_t>(1024, frames - base);
        for (uint32_t j = 0; j < n; ++j) {
            uint32_t i = base + j;
            const float gain = scale * (fade ? mic_edge_gain(i, frames, rate) : 1.f);
            block[j] = (int16_t)lrintf(std::max(-1.f, std::min(1.f, samples[i] * gain)) * 32767);
        }
        put(block, n * sizeof(int16_t));
    }
    if (fclose(file) != 0) ok = false;
    return ok;
}

static NSString* model_name(int model) {
    switch (model) {
        case 1: return @"LocalVQE v1.4 echo-only hybrid / CoreML CPU";
        case 2: return @"DTLN-AEC 512 / CoreML All";
        case 3: return @"UVR MDX-Net Voc FT / CoreML CPU+GPU";
        case 4: return @"DTLN-AEC 512 -> UVR MDX-Net Voc FT";
        case 5: return @"LocalVQE adaptive filter only / wideband subtraction";
        case 6: return @"Adaptive filter -> UVR MDX-Net Voc FT";
        case 7: return @"Quiet-loop calibration -> UVR MDX-Net Voc FT";
        case 8: return @"NKF-AEC / adaptive echo / CoreML CPU";
        case 9: return @"NKF-AEC -> UVR MDX-Net Voc FT";
        case 10: return @"No processing";
        default: return @"LocalVQE v1.3 fp32 256ms / CoreML CPU";
    }
}

// Raw/stage exports are an explicit developer experiment, never normal takes.
static bool take_diagnostics_enabled() {
    const char* requested = getenv("HP_MIC_TAKE_DIAGNOSTICS");
    const char* check = getenv("HP_MIC_NEURAL_CHECK");
    return (requested && strcmp(requested, "1") == 0) ||
           (check && strcmp(check, "1") == 0);
}

static void write_take_diagnostics(uint32_t frames, bool saved) {
    if (!take_diagnostics_enabled()) return;
    @autoreleasepool {
        NSDictionary* report = @{
            @"revision": @"mic-neural-11",
            @"nkfInputScale": @((s_take_model == 8 || s_take_model == 9) ? .1 : 1.0),
            @"model": model_name(s_take_model),
            @"echoDelaySamples": @(s_echo_diagnostics.delay_samples),
            @"calibrationStartHost": @(s_calibration_start.load()),
            @"calibrationEndHost": @(s_calibration_end.load()),
            @"calibrationFullVoiceLoop": @(s_calibration_full_loop.load()),
            @"calibrationActive": @(s_calibration_diagnostics.active),
            @"calibrationShift48k": @(s_calibration_diagnostics.shift),
            @"calibrationCorrelation": @(s_calibration_diagnostics.correlation),
            @"calibrationGain": @(s_calibration_diagnostics.gain),
            @"echoDelayConfidence": @(s_echo_diagnostics.delay_confidence),
            @"rawComparisonArchived": @(s_pair_archived),
            @"calibrationComparisonExported": @(s_comparison_exported),
            @"appleVoiceProcessing": @(s_engine.inputNode.voiceProcessingEnabled),
            @"audioSessionMode": [AVAudioSession sharedInstance].mode,
            @"audioSessionCategory": [AVAudioSession sharedInstance].category,
            @"outputPort": [AVAudioSession sharedInstance].currentRoute.outputs.firstObject.portType ?: @"none",
            @"mixerOutputVolume": @(s_engine.mainMixerNode.outputVolume),
            @"availableInputSources": s_available_input_sources,
            @"selectedInputSource": [AVAudioSession sharedInstance].currentRoute.inputs.firstObject.selectedDataSource.dataSourceName ?: @"default",
            @"selectedPolarPattern": [AVAudioSession sharedInstance].currentRoute.inputs.firstObject.selectedDataSource.selectedPolarPattern ?: @"default",
            @"referenceFrames": @(s_reference_count.load()),
            @"referenceDiscontinuities": @(s_reference_gaps.load()),
            @"firstInputOffsetMs": @(1000.0 * ((int64_t)s_first_input.load() - (int64_t)s_origin.load()) / s_ticks_per_second),
            @"firstReferenceOffsetMs": @(1000.0 * ((int64_t)s_first_reference.load() - (int64_t)s_origin.load()) / s_ticks_per_second),
            @"startOffsetMs": @(1000.0 * ((int64_t)s_start.load() - (int64_t)s_origin.load()) / s_ticks_per_second),
            @"processingSeconds": @(s_processing_seconds),
            @"cleanSampleRate": @(s_clean_rate), @"cleanFrames": @(s_clean_frames),
            @"cleanPeakBeforeGain": @(s_clean_peak), @"cleanOutputGain": @(s_clean_gain),
            @"cleanOutputGainDb": @(20 * log10(s_clean_gain)),
            @"cleanLoudWindowRmsBeforeGain": @(s_clean_loud_window_rms),
            @"file": [[NSString stringWithUTF8String:s_path] lastPathComponent],
            @"saved": @(saved), @"frames": @(frames), @"sampleRate": @(s_rate),
            @"seconds": @(frames / s_rate), @"inputPeak": @(s_take_peak.load()),
            @"inputClippedSamples": @(s_input_clipped.load()),
            @"inputDiscontinuities": @(s_input_gaps.load()),
            @"discontinuousFrames": @(s_discontinuous_frames.load()),
            @"inputBuffersWithoutHostTime": @(s_input_missing_timestamps.load()),
            @"inputTimestampFlags": @(s_input_timestamp_flags.load()),
            @"renderMaxMs": @(1000.0 * s_render_max_ticks.load() / s_ticks_per_second),
            @"renderOverBudget": @(s_render_over_budget.load()),
            @"ioBufferMs": @(1000 * s_io_duration),
            @"inputLatencyMs": @(1000 * s_input_latency),
            @"outputLatencyMs": @(1000 * s_output_latency),
            @"speakerVolumeAtPrepare": @(s_output_volume),
            @"speakerVolumeAtRecordStart": @(s_take_hardware_volume),
            @"recordBackingDb": @(s_take_backing_db),
            @"microphoneMode": @(s_take_microphone_mode), // 0 standard, 1 wide, 2 isolation
            @"renderPeakBeforeAttenuation": @(s_output_peak.load()),
            @"renderPeakAfterAttenuation": @(s_scaled_output_peak.load()),
            @"outputSamplesOverFullScale": @(s_output_over_full_scale.load()),
            @"error": saved ? @"" : [NSString stringWithUTF8String:mic_recording_error()]
        };
        NSData* json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        NSString* directory = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        [json writeToFile:[directory stringByAppendingPathComponent:@"mic_recording_last_take.json"] atomically:YES];
        // Keep settings for each comparison take; no additional audio is stored.
        NSString* reports = [directory stringByAppendingPathComponent:@"mic_recording_diagnostics"];
        [[NSFileManager defaultManager] createDirectoryAtPath:reports withIntermediateDirectories:YES attributes:nil error:nil];
        NSString* filename = [[[NSString stringWithUTF8String:s_path] lastPathComponent] stringByAppendingPathExtension:@"json"];
        [json writeToFile:[reports stringByAppendingPathComponent:filename] atomically:YES];
    }
}

static bool processing_cancelled(uint32_t generation) {
    return generation != s_generation.load(std::memory_order_acquire) ||
           !s_worker_running.load(std::memory_order_acquire);
}

static void echo_progress(int value) {
    s_mic_state.processing_progress.store(value, std::memory_order_relaxed);
    state_update_prefix();
}
static void cascade_first_progress(int value) { echo_progress(value * 40 / 100); }
static void cascade_second_progress(int value) { echo_progress(40 + value * 60 / 100); }

static void archive_pair(const MicAudioBuffer& mic, const MicAudioBuffer& reference,
                          const MicAudioBuffer& mic48,
                          uint64_t origin, uint64_t start, uint64_t end) {
    s_archive_current = nil; s_pair_archived = false;
    if (!take_diagnostics_enabled()) return;
    NSString* name = [[[NSString stringWithUTF8String:s_path] lastPathComponent] stringByDeletingPathExtension];
    if ([name hasPrefix:@"mic_neural_check"]) return;
    NSString* caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    NSString* root = [caches stringByAppendingPathComponent:@"mic_neural_takes"];
    NSString* directory = [root stringByAppendingPathComponent:name];
    NSFileManager* files = [NSFileManager defaultManager];
    if (![files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]) return;
    s_archive_current = directory;
    const bool mic_ok = [[NSData dataWithBytes:mic.data() length:mic.size() * sizeof(float)]
        writeToFile:[directory stringByAppendingPathComponent:@"mic.f32"] atomically:YES];
    const bool ref_ok = [[NSData dataWithBytes:reference.data() length:reference.size() * sizeof(float)]
        writeToFile:[directory stringByAppendingPathComponent:@"reference.f32"] atomically:YES];
    const bool wide_ok = [[NSData dataWithBytes:mic48.data() length:mic48.size() * sizeof(float)]
        writeToFile:[directory stringByAppendingPathComponent:@"mic_48k.f32"] atomically:YES];
    bool ref48_ok = true;
    if (s_take_model == 7) {
        auto ref48 = MicAudioBuffer(mic48.size(), 0);
        const int64_t ref_offset = llround(((int64_t)s_first_reference.load() - (int64_t)origin) * 48000 / s_ticks_per_second);
        mic_neural_place(ref48, s_reference, s_reference_count.load(), ref_offset);
        ref48_ok = [[NSData dataWithBytes:ref48.data() length:ref48.size() * sizeof(float)]
            writeToFile:[directory stringByAppendingPathComponent:@"reference_48k.f32"] atomically:YES];
    }
    NSDictionary* metadata = @{
        @"calibrationStartFrame48k": @(s_calibration_start.load() ? llround((s_calibration_start.load() - origin) * 48000 / s_ticks_per_second) : 0),
        @"calibrationEndFrame48k": @(s_calibration_end.load() ? llround((s_calibration_end.load() - origin) * 48000 / s_ticks_per_second) : 0),
        @"calibrationFullVoiceLoop": @(s_calibration_full_loop.load()),
        @"calibrationExpectedFrames48k": @(s_calibration_expected_frames),
        @"sampleRate": @16000, @"format": @"little-endian float32 mono",
        @"frames": @(mic.size()),
        @"widebandSampleRate": @48000, @"widebandFrames": @(mic48.size()),
        @"takeStartFrame": @(llround((start - origin) * 16000 / s_ticks_per_second)),
        @"takeFrames": @(llround((end - start) * 16000 / s_ticks_per_second)),
        @"takeStartFrame48k": @(llround((start - origin) * 48000 / s_ticks_per_second)),
        @"takeFrames48k": @(llround((end - start) * 48000 / s_ticks_per_second)),
        @"modelChoice": @(s_take_model), @"recordBackingDb": @(s_take_backing_db),
        @"speakerVolume": @(s_take_hardware_volume),
        @"inputSource": [AVAudioSession sharedInstance].currentRoute.inputs.firstObject.selectedDataSource.dataSourceName ?: @"default"
    };
    NSData* json = [NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted error:nil];
    s_pair_archived = mic_ok && ref_ok && wide_ok && ref48_ok && [json writeToFile:[directory stringByAppendingPathComponent:@"take.json"] atomically:YES];
    if (!s_pair_archived) { [files removeItemAtPath:directory error:nil]; s_archive_current = nil; }
    // Keep at most five diagnostic archives. Their size follows the take length.
    NSArray<NSString*>* entries = [files contentsOfDirectoryAtPath:root error:nil];
    entries = [entries sortedArrayUsingComparator:^NSComparisonResult(NSString* a, NSString* b) {
        NSDate* ad = [files attributesOfItemAtPath:[root stringByAppendingPathComponent:a] error:nil][NSFileModificationDate];
        NSDate* bd = [files attributesOfItemAtPath:[root stringByAppendingPathComponent:b] error:nil][NSFileModificationDate];
        return [(bd ?: [NSDate distantPast]) compare:(ad ?: [NSDate distantPast])];
    }];
    for (NSUInteger i = 5; i < entries.count; ++i)
        [files removeItemAtPath:[root stringByAppendingPathComponent:entries[i]] error:nil];
}

static bool process_take(uint32_t generation) {
    const uint64_t origin = s_origin.load(), start = s_start.load(), end = s_end.load();
    if (!start || end <= start || start < origin) {
        snprintf(s_error, sizeof(s_error), "Invalid microphone timeline. Prepare Mic test again.");
        return false;
    }
    const uint32_t frames = (uint32_t)ceil(((end - origin) / s_ticks_per_second + kContextTailSeconds) * s_rate);
    const int64_t mic_offset = llround(((int64_t)s_first_input.load() - (int64_t)origin) * s_rate / s_ticks_per_second);
    const int64_t ref_offset = llround(((int64_t)s_first_reference.load() - (int64_t)origin) * s_rate / s_ticks_per_second);
    const int64_t start_frame = llround((start - origin) * s_rate / s_ticks_per_second);
    // Only padding BEFORE the recorded interval is acceptable. Missing audio
    // inside a take is a failure, not invented silence sent to the model.
    if (mic_offset < 0 || ref_offset < 0 ||
        mic_offset > start_frame + 1 || ref_offset > start_frame + 1 ||
        mic_offset + s_count.load() + 2 < frames ||
        ref_offset + s_reference_count.load() + 2 < frames) {
        snprintf(s_error, sizeof(s_error), "Mic and speaker timing did not cover the take. Prepare Mic test again.");
        return false;
    }
    MicAudioBuffer mic(frames, 0), reference(frames, 0);
    if (!mic_neural_place(mic, s_capture, s_count.load(), mic_offset) ||
        !mic_neural_place(reference, s_reference, s_reference_count.load(), ref_offset)) return false;
    const bool needs_model_audio = s_take_model != 10 || take_diagnostics_enabled();
    auto mic16 = needs_model_audio ? mic_neural_downsample<MicAudioAllocator<float>>(mic.data(), frames) : MicAudioBuffer();
    auto ref16 = needs_model_audio ? mic_neural_downsample<MicAudioAllocator<float>>(reference.data(), frames) : MicAudioBuffer();
    archive_pair(mic16, ref16, mic, origin, start, end);
    MicAudioBuffer enhanced(mic16.size());
    MicAudioBuffer stage1;
    MicAudioBuffer calibration_vocal_input;
    uint32_t calibration_input_offset = 0;
    const uint64_t before = mach_absolute_time();
    int result = 0;
    if (s_take_model == 10) {
        s_clean_rate = 48000;
        enhanced = mic;
    } else if (s_take_model == 7) {
        const uint64_t boundary = s_calibration_end.load();
        const uint64_t quiet_start = s_calibration_start.load();
        if (!boundary || !quiet_start || boundary <= quiet_start || start != boundary) {
            snprintf(s_error, sizeof(s_error), "Complete one quiet calibration loop before singing.");
            return false;
        }
        if (fabs([AVAudioSession sharedInstance].outputVolume - s_take_hardware_volume) > .01) {
            snprintf(s_error, sizeof(s_error), "Keep speaker volume unchanged during calibration and recording.");
            return false;
        }
        const uint32_t quiet_end = (uint32_t)llround((boundary - origin) * 48000 / s_ticks_per_second);
        const uint32_t period = s_calibration_full_loop.load()
            ? (uint32_t)llround((end - boundary) * 48000 / s_ticks_per_second)
            : s_calibration_expected_frames;
        const uint32_t voice_end = (uint32_t)llround((end - origin) * 48000 / s_ticks_per_second);
        MicAudioBuffer residual;
        result = mic_calibration_subtract(mic, reference, quiet_end, period, voice_end,
            residual, s_calibration_diagnostics, generation, processing_cancelled);
        if (result != 0) {
            snprintf(s_error, sizeof(s_error), result == -3
                ? "Backing changed between loops. Use the same repeating pattern for calibration."
                : "Calibration timing failed. Repeat with a full quiet loop.");
            return false;
        }
        echo_progress(30);
        s_clean_rate = 44100;
        // MDX only needs the new voice plus bounded context, not the quiet loop.
        const uint32_t context_begin = quiet_end > 4800 ? quiet_end - 4800 : 0;
        // The user was quiet here: do not feed raw backing vocals into MDX as
        // pre-context. Post-stop context remains captured audio, not an invented
        // repetition of backing that may have stopped at the same instant.
        std::fill(residual.begin() + context_begin, residual.begin() + quiet_end, 0.f);
        calibration_vocal_input = mic_neural_resample<MicAudioAllocator<float>>(residual.data() + context_begin,
            (uint32_t)residual.size() - context_begin, 48000, 44100);
        stage1 = std::move(residual);
        MicAudioBuffer cleaned(calibration_vocal_input.size());
        result = mic_vocals_process(calibration_vocal_input.data(), (uint32_t)calibration_vocal_input.size(), cleaned.data(),
            generation, processing_cancelled, cascade_second_progress, s_error, sizeof(s_error));
        enhanced.assign((size_t)llround(mic.size() * 44100.0 / 48000), 0);
        const size_t offset = (size_t)llround(context_begin * 44100.0 / 48000);
        calibration_input_offset = (uint32_t)offset;
        std::copy_n(cleaned.begin(), std::min(cleaned.size(), enhanced.size() - offset), enhanced.begin() + offset);
    } else if (s_take_model == 8 || s_take_model == 9) {
        stage1.resize(mic16.size());
        result = mic_nkf_process(mic16.data(), ref16.data(), (uint32_t)mic16.size(),
            stage1.data(), generation, processing_cancelled,
            s_take_model == 9 ? cascade_first_progress : echo_progress,
            &s_echo_diagnostics.delay_samples, &s_echo_diagnostics.delay_confidence, s_error, sizeof(s_error));
        if (result == 0 && !processing_cancelled(generation)) {
            if (s_take_model == 8) enhanced = std::move(stage1);
            else {
                s_clean_rate = 44100;
                auto input = mic_neural_resample<MicAudioAllocator<float>>(stage1.data(), (uint32_t)stage1.size(), 16000, 44100);
                enhanced.resize(input.size());
                result = mic_vocals_process(input.data(), (uint32_t)input.size(), enhanced.data(),
                    generation, processing_cancelled, cascade_second_progress, s_error, sizeof(s_error));
            }
        }
    } else if (s_take_model == 5 || s_take_model == 6) {
        stage1.resize(mic16.size());
        result = mic_echo_filter_process(mic16.data(), ref16.data(), (uint32_t)mic16.size(),
            stage1.data(), generation, processing_cancelled, cascade_first_progress,
            &s_echo_diagnostics, s_error, sizeof(s_error));
        if (result == 0 && !processing_cancelled(generation)) {
            // Subtract only the estimated echo from the original wideband mic.
            // Frequencies above the 16 kHz filter's range stay untouched.
            auto wideband = mic_neural_subtract_echo(mic, mic16, stage1);
            s_clean_rate = s_take_model == 6 ? 44100 : 48000;
            enhanced = mic_neural_resample<MicAudioAllocator<float>>(wideband.data(), (uint32_t)wideband.size(), 48000, s_clean_rate);
            if (s_take_model == 6 && !processing_cancelled(generation)) {
                auto input = std::move(enhanced);
                enhanced.resize(input.size());
                result = mic_vocals_process(input.data(), (uint32_t)input.size(), enhanced.data(),
                    generation, processing_cancelled, cascade_second_progress, s_error, sizeof(s_error));
            }
        }
    } else if (s_take_model == 3 || s_take_model == 4) {
        MicAudioBuffer vocal_input;
        s_clean_rate = 44100;
        if (s_take_model == 4) {
            stage1.resize(mic16.size());
            result = mic_dtln_process(mic16.data(), ref16.data(), (uint32_t)mic16.size(),
                stage1.data(), generation, processing_cancelled, cascade_first_progress,
                &s_echo_diagnostics.delay_samples, &s_echo_diagnostics.delay_confidence, s_error, sizeof(s_error));
            if (result == 0 && !processing_cancelled(generation))
                vocal_input = mic_neural_resample<MicAudioAllocator<float>>(stage1.data(), (uint32_t)stage1.size(), 16000, 44100);
        } else {
            vocal_input = mic_neural_resample<MicAudioAllocator<float>>(mic.data(), (uint32_t)mic.size(), 48000, 44100);
        }
        if (result == 0 && !processing_cancelled(generation)) {
            enhanced.resize(vocal_input.size());
            result = mic_vocals_process(vocal_input.data(), (uint32_t)vocal_input.size(), enhanced.data(),
                generation, processing_cancelled, s_take_model == 4 ? cascade_second_progress : echo_progress,
                s_error, sizeof(s_error));
        }
    } else if (s_take_model == 2) {
        result = mic_dtln_process(mic16.data(), ref16.data(), (uint32_t)mic16.size(),
            enhanced.data(), generation, processing_cancelled, echo_progress,
            &s_echo_diagnostics.delay_samples, &s_echo_diagnostics.delay_confidence, s_error, sizeof(s_error));
    } else if (s_take_model == 1) {
        result = mic_echo_only_process(mic16.data(), ref16.data(), (uint32_t)mic16.size(),
            enhanced.data(), generation, processing_cancelled, echo_progress,
            &s_echo_diagnostics, s_error, sizeof(s_error));
    } else {
        result = mic_neural_process(mic16.data(), ref16.data(), (uint32_t)mic16.size(),
            enhanced.data(), generation, processing_cancelled, s_error, sizeof(s_error));
    }
    s_processing_seconds = (mach_absolute_time() - before) / s_ticks_per_second;
    if (result != 0 || processing_cancelled(generation)) return false;
    const uint32_t begin = (uint32_t)llround((start - origin) * s_clean_rate / s_ticks_per_second);
    s_clean_frames = (uint32_t)llround((end - start) * s_clean_rate / s_ticks_per_second);
    if (s_clean_frames < s_clean_rate / 20 || begin + s_clean_frames > enhanced.size()) {
        snprintf(s_error, sizeof(s_error), "Take too short. Record at least 0.05 seconds.");
        return false;
    }
    MicAudioBuffer tape;
    const float* clean = enhanced.data() + begin;
    if (s_loop_latched && s_loop_full && !s_overdub.enabled && !s_subtracks.load()) {
        tape.resize(s_clean_frames);
        const uint32_t rotation = (uint32_t)llround(s_loop_rotation * s_clean_rate / s_ticks_per_second);
        if (!mic_cassette_rotate(tape.data(), enhanced.data(), (uint32_t)enhanced.size(),
                                begin, s_clean_frames, rotation, s_clean_rate / 200)) return false;
        clean = tape.data();
    }
    const auto voice_level = mic_neural_voice_level(clean, s_clean_frames, s_clean_rate);
    s_clean_peak = voice_level.peak;
    s_clean_loud_window_rms = voice_level.loud_window_rms;
    s_clean_gain = s_take_model == 10 ? 1.f : voice_level.gain;
    // A smooth tape splice does not make a one-shot Sampler's end/retrigger
    // continuous, especially when converting 16/44.1 kHz to the device rate.
    // Keep short playback edges on every saved take, including full Loops.
    const bool edge_fade = true;
    bool saved = false;
    if (s_subtracks.load()) {
        const auto subtrack_error = [](const char* message) {
            snprintf(s_error, sizeof(s_error), "%s", message);
            return false;
        };
        std::vector<MicSubtrackBoundary> markers;
        std::vector<MicSubtrackPass> passes;
        MicAudioBuffer arranged;
        const int section = s_song ? s_song_timeline.sections[s_song_index].section : s_overwrite_section;
        const int section_start = table_get_section_start_step(section);
        const int section_steps = table_get_section_step_count(section);
        const uint64_t period48 = (uint64_t)llround(section_steps * 60.0 * 48000 /
            (playback_get_mic_state().bpm * 4.0));
        const uint64_t fallback = s_song_index == 0 && s_mic_state.first_step.load() >= section_start && section_steps > 0
            ? (uint64_t)(s_mic_state.first_step.load() - section_start) * period48 / section_steps : 0;
        const uint32_t initial_repeat = s_song && s_song_index == 0 ? s_pass_repeat.load() : 0;
        if (strlen(s_path) + 12 >= sizeof(s_subtrack_source_path) ||
            !s_pass_spool.flush(s_pass_file) ||
            !mic_subtrack_read_boundaries(s_pass_file, markers)) return subtrack_error("Could not read the Sub-tracks loop markers.");
        if (!mic_subtrack_plan_from_clock(start, end, s_ticks_per_second, s_clean_rate, s_clean_frames,
                section, initial_repeat,
                period48, fallback, markers, passes) ||
            passes.empty())
            return subtrack_error("Could not align Sub-tracks with the recorded loop boundaries.");
        if (initial_repeat) {
            std::vector<MicSubtrackPass> prefix;
            prefix.reserve(initial_repeat + passes.size());
            for (uint32_t repeat = 0; repeat < initial_repeat; ++repeat)
                prefix.push_back({section, repeat, passes.front().duration, {}});
            prefix.insert(prefix.end(), passes.begin(), passes.end());
            passes.swap(prefix);
        }
        for (auto& pass : passes) {
            const int steps = table_get_section_step_count(pass.section);
            if (steps <= 0) return subtrack_error("The recorded section is no longer available.");
            pass.steps = (uint32_t)steps;
            pass.base_steps = (uint32_t)steps;
        }
        if (s_song && !mic_subtrack_song_layout(passes, s_song_layout)) return subtrack_error("Could not arrange the recorded Sub-tracks sections.");
        if (!mic_subtrack_render_all(clean, s_clean_frames, passes, arranged) ||
            passes.size() > INT_MAX || passes.front().duration > INT_MAX || arranged.size() > INT_MAX)
            return subtrack_error("Could not assemble the recorded Sub-tracks audio.");
        s_subtrack_pass_count = (int)passes.size();
        s_subtrack_period_frames = (int)passes.front().duration;
        s_subtrack_total_frames = (int)arranged.size();
        snprintf(s_subtrack_source_path, sizeof(s_subtrack_source_path), "%s.source.wav", s_path);
        saved = write_wav(s_subtrack_source_path, clean, s_clean_frames, s_clean_rate, false, s_clean_gain) &&
            write_wav(s_path, arranged.data(), (uint32_t)arranged.size(), s_clean_rate, !s_song, s_clean_gain) &&
            mic_subtrack_write_wav_map(s_path, passes);
        if (!saved) return subtrack_error("Could not save the Sub-tracks recording. Check available storage.");
        s_mic_state.saved_step.store(section_start);
    } else if (s_overdub.enabled) {
        const int section = s_overwrite_section;
        const int start_step = table_get_section_start_step(section);
        MicAudioBuffer mixed;
        saved = s_overdub.mix(s_original_column, start_step, table_get_section_step_count(section),
            s_mic_state.saved_step.load(), s_loop_tape.period / s_ticks_per_second,
            clean, s_clean_frames, s_clean_rate, s_clean_gain, mixed, s_generation, generation) &&
            mic_write_overdub(s_path, mixed, s_generation, generation);
        if (saved) s_mic_state.saved_step.store(start_step);
    } else saved = write_wav(s_path, clean, s_clean_frames, s_clean_rate, edge_fade, s_clean_gain);
    if (!saved) snprintf(s_error, sizeof(s_error), "Could not save the cleaned microphone WAV.");
    if (saved && !processing_cancelled(generation) && take_diagnostics_enabled()) {
        // One local comparison pair, overwritten on the next successful take.
        // Caches is excluded from iCloud backup; no audio leaves the device.
        NSString* caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        NSString* debug = [caches stringByAppendingPathComponent:@"mic_neural_latest"];
        [[NSFileManager defaultManager] createDirectoryAtPath:debug withIntermediateDirectories:YES attributes:nil error:nil];
        // Normal takes keep stages alongside their raw archive. Opt-in device
        // checks use a separate latest-only folder and do not evict user takes.
        NSString* comparison = [(s_archive_current ?: debug) stringByAppendingPathComponent:@"calibration_comparison"];
        if (s_take_model == 7) {
            const MicCalibrationComparisonWindow window{
                (uint32_t)llround((start - origin) * 48000 / s_ticks_per_second),
                (uint32_t)llround((end - start) * 48000 / s_ticks_per_second),
                begin, s_clean_frames, calibration_input_offset};
            s_comparison_exported = mic_calibration_export_comparison(comparison, mic, stage1,
                calibration_vocal_input, enhanced, window, s_calibration_diagnostics,
                s_clean_gain, generation, processing_cancelled);
        }
        // Latest-only check artifacts must never survive an unrelated take.
        if (s_archive_current || s_take_model != 7)
            [[NSFileManager defaultManager] removeItemAtPath:[debug stringByAppendingPathComponent:@"calibration_comparison"] error:nil];
        write_wav([[debug stringByAppendingPathComponent:@"raw_mic.wav"] fileSystemRepresentation], mic16.data(), (uint32_t)mic16.size(), 16000, false);
        write_wav([[debug stringByAppendingPathComponent:@"speaker_reference.wav"] fileSystemRepresentation], ref16.data(), (uint32_t)ref16.size(), 16000, false);
        write_wav([[debug stringByAppendingPathComponent:@"clean_voice_unscaled.wav"] fileSystemRepresentation], clean, s_clean_frames, s_clean_rate, false);
        write_wav([[debug stringByAppendingPathComponent:@"clean_voice.wav"] fileSystemRepresentation], clean, s_clean_frames, s_clean_rate, edge_fade, s_clean_gain);
        NSString* stage_path = [debug stringByAppendingPathComponent:@"stage1_dtln.f32"];
        if (s_take_model == 4 && !stage1.empty()) [[NSData dataWithBytes:stage1.data() length:stage1.size() * sizeof(float)] writeToFile:stage_path atomically:YES];
        else [[NSFileManager defaultManager] removeItemAtPath:stage_path error:nil];
        NSString* filter_path = [debug stringByAppendingPathComponent:@"stage1_filter.f32"];
        if ((s_take_model == 5 || s_take_model == 6) && !stage1.empty())
            [[NSData dataWithBytes:stage1.data() length:stage1.size() * sizeof(float)] writeToFile:filter_path atomically:YES];
        else [[NSFileManager defaultManager] removeItemAtPath:filter_path error:nil];
        NSString* nkf_path = [debug stringByAppendingPathComponent:@"stage1_nkf.f32"];
        if (s_take_model == 9 && !stage1.empty())
            [[NSData dataWithBytes:stage1.data() length:stage1.size() * sizeof(float)] writeToFile:nkf_path atomically:YES];
        else [[NSFileManager defaultManager] removeItemAtPath:nkf_path error:nil];
    }
    return saved;
}

static void close_song_files() {
    if (s_song_mic_file) fclose(s_song_mic_file);
    if (s_song_ref_file) fclose(s_song_ref_file);
    if (s_pass_file) fclose(s_pass_file);
    s_song_mic_file = s_song_ref_file = nullptr;
    s_pass_file = nullptr;
    if (s_song_mic_path[0]) unlink(s_song_mic_path);
    if (s_song_ref_path[0]) unlink(s_song_ref_path);
    if (s_pass_path[0]) unlink(s_pass_path);
    s_song_mic_path[0] = s_song_ref_path[0] = 0;
    s_pass_path[0] = 0;
    s_song = false;
    s_subtracks.store(false);
    MicAudioBuffer().swap(s_loaded_mic); s_capture = nullptr;
    MicAudioBuffer().swap(s_loaded_reference); s_reference = nullptr;
}

static bool flush_song_audio() {
    return s_song_mic_spool.flush(s_song_mic_file) && s_song_ref_spool.flush(s_song_ref_file) &&
        (!s_subtracks.load() || s_pass_spool.flush(s_pass_file));
}

static bool read_song_window(FILE* file, uint64_t first, uint64_t total,
                             uint64_t origin, uint32_t frames, float* output,
                             std::atomic<uint64_t>& first_loaded, std::atomic<uint64_t>& count) {
    const int64_t offset = std::max<int64_t>(0,
        llround(((int64_t)origin - (int64_t)first) * s_rate / s_ticks_per_second));
    if ((uint64_t)offset >= total) return false;
    const uint32_t n = std::min<uint64_t>(frames, total - (uint64_t)offset);
    if (fseeko(file, offset * sizeof(float), SEEK_SET) != 0 ||
        fread(output, sizeof(float), n, file) != n) return false;
    first_loaded.store(first + (uint64_t)llround(offset * s_ticks_per_second / s_rate));
    count.store(n);
    return true;
}

static bool load_song_section() {
    if (!s_song_loaded) {
        if (!flush_song_audio() || fflush(s_song_mic_file) || fflush(s_song_ref_file)) return false;
        s_song_origin = s_origin.load(); s_song_end = s_end.load();
        s_song_first_mic = s_first_input.load(); s_song_first_ref = s_first_reference.load();
        s_song_mic_frames = s_count.load(); s_song_ref_frames = s_reference_count.load();
        // Stop exactly on a handoff must not create an empty extra sample.
        while (s_song_timeline.count > 1 &&
               s_song_end <= s_song_timeline.sections[s_song_timeline.count - 1].start + s_ticks_per_second * .05) {
            s_song_end = s_song_timeline.sections[s_song_timeline.count - 1].start;
            --s_song_timeline.count;
        }
        s_song_loaded = true;
    }
    const auto& part = s_song_timeline.sections[s_subtracks.load() ? 0 : s_song_index.load()];
    const uint64_t end = s_subtracks.load() ? s_song_end :
        (s_song_index + 1 < s_song_timeline.count
            ? s_song_timeline.sections[s_song_index + 1].start : s_song_end);
    const uint64_t context = (uint64_t)(kContextTailSeconds * s_ticks_per_second);
    const uint64_t origin = std::max(s_song_origin, part.start - std::min(part.start, context));
    if (!part.start || end <= part.start) return false;
    const uint64_t frames = (uint64_t)ceil(((end - origin) / s_ticks_per_second + kContextTailSeconds) * s_rate);
    if (frames > UINT32_MAX) return false;
    s_loaded_mic.assign((size_t)frames, 0);
    s_loaded_reference.assign((size_t)frames, 0);
    s_capture = s_loaded_mic.data(); s_reference = s_loaded_reference.data();
    if (!read_song_window(s_song_mic_file, s_song_first_mic, s_song_mic_frames,
                         origin, (uint32_t)frames, s_capture, s_first_input, s_count) ||
        !read_song_window(s_song_ref_file, s_song_first_ref, s_song_ref_frames,
                         origin, (uint32_t)frames, s_reference, s_first_reference, s_reference_count)) return false;
    s_origin.store(origin); s_start.store(part.start); s_end.store(end);
    s_mic_state.saved_step.store(s_subtracks.load()
        ? table_get_section_start_step(part.section)
        : s_song_index == 0 ? s_mic_state.first_step.load()
            : table_get_section_start_step(part.section));
    if (s_subtracks.load()) snprintf(s_path, sizeof(s_path), "%s.wav", s_song_base);
    else snprintf(s_path, sizeof(s_path), "%s_section_%d.wav", s_song_base, part.section + 1);
    s_mic_state.processing_progress.store(0); s_pair_archived = false; s_archive_current = nil;
    s_echo_diagnostics = {};
    return true;
}

// Called after both streams have stopped appending. Capture always uses the
// bounded audio-to-worker spools. Overwrite selects the newest interval;
// Overdub reads every pass, processes continuously and folds them after cleanup.
static bool load_loop_take() {
    if (!flush_song_audio() || fflush(s_song_mic_file) || fflush(s_song_ref_file)) return false;
    MicLoopWindow interval;
    if (s_loop_latched) interval = mic_loop_capture_window(s_loop_tape, s_end.load(),
        s_overdub.enabled || s_subtracks.load());
    else { interval.start = s_start.load(); interval.end = s_end.load(); }
    if (!interval.start || interval.end <= interval.start) return false;
    const uint64_t context = (uint64_t)(kContextTailSeconds * s_ticks_per_second);
    // Non-latched developer/calibration takes need their original pre-roll,
    // including the preceding quiet loop. Only cassette mode discards old passes.
    const uint64_t origin = s_loop_latched
        ? std::max(s_origin.load(), interval.start - std::min(interval.start, context))
        : s_origin.load();
    const uint64_t frames = (uint64_t)ceil(((interval.end - origin) / s_ticks_per_second + kContextTailSeconds) * s_rate);
    if (frames > UINT32_MAX) return false;
    s_loaded_mic.assign((size_t)frames, 0); s_loaded_reference.assign((size_t)frames, 0);
    s_capture = s_loaded_mic.data(); s_reference = s_loaded_reference.data();
    const uint64_t first_mic = s_first_input.load(), first_ref = s_first_reference.load();
    const uint64_t mic_frames = s_count.load(), ref_frames = s_reference_count.load();
    if (!read_song_window(s_song_mic_file, first_mic, mic_frames,
                         origin, (uint32_t)frames, s_capture, s_first_input, s_count) ||
        !read_song_window(s_song_ref_file, first_ref, ref_frames,
                         origin, (uint32_t)frames, s_reference, s_first_reference, s_reference_count)) return false;
    s_loop_rotation = interval.rotation; s_loop_full = interval.full;
    s_mic_state.saved_step.store(s_mic_state.first_step.load());
    s_origin.store(origin); s_start.store(interval.start); s_end.store(interval.end);
    return true;
}

static bool prepare_song_publications() {
    if (s_song_layout.empty()) return false;
    std::vector<MicPreparedPublication> next;
    next.reserve(s_song_layout.size());
    for (const auto& part : s_song_layout) {
        const int anchor = table_get_section_start_step(part.section);
        if (anchor < 0 || part.start_frame > INT_MAX || part.pass_count > INT_MAX ||
            part.frame_count > INT_MAX) return false;
        bool section_erase[MAX_SEQUENCER_STEPS]{};
        const int section_end = anchor + table_get_section_step_count(part.section);
        if (section_end > s_overwrite_rows) return false;
        for (int row = anchor; row < section_end; ++row) section_erase[row] = true;
        MicPreparedPublication prepared;
        if (!mic_prepare_publication(prepared, s_slot, anchor, s_col,
                s_asset_path, s_sample_id, s_original_column[anchor],
                s_original_column, section_erase, s_overwrite_rows, true))
            return false;
        prepared.sample.mic_mode = 2;
        prepared.sample.mic_pass_count = s_subtrack_pass_count;
        prepared.sample.mic_period_frames = s_subtrack_period_frames;
        prepared.sample.mic_total_frames = s_subtrack_total_frames;
        snprintf(prepared.sample.mic_source_path, SAMPLE_MAX_PATH, "%s", s_subtrack_source_path);
        if (!mic_prepare_subtrack_anchor(prepared, (int)part.start_frame,
                (int)part.pass_count, (int)part.frame_count)) return false;
        next.push_back(std::move(prepared));
    }
    s_song_publications = std::move(next);
    return true;
}

static void initialize_state_views() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s_mic_state.take_path = s_mic_state.path_view;
        s_mic_state.error = s_mic_state.error_view;
        s_mic_state.model = s_mic_state.model_choice.load();
    s_mic_state.loop_mode = s_mic_state.loop_mode_choice.load();
        s_mic_state.take_section = -1;
        s_mic_state.take_start_step = -1;
        s_mic_state.recording_column = -1;
        for (int model = 0; model <= 10; ++model)
            if (mic_recording_model_available(model)) s_mic_state.available_models |= 1u << model;
    });
}

// Single writer: the recording worker while running, otherwise the command
// thread. This follows the app's versioned state prefix + pointer-view contract.
static void state_update_prefix() {
    initialize_state_views();
    ++s_mic_state.version;
    std::atomic_thread_fence(std::memory_order_release);
    const int previous_phase = s_mic_state.phase;
    s_mic_state.phase = s_mic_state.capture_phase.load(std::memory_order_acquire);
    s_mic_state.level = s_mic_state.input_level.load();
    s_mic_state.seconds = mic_recording_seconds();
    s_mic_state.progress = mic_recording_processing_progress();
    s_mic_state.model = s_mic_state.model_choice.load();
    s_mic_state.loop_mode = s_mic_state.loop_mode_choice.load();
    s_mic_state.input = s_mic_state.input_choice.load();
    s_mic_state.backing_db = s_mic_state.backing_choice.load();
    s_mic_state.calibrating = mic_recording_calibrating();
    const uint32_t index = s_song_index.load();
    s_mic_state.take_section = s_mic_state.phase >= 3 && s_mic_state.phase <= 7 &&
        s_song && s_song_loaded && index < s_song_timeline.count
        ? s_song_timeline.sections[index].section : -1;
    s_mic_state.take_start_step = s_mic_state.saved_step.load();
    s_mic_state.recording_column = s_mic_state.target_column.load();
    s_mic_state.rendered_frames = s_mic_state.output_frames.load();
    s_mic_state.input_frames = s_mic_state.received_frames.load();
    s_mic_state.generation = (s_mic_state.phase == 0 || s_mic_state.phase == 1)
        ? s_ready_generation.load(std::memory_order_acquire) : s_generation.load();
    if (s_mic_state.phase == 4 || s_mic_state.phase == 7)
        snprintf(s_mic_state.path_view, sizeof(s_mic_state.path_view), "%s", s_path);
    if (s_mic_state.phase == 8 && previous_phase != 8)
        snprintf(s_mic_state.error_view, sizeof(s_mic_state.error_view), "%s", mic_recording_error());
    else if (s_mic_state.phase != 8) s_mic_state.error_view[0] = 0;
    std::atomic_thread_fence(std::memory_order_release);
    ++s_mic_state.version;
}

const MicRecordingNativeState* mic_recording_get_state_ptr(void) {
    initialize_state_views();
    return &s_mic_state;
}

static void* worker_main(void*) {
    @autoreleasepool {
        uint32_t reported_generation = 0;
        while (s_worker_running.load(std::memory_order_acquire)) {
            const int state = s_mic_state.capture_phase.load(std::memory_order_acquire);
            const uint32_t generation = s_work_generation.load();
            if (state == 2 && !flush_song_audio()) {
                fail_in_phase(2, "Could not write the microphone recording. Free storage and try again.");
                continue;
            }
            if (state == 2 && s_end.load() &&
                mach_absolute_time() > s_end.load() + s_ticks_per_second) {
                // A stopped input route must not leave a take stuck in Recording.
                fail_in_phase(2, "Microphone input stopped. Prepare Mic test again.");
            }
            if (state == 3) {
                state_update_prefix();
                @autoreleasepool {
                    bool ok = false;
                    try {
                    MicAudioScratchScope scratch(s_path);
                    @try {
                        if (!(s_song ? load_song_section() : load_loop_take()))
                            snprintf(s_error, sizeof(s_error), "Could not read the recorded audio interval.");
                        else {
                            ok = process_take(generation);
                            if (ok) {
                                std::fill_n(s_overwrite_erase, MAX_SEQUENCER_STEPS, false);
                                const int section = s_song
                                    ? s_song_timeline.sections[s_song_index].section : s_overwrite_section;
                                if (section >= 0 && s_mic_state.target_column.load() >= 0 && !s_subtracks.load()) {
                                    const int start = table_get_section_start_step(section);
                                    const int steps = table_get_section_step_count(section);
                                    const double step_seconds = 60.0 / (playback_get_mic_state().bpm * 4.0);
                                    for (int row = start; row < start + steps && row < s_overwrite_rows; ++row) {
                                        const Cell& original = s_original_column[row];
                                        if (s_overdub.enabled) { s_overwrite_erase[row] = true; continue; }
                                        if (original.sample_slot < 0) continue;
                                        const Sample* sample = sample_bank_get_sample(original.sample_slot);
                                        const double pitch = original.settings.pitch > 0 ? original.settings.pitch
                                            : sample && sample->settings.pitch > 0 ? sample->settings.pitch : 1;
                                        const double duration = sample_bank_get_duration_seconds(original.sample_slot);
                                        const int extent = (int)std::min<double>(steps,
                                            std::max(1.0, std::ceil(duration / (step_seconds * pitch))));
                                        s_overwrite_erase[row] = s_overdub.enabled || s_overwrite_coverage.overlaps(row, start, steps, extent, !s_song);
                                    }
                                }
                                if (section >= 0 && s_subtracks.load()) {
                                    if (s_song) {
                                        for (const auto& part : s_song_layout) {
                                            const int first = table_get_section_start_step(part.section);
                                            const int count = table_get_section_step_count(part.section);
                                            for (int row = first; row < first + count; ++row)
                                                s_overwrite_erase[row] = true;
                                        }
                                    } else {
                                        const int first = table_get_section_start_step(section);
                                        const int count = table_get_section_step_count(section);
                                        for (int row = first; row < first + count; ++row)
                                            s_overwrite_erase[row] = true;
                                    }
                                }
                            }
                        }
                    }
                    @catch (NSException* exception) {
                        snprintf(s_error, sizeof(s_error), "%s", exception.reason.UTF8String ?: "Neural cleanup failed.");
                    }
                    } catch (const std::bad_alloc&) {
                        snprintf(s_error, sizeof(s_error), "Not enough storage or memory to process this take.");
                    }
                    if (generation == s_generation.load()) {
                        write_take_diagnostics(s_count.load(), ok);
                        reported_generation = generation;
                        int expected = 3;
                        s_mic_state.capture_phase.compare_exchange_strong(expected, ok ? 4 : 8, std::memory_order_release);
                    } else {
                        if (ok) unlink(s_path);
                        if (s_archive_current) [[NSFileManager defaultManager] removeItemAtPath:s_archive_current error:nil];
                        s_archive_current = nil; s_pair_archived = false;
                    }
                }
            } else if (state == 5) {
                // Fresh, unreferenced Samplers have their own try-locks in SunVox.
                // The worker does not hold the global render lock or touch live samples.
                int result = sunvox_wrapper_load_unused_sample(s_slot, s_asset_path);
                if (result == 0 && s_subtracks.load())
                    result = sunvox_wrapper_configure_mic_sample_loop(s_slot, s_subtrack_total_frames,
                        !playback_get_mic_state().song_mode);
                if (result == 0) result = sample_bank_prepare_mic_decoder(s_slot, s_asset_path);
                if (result == 0 && s_song && s_subtracks.load()) {
                    if (!prepare_song_publications()) result = -1;
                } else if (result == 0 && !mic_prepare_publication(s_publication, s_slot, s_step, s_col,
                    s_asset_path, s_sample_id, s_original_cell, s_original_column,
                    s_overwrite_erase, s_overwrite_rows, s_song)) result = -1;
                if (result == 0 && !(s_song && s_subtracks.load())) {
                    s_publication.sample.mic_mode = s_subtracks.load() ? 2 : s_overdub.enabled ? 1 : 0;
                    s_publication.sample.mic_pass_count = s_subtracks.load() ? s_subtrack_pass_count : 1;
                    s_publication.sample.mic_period_frames = s_subtracks.load() ? s_subtrack_period_frames : 0;
                    s_publication.sample.mic_total_frames = s_subtracks.load() ? s_subtrack_total_frames : 0;
                    if (s_subtracks.load())
                        snprintf(s_publication.sample.mic_source_path, SAMPLE_MAX_PATH, "%s", s_subtrack_source_path);
                }
                if (result == 0 && s_subtracks.load() && !s_song &&
                    !mic_prepare_subtrack_anchor(s_publication, 0,
                        s_subtrack_pass_count, s_subtrack_total_frames)) result = -1;
                if (result == 0 && !s_song) s_overdub.attach(s_publication);
                if (generation == s_generation.load()) {
                    if (result == 0) {
                        s_job_generation = generation;
                        int expected = 5;
                        s_mic_state.capture_phase.compare_exchange_strong(expected, 6, std::memory_order_release);
                    } else fail_in_phase(5, "Could not prepare the recorded sample. The original cell is intact.");
                }
            } else if (state == 8 && reported_generation != generation &&
                       (s_fault.load() == 5 || s_fault.load() == 6)) {
                write_take_diagnostics(s_count.load(), false);
                reported_generation = generation;
            }
            if (s_mic_state.capture_phase.load() == 9 && s_input_callbacks.load() == 0) {
                close_song_files();
                int expected = 9;
                const uint32_t ready_generation = s_generation.load();
                s_ready_generation.store(ready_generation, std::memory_order_release);
                if (s_mic_state.capture_phase.compare_exchange_strong(expected, 1, std::memory_order_release))
                    restore_ready_haptics(ready_generation);
            } else if (s_mic_state.capture_phase.load() == 7 && s_ready_requested.load() &&
                       s_input_callbacks.load() == 0) {
                close_song_files();
                int expected = 7;
                s_ready_generation.store(s_generation.load(), std::memory_order_release);
                if (s_mic_state.capture_phase.compare_exchange_strong(expected, 1, std::memory_order_release))
                    restore_ready_haptics(generation);
            }
            state_update_prefix();
            usleep(5000);
        }
    }
    return nullptr;
}

static void finish_capture_if_complete() {
    if (s_input_done.load(std::memory_order_acquire) &&
        s_reference_done.load(std::memory_order_acquire)) {
        int expected = 2;
        s_mic_state.capture_phase.compare_exchange_strong(expected, 3, std::memory_order_release);
    }
}

static void capture_reference(uint64_t host, uint32_t frames, const float* stereo) {
    if (s_mic_state.capture_phase.load(std::memory_order_acquire) != 2 || s_reference_done.load()) return;
    const uint64_t end = s_end.load(std::memory_order_acquire);
    const uint64_t context_end = end ? end + (uint64_t)(kContextTailSeconds * s_ticks_per_second) : 0;
    const double ticks_per_frame = s_ticks_per_second / 48000;
    const auto range = mic_frame_range(host, frames, ticks_per_frame, s_origin.load(), context_end);
    uint64_t count = s_reference_count.load(std::memory_order_relaxed);
    const uint32_t n = range.end - range.begin;
    if (n) {
        if (!count) s_first_reference.store(host + (uint64_t)(range.begin * ticks_per_frame));
        if (!s_song_ref_spool.append(stereo + range.begin * 2, n, 2)) {
            s_fault.store(10); s_mic_state.capture_phase.store(8); return;
        }
        s_reference_count.store(count + n, std::memory_order_release);
    }
    if (context_end && host + (uint64_t)(frames * ticks_per_frame) >= context_end) {
        s_reference_done.store(true, std::memory_order_release);
        finish_capture_if_complete();
    }
}

static void capture_input(const AudioTimeStamp* time, AVAudioFrameCount frames,
                          const AudioBufferList* buffers) {
    MicCallbackScope scope;
    if (!buffers->mNumberBuffers || !buffers->mBuffers[0].mData) return;
    s_mic_state.received_frames.fetch_add(frames, std::memory_order_release);
    s_input_timestamp_flags.store(time->mFlags);
    const double gap = s_continuity.observe(time->mSampleTime, frames,
                                           time->mFlags & kAudioTimeStampSampleTimeValid);
    if (gap != 0) s_session_input_gaps.fetch_add(1, std::memory_order_relaxed);
    const float* samples = (const float*)buffers->mBuffers[0].mData;
    const uint32_t stride = std::max<uint32_t>(1, buffers->mBuffers[0].mNumberChannels);
    float peak = 0;
    for (uint32_t i = 0; i < frames; ++i) peak = std::max(peak, fabsf(samples[i * stride]));
    s_mic_state.input_level.store(peak, std::memory_order_relaxed);
    if (s_mic_state.capture_phase.load(std::memory_order_acquire) != 2 || s_input_done.load()) return;
    uint64_t start = s_origin.load(std::memory_order_acquire);
    if (!(time->mFlags & kAudioTimeStampHostTimeValid) || !(time->mFlags & kAudioTimeStampSampleTimeValid)) {
        s_input_missing_timestamps.fetch_add(1);
        s_fault.store(6); s_mic_state.capture_phase.store(8, std::memory_order_release);
        return;
    }
    uint64_t end = s_end.load(std::memory_order_acquire);
    if (end) end += (uint64_t)(kContextTailSeconds * s_ticks_per_second);
    const double ticks_per_frame = s_ticks_per_second / s_rate;
    const auto range = mic_frame_range(time->mHostTime, frames, ticks_per_frame, start, end);
    uint64_t count = s_count.load(std::memory_order_relaxed);
    if (range.end > range.begin) {
        if (count && gap != 0) {
            // Appending non-adjacent buffers would bake a click and a timing
            // jump into the sample. Keep the target intact and expose the fault.
            s_input_gaps.fetch_add(1);
            s_discontinuous_frames.fetch_add((uint64_t)llround(std::abs(gap)));
            s_fault.store(5); s_mic_state.capture_phase.store(8, std::memory_order_release);
            return;
        }
        const uint32_t n = range.end - range.begin;
        if (!count) s_first_input.store(time->mHostTime + (uint64_t)(range.begin * ticks_per_frame));
        float take_peak = s_take_peak.load(std::memory_order_relaxed);
        uint32_t clipped = 0;
        for (uint32_t i = 0; i < n; ++i) {
            const float value = samples[(range.begin + i) * stride];
            take_peak = std::max(take_peak, fabsf(value));
            clipped += fabsf(value) >= 1.f;
        }
        s_take_peak.store(take_peak, std::memory_order_relaxed);
        if (!s_song_mic_spool.append(samples + range.begin * stride, n, stride)) {
            s_fault.store(10); s_mic_state.capture_phase.store(8); return;
        }
        s_input_clipped.fetch_add(clipped, std::memory_order_relaxed);
        s_count.store(count + n, std::memory_order_release);
    }
    if (end && time->mHostTime + (uint64_t)(frames * ticks_per_frame) >= end) {
        s_input_done.store(true, std::memory_order_release);
        finish_capture_if_complete();
    }
}

static void publish_on_audio_thread(bool at_loop_boundary = false) {
    if ((s_overdub.enabled || s_subtracks.load()) && playback_get_mic_state().is_playing &&
        !s_song && !at_loop_boundary) return;
    if (s_mic_state.capture_phase.load(std::memory_order_acquire) != 6) return;
    if (s_job_generation != s_generation.load()) return;
    const int result = s_song && s_subtracks.load()
        ? mic_commit_song_publication(s_song_publications, s_generation, s_job_generation)
        : mic_commit_publication(s_publication, s_generation, s_job_generation);
    if (result == 0) return;
    if (result < 0) {
        s_fault.store(4);
        int expected = 6;
        s_mic_state.capture_phase.compare_exchange_strong(expected, 8, std::memory_order_release);
        return;
    }
    if (s_subtracks.load()) {
        if (s_song) {
            for (const auto& part : s_song_layout)
                sunvox_wrapper_reset_subtrack_playback(part.section, s_col);
        } else sunvox_wrapper_reset_subtrack_playback(s_publication.section, s_publication.column);
    }
    int expected = 6;
    s_mic_state.capture_phase.compare_exchange_strong(expected, 7, std::memory_order_release);
}

static int prepare_on_main_thread(void);
static void shutdown_on_main_thread(void);

int mic_recording_prepare(void) {
    // Isolate.run() uses a short-lived Dart thread. Keep the AVAudioEngine graph
    // and its session lifecycle on the persistent iOS main queue instead.
    if ([NSThread isMainThread]) return prepare_on_main_thread();
    __block int result = -1;
    dispatch_sync(dispatch_get_main_queue(), ^{ result = prepare_on_main_thread(); });
    return result;
}

static int prepare_on_main_thread(void) {
    initialize_state_views();
    if (s_engine && s_engine.running && s_mic_state.capture_phase.load() == 1 &&
        s_configured_input_choice == s_mic_state.input_choice.load() &&
        s_configured_output_choice == s_output_choice.load()) return 0;
    AVAudioSession* initial_session = AVAudioSession.sharedInstance;
    NSDictionary* initial_route = @{
        @"routeBeforeSession": initial_session.currentRoute.description,
        @"inputsBeforeSession": initial_session.availableInputs.description ?: @"none",
        @"categoryBeforeSession": initial_session.category,
        @"optionsBeforeSession": @(initial_session.categoryOptions)};
    s_route_attempt = initial_route;
    mic_recording_route_availability(); // Remember wired output before speaker override.
    mic_recording_shutdown();
    if ([[AVAudioSession sharedInstance] recordPermission] != AVAudioSessionRecordPermissionGranted) {
        fail("Allow microphone access in Settings to use Mic test."); return -1;
    }
    if (playback_suspend_device_for_mic() != 0) {
        fail("Stop full-mix recording before preparing the microphone."); return -1;
    }
    s_device_suspended = true;
    s_fault.store(0);
    @try {
        NSError* error = nil;
        AVAudioSession* session = [AVAudioSession sharedInstance];
        if (@available(iOS 17.0, *)) {} else {
            @throw [NSException exceptionWithName:@"MicVersion" reason:@"Neural mic test requires iOS 17 or later." userInfo:nil];
        }
        // Measurement disables output dynamics and lowers speaker playback,
        // persisting after a take while this engine remains prepared. Use the
        // ordinary playback policy; neural AEC still receives non-VPIO input.
        const int output_choice = s_output_choice.load();
        // The previous miniaudio session may still pin the speaker route.
        // Hardware rendering is suspended here; rebuild the session preference
        // before asking iOS to enumerate the Lightning/USB input ports.
        [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
        [session setPreferredInput:nil error:nil];
        if (![session setActive:NO error:&error])
            @throw [NSException exceptionWithName:@"MicSession" reason:error.localizedDescription userInfo:nil];
        const AVAudioSessionCategoryOptions options = AVAudioSessionCategoryOptionMixWithOthers |
            (output_choice == 0 ? AVAudioSessionCategoryOptionDefaultToSpeaker : 0);
        if (![session setCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault
                         options:options error:&error])
            @throw [NSException exceptionWithName:@"MicSession" reason:error.localizedDescription userInfo:nil];
        [session setPreferredSampleRate:48000 error:nil];
        // No monitoring: favor scheduling headroom over the smallest latency.
        [session setPreferredIOBufferDuration:0.02 error:nil];
        s_previous_haptics = session.allowHapticsAndSystemSoundsDuringRecording;
        // The prepared graph can run while editing in either Sample or Mic mode.
        // Suppress mechanical feedback only once an actual take begins.
        s_haptics_configured = [session setAllowHapticsAndSystemSoundsDuringRecording:YES error:nil];
        if (![session setActive:YES error:&error])
            @throw [NSException exceptionWithName:@"MicSession" reason:error.localizedDescription userInfo:nil];
        bool input_configured = false;
        int input_choice = s_mic_state.input_choice.load();
        if (input_choice == 3) {
            input_choice = 0;
            if (output_choice == 1) {
                for (AVAudioSessionPortDescription* port in session.availableInputs)
                    if (wired_port(port.portType)) { input_choice = 2; break; }
            }
            s_mic_state.input_choice.store(input_choice);
        }
        if (input_choice == 2 && output_choice == 0)
            @throw [NSException exceptionWithName:@"MicRoute" reason:@"Wired microphone requires wired output on iOS." userInfo:nil];
        // Speaker override also selects the built-in microphone. Clear it before
        // choosing a wired port; Bluetooth category options remain disabled.
        if (output_choice == 1) [session setPreferredInput:nil error:nil];
        if (![session overrideOutputAudioPort:output_choice == 0 ? AVAudioSessionPortOverrideSpeaker : AVAudioSessionPortOverrideNone error:&error])
            @throw [NSException exceptionWithName:@"MicRoute" reason:error.localizedDescription userInfo:nil];
        NSMutableDictionary* attempt = [initial_route mutableCopy];
        [attempt addEntriesFromDictionary:@{@"routeBeforeInputSelection": session.currentRoute.description,
            @"availableInputsBeforeSelection": session.availableInputs.description ?: @"none",
            @"options": @(session.categoryOptions), @"rate": @(session.sampleRate)}];
        s_route_attempt = [attempt copy];
        for (AVAudioSessionPortDescription* port in session.availableInputs) {
            if (input_choice == 2 ? wired_port(port.portType) : [port.portType isEqualToString:AVAudioSessionPortBuiltInMic]) {
                if (input_choice == 2) {
                    if (![session setPreferredInput:port error:&error])
                        @throw [NSException exceptionWithName:@"MicInput" reason:error.localizedDescription userInfo:nil];
                    input_configured = true;
                    break;
                }
                NSMutableArray* sources = [NSMutableArray new];
                for (AVAudioSessionDataSourceDescription* source in port.dataSources) {
                    [sources addObject:@{@"name": source.dataSourceName,
                        @"location": source.location ?: @"", @"orientation": source.orientation ?: @"",
                        @"polarPatterns": source.supportedPolarPatterns ?: @[]}];
                }
                s_available_input_sources = [sources copy];
                if (![session setPreferredInput:port error:&error])
                    @throw [NSException exceptionWithName:@"MicInput" reason:error.localizedDescription userInfo:nil];
                AVAudioSessionDataSourceDescription* selected = nil;
                for (AVAudioSessionDataSourceDescription* source in port.dataSources) {
                    NSString* orientation = input_choice == 1 ? AVAudioSessionOrientationFront : AVAudioSessionOrientationBottom;
                    if ([source.orientation isEqualToString:orientation]) { selected = source; break; }
                }
                if (input_choice == 1 && (!selected || ![selected.supportedPolarPatterns containsObject:AVAudioSessionPolarPatternCardioid]))
                    @throw [NSException exceptionWithName:@"MicDirection" reason:@"Front directional mic is unavailable. Select Bottom input." userInfo:nil];
                if (selected) {
                    NSString* polar = input_choice == 1 ? AVAudioSessionPolarPatternCardioid : AVAudioSessionPolarPatternOmnidirectional;
                    if (![selected setPreferredPolarPattern:polar error:&error] ||
                        ![port setPreferredDataSource:selected error:&error])
                        @throw [NSException exceptionWithName:@"MicDirection" reason:error.localizedDescription userInfo:nil];
                }
                input_configured = true;
                break;
            }
        }
        if (!input_configured)
            @throw [NSException exceptionWithName:@"MicInput" reason:@"Selected microphone unavailable. Reconnect it or choose the built-in microphone." userInfo:nil];
        s_configured_input_choice = input_choice;
        s_configured_output_choice = output_choice;
        AVAudioSessionPortDescription* actual_output = session.currentRoute.outputs.firstObject;
        if (output_choice == 1 && !wired_port(actual_output.portType))
            @throw [NSException exceptionWithName:@"MicRoute" reason:@"Wired headphones unavailable. Reconnect them or select Speaker." userInfo:nil];
        AVAudioSessionPortDescription* actual_input = session.currentRoute.inputs.firstObject;
        if (input_choice == 2 ? !wired_port(actual_input.portType) : ![actual_input.portType isEqualToString:AVAudioSessionPortBuiltInMic])
            @throw [NSException exceptionWithName:@"MicRoute" reason:@"The selected microphone route is unavailable." userInfo:nil];
        s_engine = [[AVAudioEngine alloc] init];
        AVAudioInputNode* input = s_engine.inputNode;
        if (![input setVoiceProcessingEnabled:NO error:&error])
            @throw [NSException exceptionWithName:@"MicAEC" reason:error.localizedDescription userInfo:nil];
        AVAudioFormat* input_format = [input outputFormatForBus:0];
        // AVAudioSinkNode must receive the hardware input format. Keep the
        // existing 48 kHz capture/reference clock; never reinterpret 44.1 kHz.
        if (input_format.sampleRate != 48000 || input_format.channelCount == 0 ||
            input_format.commonFormat != AVAudioPCMFormatFloat32)
            @throw [NSException exceptionWithName:@"MicFormat" reason:@"This microphone must support 48 kHz recording. Select the built-in microphone or another wired device." userInfo:nil];
        s_rate = input_format.sampleRate;
        mach_timebase_info_data_t tb; mach_timebase_info(&tb);
        s_ticks_per_second = 1e9 * (double)tb.denom / tb.numer;
        AVAudioFormat* stereo = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
        s_mic_state.output_frames.store(0);
        s_mic_state.received_frames.store(0);
        s_continuity = {};
        s_reference_continuity = {};
        s_session_input_gaps.store(0);
        s_speaker_envelope.reset(1.f);
        s_output_limiter.reset();
        s_speaker_take_generation = 0;
        s_source = [[AVAudioSourceNode alloc] initWithFormat:stereo renderBlock:^OSStatus(
                BOOL* silent, const AudioTimeStamp* time, AVAudioFrameCount frames, AudioBufferList* data) {
            MicCallbackScope scope;
            const bool measuring = s_mic_state.capture_phase.load(std::memory_order_acquire) == 2;
            const uint64_t render_begin = measuring ? mach_absolute_time() : 0;
            const double reference_gap = s_reference_continuity.observe(time->mSampleTime, frames,
                time->mFlags & kAudioTimeStampSampleTimeValid);
            if (measuring && (!((time->mFlags & kAudioTimeStampHostTimeValid) &&
                (time->mFlags & kAudioTimeStampSampleTimeValid)) ||
                (s_reference_count.load() && reference_gap != 0))) {
                s_reference_gaps.fetch_add(1); s_fault.store(7); s_mic_state.capture_phase.store(8);
            }
            *silent = NO;
            publish_on_audio_thread();
            if (s_mic_state.capture_phase.load(std::memory_order_acquire) == 2 && s_start.load() == 0 &&
                playback_get_mic_state().is_playing) {
                const uint64_t begin = std::max(time->mHostTime, s_origin.load());
                // Stopped REC is armed before playback chooses its section.
                // Resolve that destination when Play actually starts.
                if (s_mic_state.first_step.load() < 0) {
                    const MicPlaybackState transport = playback_get_mic_state();
                    const MicPlaybackState* playback = &transport;
                    const int start = table_get_section_start_step(playback->current_section);
                    const int end = start + table_get_section_step_count(playback->current_section);
                    const int step = std::max(start, std::min(playback->current_step, end - 1));
                    s_mic_state.first_step.store(step);
                    s_mic_state.saved_step.store(step);
                    s_overwrite_section = playback->current_section;
                    s_loop_tape.period = (uint64_t)llround(
                        (end - start) * 60.0 * s_ticks_per_second / (playback->bpm * 4.0));
                }
                s_start.store(begin, std::memory_order_release);
                if (s_take_model != 7) s_overwrite_coverage.touch(s_mic_state.first_step.load());
                if (s_song) s_song_timeline.start(begin);
                if (s_loop_latched) s_loop_tape.start(begin);
                if (s_take_model == 7) s_calibration_start.store(time->mHostTime, std::memory_order_release);
            }
            for (uint32_t base = 0; base < frames; base += 4096) {
                uint32_t n = std::min<uint32_t>(4096, frames - base);
                s_render_host = time->mHostTime + (uint64_t)(base * s_ticks_per_second / 48000);
                playback_render_voice(s_render_scratch, n);
                // Read capture state AFTER rendering: Play may arrive while an
                // idle callback is already running. Its first rendered note must
                // still receive the reduced level before reaching the speaker.
                const bool capturing = s_mic_state.capture_phase.load(std::memory_order_acquire) == 2;
                const float speaker_gain = capturing ? s_backing_gain.load() : 1.f;
                const uint32_t generation = s_work_generation.load();
                if (capturing && s_speaker_take_generation != generation) {
                    s_speaker_envelope.reset(speaker_gain);
                    s_speaker_take_generation = generation;
                }
                s_speaker_envelope.set_target(speaker_gain, 2400); // 50 ms at 48 kHz
                float before_peak = 0, after_peak = 0;
                uint32_t over_full_scale = 0;
                for (uint32_t i = 0; i < n; ++i) {
                    const float gain = s_speaker_envelope.next();
                    const float mono = (s_render_scratch[i * 2] + s_render_scratch[i * 2 + 1]) * 0.5f;
                    for (uint32_t c = 0; c < 2; ++c) {
                        float& value = s_render_scratch[i * 2 + c];
                        before_peak = std::max(before_peak, fabsf(value));
                        // A mono model needs the SAME waveform at both speakers;
                        // downmixing a stereo reference after output is insufficient.
                        value = (capturing && output_choice == 0 ? mono : value) * gain;
                        after_peak = std::max(after_peak, fabsf(value));
                        over_full_scale += fabsf(value) > 1.f;
                    }
                }
                s_output_limiter.process(s_render_scratch, n);
                capture_reference(s_render_host, n, s_render_scratch);
                if (measuring || capturing) {
                    s_output_peak.store(std::max(s_output_peak.load(), before_peak));
                    s_scaled_output_peak.store(std::max(s_scaled_output_peak.load(), after_peak));
                    s_output_over_full_scale.fetch_add(over_full_scale);
                }
                for (uint32_t b = 0; b < data->mNumberBuffers; ++b) {
                    float* dest = (float*)data->mBuffers[b].mData;
                    const uint32_t channels = data->mBuffers[b].mNumberChannels;
                    for (uint32_t i = 0; i < n; ++i)
                        for (uint32_t c = 0; c < channels; ++c)
                            dest[(base + i) * channels + c] = s_render_scratch[i * 2 + std::min<uint32_t>(1, data->mNumberBuffers == 1 ? c : b)];
                }
            }
            s_mic_state.output_frames.fetch_add(frames, std::memory_order_release);
            if (measuring) {
                const uint64_t elapsed = mach_absolute_time() - render_begin;
                // Only the source callback writes these during a take.
                if (elapsed > s_render_max_ticks.load(std::memory_order_relaxed))
                    s_render_max_ticks.store(elapsed, std::memory_order_relaxed);
                if (elapsed > frames * s_ticks_per_second / 48000)
                    s_render_over_budget.fetch_add(1, std::memory_order_relaxed);
            }
            return noErr;
        }];
        s_sink = [[AVAudioSinkNode alloc] initWithReceiverBlock:^OSStatus(
                const AudioTimeStamp* time, AVAudioFrameCount frames, const AudioBufferList* data) {
            capture_input(time, frames, data); return noErr;
        }];
        [s_engine attachNode:s_source]; [s_engine attachNode:s_sink];
        [s_engine connect:s_source to:s_engine.mainMixerNode format:stereo];
        // Keep the explicit output branch; input activity alone does not prove
        // that SunVox is rendering. Reference is copied after application gain.
        s_engine.mainMixerNode.outputVolume = 1.f;
        [s_engine connect:s_engine.mainMixerNode to:s_engine.outputNode format:nil];
        [s_engine connect:input to:s_sink format:input_format];
        [s_engine prepare];
        s_error[0] = '\0';
        s_worker_running.store(true);
        if (pthread_create(&s_worker, nullptr, worker_main, nullptr) != 0) {
            s_worker_running.store(false);
            @throw [NSException exceptionWithName:@"MicWorker" reason:@"Could not start recording worker" userInfo:nil];
        }
        s_ready_generation.store(s_generation.load(), std::memory_order_release);
        s_mic_state.capture_phase.store(1, std::memory_order_release);
        if (![s_engine startAndReturnError:&error])
            @throw [NSException exceptionWithName:@"MicEngine" reason:error.localizedDescription userInfo:nil];
        s_io_duration = session.IOBufferDuration;
        s_input_latency = session.inputLatency;
        s_output_latency = session.outputLatency;
        s_output_volume = session.outputVolume;
        s_interruption = [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionInterruptionNotification
            object:session queue:nil usingBlock:^(NSNotification*) {
                interrupt_capture(2);
            }];
        s_route_change = [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionRouteChangeNotification
            object:session queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification* note) {
                NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
                if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable || reason == AVAudioSessionRouteChangeReasonNewDeviceAvailable) {
                    s_wired_output_available = false;
                    mic_recording_route_availability();
                    AVAudioSessionPortDescription* actual_input = session.currentRoute.inputs.firstObject;
                    AVAudioSessionPortDescription* actual_output = session.currentRoute.outputs.firstObject;
                    const bool input_matches = s_configured_input_choice == 2
                        ? wired_port(actual_input.portType)
                        : [actual_input.portType isEqualToString:AVAudioSessionPortBuiltInMic];
                    const bool output_matches = s_configured_output_choice == 1
                        ? wired_port(actual_output.portType)
                        : [actual_output.portType isEqualToString:AVAudioSessionPortBuiltInSpeaker];
                    // Connecting Bluetooth must not fault a still-valid built-in route.
                    if (!input_matches || !output_matches) interrupt_capture(3);
                }
            }];
        NSLog(@"[MIC_RECORDING] Ready: AEC=%d AGC=%d input=%.0fHz/%u output=%@ route=%@",
              input.voiceProcessingEnabled, input.voiceProcessingAGCEnabled, s_rate,
              (unsigned)input_format.channelCount, [s_engine.outputNode inputFormatForBus:0], session.currentRoute);
        save_route_attempt(nil);
        return 0;
    } @catch (NSException* exception) {
        char message[256]; snprintf(message, sizeof(message), "%s", exception.reason.UTF8String ?: "Could not prepare microphone audio");
        save_route_attempt(exception.reason);
        // A failed headphone setup must not spill ongoing playback to speaker.
        if (s_output_choice.load() == 1) playback_stop();
        mic_recording_shutdown(); fail(message); return -1;
    }
}

void mic_recording_shutdown(void) {
    if ([NSThread isMainThread]) { shutdown_on_main_thread(); return; }
    dispatch_sync(dispatch_get_main_queue(), ^{ shutdown_on_main_thread(); });
}

uint32_t mic_recording_begin_shutdown(void) {
    __block uint32_t token = 0;
    void (^stop_input)(void) = ^{
        if (s_interruption) [[NSNotificationCenter defaultCenter] removeObserver:s_interruption];
        if (s_route_change) [[NSNotificationCenter defaultCenter] removeObserver:s_route_change];
        s_interruption = nil; s_route_change = nil;
        [s_engine stop];
        token = mic_recording_cancel();
        if (s_device_suspended) {
            s_device_suspended = false;
            playback_resume_device_after_mic();
        }
    };
    if ([NSThread isMainThread]) stop_input();
    else dispatch_sync(dispatch_get_main_queue(), stop_input);
    return token;
}

static void shutdown_on_main_thread(void) {
    s_generation.fetch_add(1);
    s_mic_state.capture_phase.store(0);
    if (s_interruption) [[NSNotificationCenter defaultCenter] removeObserver:s_interruption];
    if (s_route_change) [[NSNotificationCenter defaultCenter] removeObserver:s_route_change];
    s_interruption = nil; s_route_change = nil;
    [s_engine stop];
    while (s_input_callbacks.load(std::memory_order_acquire) != 0) usleep(1000);
    if (s_worker_running.exchange(false)) pthread_join(s_worker, nullptr);
    close_song_files();
    const bool owned_device = s_device_suspended;
    s_device_suspended = false;
    s_engine = nil; s_source = nil; s_sink = nil;
    s_configured_input_choice = -1;
    s_configured_output_choice = -1;
    if (s_haptics_configured) {
        [[AVAudioSession sharedInstance] setAllowHapticsAndSystemSoundsDuringRecording:s_previous_haptics error:nil];
        s_haptics_configured = false;
    }
    MicAudioBuffer().swap(s_loaded_mic); s_capture = nullptr;
    MicAudioBuffer().swap(s_loaded_reference); s_reference = nullptr;
    s_count.store(0); s_mic_state.input_level.store(0);
    if (owned_device) playback_resume_device_after_mic();
    s_ready_generation.store(s_generation.load(), std::memory_order_release);
    state_update_prefix();
}

static void restore_ready_haptics(uint32_t generation) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NativeStateLock state_lock(native_state_mutex());
        if (s_generation.load(std::memory_order_acquire) == generation &&
            s_mic_state.capture_phase.load(std::memory_order_acquire) == 1 &&
            [[AVAudioSession sharedInstance] setAllowHapticsAndSystemSoundsDuringRecording:YES error:nil]) {
            s_haptics_configured = true;
        }
    });
}

int mic_recording_set_backing_db(int db) {
    const int state = s_mic_state.capture_phase.load(std::memory_order_acquire);
    if (!mic_speaker_db_supported(db) || (state != 0 && state != 1 && state != 8)) return -1;
    s_mic_state.backing_choice.store(db);
    if (!s_worker_running.load()) state_update_prefix();
    s_backing_gain.store(mic_speaker_gain_for_db(db));
    return 0;
}

int mic_recording_set_model(int model) {
    const int state = s_mic_state.capture_phase.load(std::memory_order_acquire);
    if (!mic_recording_model_available(model) || (state != 0 && state != 1 && state != 8)) return -1;
    s_mic_state.model_choice.store(model);
    if (!s_worker_running.load()) state_update_prefix();
    return 0;
}

int mic_recording_model_available(int model) {
    if (model == 10) return 1;
    if (model < 0 || model > 9) return 0;
    static NSArray<NSNumber*>* enabled;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL* url = [[NSBundle mainBundle] URLForResource:@"profile" withExtension:@"json" subdirectory:@"NeuralMicModels"];
        NSData* data = url ? [NSData dataWithContentsOfURL:url] : nil;
        NSDictionary* profile = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id values = [profile isKindOfClass:NSDictionary.class] ? profile[@"enabledModes"] : nil;
        enabled = [values isKindOfClass:NSArray.class] ? [values copy] : @[@2, @9];
    });
    return [enabled containsObject:@(model)] ? 1 : 0;
}

int mic_recording_set_loop_mode(int mode) {
    NativeStateLock state_lock(native_state_mutex());
    const int phase = s_mic_state.capture_phase.load();
    if ((mode != 0 && mode != 1 && mode != 2) ||
        (phase != 0 && phase != 1 && phase != 2)) return -1;
    s_mic_state.loop_mode_choice.store(mode);
    if (!s_worker_running.load()) state_update_prefix();
    return 0;
}
int mic_recording_set_input(int input) {
    const int state = s_mic_state.capture_phase.load(std::memory_order_acquire);
    if ((input != 0 && input != 1 && input != 2 && input != 3) || (state != 0 && state != 1 && state != 8)) return -1;
    s_mic_state.input_choice.store(input);
    if (!s_worker_running.load()) state_update_prefix();
    return 0; // The next prepare rebuilds the graph for this input.
}

static int start_take(const char* path, bool song, int first_section, bool loop_latched = false) {
    NativeStateLock state_lock(native_state_mutex());
    if (s_mic_state.capture_phase.load() != 1 ||
        (loop_latched && playback_get_mic_state().song_mode) ||
        !path || strlen(path) + 32 >= sizeof(s_path) ||
        (s_mic_state.model_choice.load() == 7 &&
         (playback_get_mic_state().song_mode || playback_get_mic_state().is_playing || loop_latched))) return -1;
    close_song_files();
    s_subtrack_source_path[0] = 0;
    s_subtrack_pass_count = s_subtrack_period_frames = s_subtrack_total_frames = 0;
    s_song_layout.clear();
    s_song_publications.clear();
    s_ready_requested.store(false);
    s_loop_latched = loop_latched;
    const MicPlaybackState transport = playback_get_mic_state();
    const MicPlaybackState* playback = &transport;
    const int start = table_get_section_start_step(playback->current_section);
    const int end = start + table_get_section_step_count(playback->current_section);
    const int first_step = playback->is_playing
        ? std::max(start, std::min(playback->current_step, end - 1)) : -1;
    s_loop_tape.reset(!playback->is_playing, (uint64_t)llround(
        (end - start) * 60.0 * s_ticks_per_second / (playback->bpm * 4.0)));
    s_loop_rotation = 0; s_loop_full = false;
    s_mic_state.first_step.store(first_step);
    s_mic_state.saved_step.store(first_step);
    s_overwrite_section = playback->is_playing ? playback->current_section : -1;
    s_overwrite_rows = std::min(table_get_max_steps(), MAX_SEQUENCER_STEPS);
    s_overwrite_coverage.reset();
    std::fill_n(s_overwrite_erase, MAX_SEQUENCER_STEPS, false);
    const int column = s_mic_state.target_column.load();
    if (column >= 0) {
        for (int row = 0; row < s_overwrite_rows; ++row) {
            const Cell* cell = table_get_cell(row, column);
            if (cell) s_original_column[row] = *cell;
        }
    }
    if (!s_overdub.capture(loop_latched && s_mic_state.loop_mode_choice.load() == 1,
        s_original_column, s_overwrite_rows)) return -1;
    if (song && (!playback_get_mic_state().song_mode || first_section < 0 ||
        first_section >= table_get_sections_count() || s_mic_state.model_choice.load() == 7)) return -1;
    {
        snprintf(s_song_base, sizeof(s_song_base), "%s", path);
        char* extension = strrchr(s_song_base, '.');
        if (extension) *extension = 0;
        snprintf(s_song_mic_path, sizeof(s_song_mic_path), "%s.mic.f32", s_song_base);
        snprintf(s_song_ref_path, sizeof(s_song_ref_path), "%s.reference.f32", s_song_base);
        s_subtracks.store(song || (loop_latched && s_mic_state.loop_mode_choice.load() == 2));
        s_pass_repeat.store(song && playback->is_playing
            ? (uint32_t)std::max(0, playback_get_state_ptr()->current_section_loop) : 0);
        if (s_subtracks.load())
            snprintf(s_pass_path, sizeof(s_pass_path), "%s.passes.bin", s_song_base);
        s_song_mic_file = fopen(s_song_mic_path, "w+b");
        s_song_ref_file = fopen(s_song_ref_path, "w+b");
        if (s_subtracks.load()) s_pass_file = fopen(s_pass_path, "w+b");
        if (!s_song_mic_file || !s_song_ref_file || (s_subtracks.load() && !s_pass_file)) {
            close_song_files(); return -1;
        }
        s_song_mic_spool.reset(48000 * 2);
        s_song_ref_spool.reset(48000 * 2);
        if (s_subtracks.load()) s_pass_spool.reset(4096);
        s_song_timeline.reset(first_section);
        s_song_index = 0; s_song_loaded = false;
        s_song = song;
    }
    snprintf(s_path, sizeof(s_path), "%s", path);
    s_work_generation = s_generation.fetch_add(1) + 1;
    s_fault.store(0);
    s_error[0] = '\0';
    s_input_gaps.store(0); s_input_missing_timestamps.store(0);
    s_discontinuous_frames.store(0); s_input_clipped.store(0); s_take_peak.store(0);
    s_render_max_ticks.store(0); s_render_over_budget.store(0);
    s_output_peak.store(0); s_scaled_output_peak.store(0); s_output_over_full_scale.store(0);
    s_reference_gaps.store(0); s_reference_count.store(0); s_first_reference.store(0);
    s_input_done.store(false); s_reference_done.store(false);
    s_processing_seconds = 0; s_clean_frames = 0; s_clean_rate = 16000; s_clean_peak = 0; s_clean_gain = 1; s_clean_loud_window_rms = 0;
    s_take_model = s_mic_state.model_choice.load(); s_echo_diagnostics = {}; s_mic_state.processing_progress.store(0);
    s_calibration_start.store(0); s_calibration_end.store(0); s_calibration_full_loop.store(false);
    s_calibration_diagnostics = {};
    s_calibration_expected_frames = 0; s_comparison_exported = false;
    s_pair_archived = false; s_archive_current = nil;
    s_take_backing_db = s_mic_state.backing_choice.load();
    s_take_hardware_volume = [AVAudioSession sharedInstance].outputVolume;
    s_take_microphone_mode = -1;
    if (@available(iOS 15.0, *)) s_take_microphone_mode = (int)[AVCaptureDevice activeMicrophoneMode];
    s_count.store(0); s_first_input.store(0); s_start.store(0); s_end.store(0);
    if ([[AVAudioSession sharedInstance] setAllowHapticsAndSystemSoundsDuringRecording:NO error:nil])
        s_haptics_configured = true;
    s_origin.store(mach_absolute_time());
    s_mic_state.capture_phase.store(2, std::memory_order_release);
    return 0;
}
int mic_recording_start(const char* path) { return start_take(path, false, -1); }
int mic_recording_start_loop(const char* path) { return start_take(path, false, -1, true); }
int mic_recording_start_song(const char* path, int first_section) { return start_take(path, true, first_section); }
int mic_recording_set_target_column(int col) {
    if (s_mic_state.capture_phase.load() != 1 || col < 0 || col >= table_get_max_cols()) return -1;
    s_mic_state.target_column.store(col);
    if (!s_worker_running.load()) state_update_prefix();
    return 0;
}
int hypnopitch_mic_overwrite_column(void) {
    if (s_overdub.enabled) return -1;
    const int phase = s_mic_state.capture_phase.load(std::memory_order_acquire);
    if (phase < 2 || phase > 6 || mic_recording_calibrating()) return -1;
    return s_mic_state.target_column.load();
}
int mic_recording_suppress_cell(int step, int col, int frame_offset) {
    if (col != hypnopitch_mic_overwrite_column()) return 0;
    if (s_mic_state.capture_phase.load() == 2) {
        const uint64_t host = s_render_host + (uint64_t)(frame_offset * s_ticks_per_second / 48000);
        const uint64_t end = s_end.load();
        if (!end || host < end) s_overwrite_coverage.touch(step);
    }
    return 1;
}
void mic_recording_stop(void) {
    if (s_mic_state.capture_phase.load() == 2) {
        if (s_take_model == 7 && !s_calibration_end.load()) { mic_recording_cancel(); return; }
        uint64_t expected = 0;
        s_end.compare_exchange_strong(expected, mach_absolute_time());
    }
}
uint32_t mic_recording_cancel(void) {
    NativeStateLock state_lock(native_state_mutex());
    const uint32_t generation = s_generation.fetch_add(1) + 1;
    // Worker buffers are not reused until its current job has acknowledged cancellation.
    if (s_worker_running.load()) {
        s_mic_state.capture_phase.store(9, std::memory_order_release);
    } else {
        s_mic_state.capture_phase.store(0);
        s_ready_generation.store(generation, std::memory_order_release);
        state_update_prefix();
    }
    return generation;
}
int mic_recording_calibrating(void) {
    return s_mic_state.capture_phase.load(std::memory_order_acquire) == 2 && s_take_model == 7 && !s_calibration_end.load();
}
int mic_recording_state(void) { return s_mic_state.capture_phase.load(std::memory_order_acquire); }
float mic_recording_level(void) { return s_mic_state.input_level.load(std::memory_order_relaxed); }
float mic_recording_seconds(void) {
    const uint64_t start = s_start.load(), end = s_end.load();
    const uint64_t now = end ? end : mach_absolute_time();
    return start && now > start ? (float)((now - start) / s_ticks_per_second) : 0;
}
int mic_recording_processing_progress(void) {
    // Ready is published only by the worker after the old callbacks drain.
    // A new command may initialize per-take inputs while Ready, so the prefix
    // publisher must not read that ordinary configuration until phase 2's handoff.
    const int phase = s_mic_state.capture_phase.load(std::memory_order_acquire);
    if (phase == 0 || phase == 1) return s_mic_state.processing_progress.load();
    return s_take_model != 0 ? s_mic_state.processing_progress.load() : mic_neural_progress();
}
uint64_t mic_recording_rendered_frames(void) { return s_mic_state.output_frames.load(std::memory_order_acquire); }
uint64_t mic_recording_input_frames(void) { return s_mic_state.received_frames.load(std::memory_order_acquire); }
const char* mic_recording_error(void) {
    switch (s_fault.load()) {
        case 1: return "Microphone capture exceeded its buffer capacity.";
        case 2: return "Audio was interrupted. Stop playback and prepare Mic test again.";
        case 3: return "Audio route changed. Check microphone settings and prepare the microphone again.";
        case 4: return "Recording destination changed. The original cell is intact.";
        case 5: return "Microphone audio skipped frames. Stop playback and prepare Mic test again.";
        case 6: return "Microphone timestamps were lost. Stop playback and prepare Mic test again.";
        case 7: return "Speaker reference skipped frames. Stop playback and prepare Mic test again.";
        case 9: return "Song sections changed during recording. Stop and record again.";
        case 10: return "Storage could not keep up with microphone recording. The original cells are intact.";
        default: return s_error;
    }
}
int mic_recording_acknowledge(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (s_mic_state.capture_phase.load() != 7) return s_mic_state.capture_phase.load();
    if (s_song && !s_subtracks.load() && ++s_song_index < s_song_timeline.count) {
        s_mic_state.capture_phase.store(3, std::memory_order_release);
    } else {
        s_ready_requested.store(true, std::memory_order_release);
    }
    return s_mic_state.capture_phase.load();
}
int mic_recording_publish(int slot, int step, int col, const char* path, const char* id) {
    NativeStateLock state_lock(native_state_mutex());
    if (s_mic_state.capture_phase.load() != 4 || slot < 0 || slot >= MAX_SAMPLE_SLOTS - 1 || !path || !id ||
        strlen(path) >= sizeof(s_asset_path) || strlen(id) >= sizeof(s_sample_id) ||
        sample_bank_is_loaded(slot)) return -1;
    Cell* cell = table_get_cell(step, col);
    if (!cell) return -1;
    for (int r = 0; r < table_get_max_steps(); ++r)
        for (int c = 0; c < table_get_max_cols(); ++c)
            if (table_get_cell(r, c)->sample_slot == slot) return -1;
    s_slot = slot; s_step = step; s_col = col; s_original_cell = *cell;
    snprintf(s_asset_path, sizeof(s_asset_path), "%s", path);
    snprintf(s_sample_id, sizeof(s_sample_id), "%s", id);
    s_work_generation = s_generation.load();
    s_mic_state.capture_phase.store(5, std::memory_order_release);
    return 0;
}

void hypnopitch_mic_loop_boundary(int frame_offset) {
    if ((s_overdub.enabled || s_subtracks.load()) && s_mic_state.capture_phase.load() == 6) { publish_on_audio_thread(true); return; }
    if (s_mic_state.capture_phase.load(std::memory_order_acquire) != 2 || !s_start.load() || s_end.load() || s_song) return;
    uint64_t expected = 0;
    const uint64_t end = s_render_host + (uint64_t)(frame_offset * s_ticks_per_second / 48000);
    if (s_loop_latched) { s_loop_tape.boundary(end); return; }
    if (s_take_model == 7 && !s_calibration_end.load()) {
        const MicPlaybackState transport = playback_get_mic_state();
        const MicPlaybackState* playback = &transport;
        s_calibration_expected_frames = (uint32_t)llround(
            table_get_section_step_count(playback->current_section) * 60.0 * 48000 / (playback->bpm * 4.0));
        s_start.store(end, std::memory_order_release);
        s_calibration_end.store(end, std::memory_order_release);
        return;
    }
    if (s_end.compare_exchange_strong(expected, end, std::memory_order_release) && s_take_model == 7)
        s_calibration_full_loop.store(true, std::memory_order_release);
}

void hypnopitch_mic_pattern_boundary(int frame_offset, int pattern, int next_pattern) {
    if (s_mic_state.capture_phase.load(std::memory_order_acquire) != 2 || !s_song ||
        !s_start.load() || s_end.load() || pattern == next_pattern) return;
    const uint64_t host = s_render_host + (uint64_t)(frame_offset * s_ticks_per_second / 48000);
    if (next_pattern < 0) {
        uint64_t expected = 0;
        s_end.compare_exchange_strong(expected, host, std::memory_order_release);
    } else {
        const int section = sunvox_wrapper_section_for_pattern(next_pattern);
        if (!s_song_timeline.advance(section, host)) {
            s_fault.store(9); s_mic_state.capture_phase.store(8, std::memory_order_release);
        }
    }
}
void hypnopitch_mic_pass_boundary(int frame_offset, int pattern, int next_pattern, int next_repeat) {
    sunvox_wrapper_note_pass_boundary(pattern, next_pattern, next_repeat);
    if (!s_subtracks.load(std::memory_order_acquire) ||
        s_mic_state.capture_phase.load(std::memory_order_acquire) != 2 ||
        !s_start.load() || s_end.load() || next_pattern < 0) return;
    const int next_section = sunvox_wrapper_section_for_pattern(next_pattern);
    if (next_section < 0) return;
    const uint32_t repeat = s_song.load() ? (uint32_t)std::max(0, next_repeat)
        : s_pass_repeat.fetch_add(1, std::memory_order_relaxed) + 1;
    const MicPlaybackState playback = playback_get_mic_state();
    const uint64_t period = (uint64_t)llround(table_get_section_step_count(next_section) *
        60.0 * 48000 / (playback.bpm * 4.0));
    const uint64_t host = s_render_host + (uint64_t)(frame_offset * s_ticks_per_second / 48000);
    if (!s_pass_spool.append({host, next_section, repeat, period})) {
        s_fault.store(10);
        s_mic_state.capture_phase.store(8, std::memory_order_release);
    }
}

int mic_recording_run_output_check(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        // The app's Provider instances are lazy on the projects screen. This
        // opt-in check can bootstrap an empty native engine without loading or
        // editing a user project; a normal relaunch discards this test state.
        if (!sunvox_wrapper_is_initialized()) {
            table_init();
            sample_bank_init();
            playback_init();
        }
        if ([[NSProcessInfo processInfo].environment[@"HP_MIC_MODEL_CHECK"] isEqualToString:@"filter"])
            mic_recording_set_model(5);
        if ([[NSProcessInfo processInfo].environment[@"HP_MIC_MODEL_CHECK"] isEqualToString:@"filter-vocals"])
            mic_recording_set_model(6);
        NSString* route_check = [NSProcessInfo processInfo].environment[@"HP_MIC_ROUTE_CHECK"];
        if (route_check) {
            mic_recording_set_output(1);
            mic_recording_set_input([route_check isEqualToString:@"wired"] ? 2 : 0);
        }
        const int prepared = mic_recording_prepare();
        const uint64_t initial = mic_recording_rendered_frames();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            const uint64_t warmed = mic_recording_rendered_frames();
            const PlaybackState* state = playback_get_state_ptr();
            const int started = prepared == 0 ? playback_start(state->bpm, 0) : -1;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                const uint64_t rendered = mic_recording_rendered_frames();
                const PlaybackState* state = playback_get_state_ptr();
                NSDictionary* report = @{
                    @"timestamp": @([[NSDate date] timeIntervalSince1970]),
                    @"prepareResult": @(prepared), @"startResult": @(started),
                    @"warmupFrames": @(warmed - initial), @"playbackFrames": @(rendered - warmed),
                    @"inputFrames": @(mic_recording_input_frames()), @"inputTimestampFlags": @(s_input_timestamp_flags.load()),
                    @"inputDiscontinuities": @(s_session_input_gaps.load()),
                    @"ioBufferMs": @(1000 * s_io_duration),
                    @"inputSampleRate": @(s_rate),
                    @"audioSessionMode": [AVAudioSession sharedInstance].mode,
                    @"route": [AVAudioSession sharedInstance].currentRoute.description,
                    @"availableInputs": [AVAudioSession sharedInstance].availableInputs.description ?: @"none",
                    @"routeAttempt": s_route_attempt ?: @{},
                    @"requestedInput": @(s_mic_state.input_choice.load()),
                    @"requestedOutput": @(s_output_choice.load()),
                    @"hardwareRate": @([AVAudioSession sharedInstance].sampleRate),
                    @"hapticsDuringRecording": @([AVAudioSession sharedInstance].allowHapticsAndSystemSoundsDuringRecording),
                    @"recordBackingDb": @(s_mic_state.backing_choice.load()),
                    @"engineRunning": @(s_engine.running), @"playing": @(state->is_playing),
                    @"step": @(state->current_step), @"micState": @(mic_recording_state()),
                    @"error": [NSString stringWithUTF8String:mic_recording_error()]
                };
                NSData* json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
                NSString* directory = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
                [json writeToFile:[directory stringByAppendingPathComponent:@"mic_recording_output_check.json"] atomically:YES];
                playback_stop();
                mic_recording_shutdown();
            });
        });
    });
    return 0;
}

static void neural_check_poll(int polls, bool published) {
    const int state = mic_recording_state();
    if (state == 4 && !published) {
        const int result = mic_recording_publish(0, 0, 0, s_path, "mic-neural-self-test");
        if (result != 0) fail("Neural check could not publish its test sample.");
        published = result == 0;
    }
    if (state == 7 || state == 8 || polls >= 150) {
        NSString* directory = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSDictionary* report = @{
            @"revision": @"mic-neural-11", @"timestamp": @([[NSDate date] timeIntervalSince1970]),
            @"model": @(s_take_model),
            @"inputChoice": @(s_configured_input_choice),
            @"inputSource": [AVAudioSession sharedInstance].currentRoute.inputs.firstObject.selectedDataSource.dataSourceName ?: @"default",
            @"polarPattern": [AVAudioSession sharedInstance].currentRoute.inputs.firstObject.selectedDataSource.selectedPolarPattern ?: @"default",
            @"state": @(state), @"published": @(state == 7 && table_get_cell(0, 0)->sample_slot == 0),
            @"transportContinuedAfterLoop": @(playback_get_mic_state().is_playing),
            @"cleanFrames": @(s_clean_frames), @"processingSeconds": @(s_processing_seconds),
            @"cleanSampleRate": @(s_clean_rate),
            @"calibrationCompleted": @(s_calibration_end.load() != 0),
            @"calibrationFullVoiceLoop": @(s_calibration_full_loop.load()),
            @"calibrationCorrelation": @(s_calibration_diagnostics.correlation),
            @"calibrationActive": @(s_calibration_diagnostics.active),
            @"calibrationComparisonExported": @(s_comparison_exported),
            @"calibrationShift48k": @(s_calibration_diagnostics.shift),
            @"inputDiscontinuities": @(s_input_gaps.load()), @"referenceDiscontinuities": @(s_reference_gaps.load()),
            @"appleVoiceProcessing": @(s_engine.inputNode.voiceProcessingEnabled),
            @"audioSessionMode": [AVAudioSession sharedInstance].mode,
            @"mixerOutputVolume": @(s_engine.mainMixerNode.outputVolume),
            @"error": [NSString stringWithUTF8String:mic_recording_error()]
        };
        NSData* data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        [data writeToFile:[directory stringByAppendingPathComponent:@"mic_neural_check.json"] atomically:YES];
        playback_stop(); mic_recording_shutdown();
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        neural_check_poll(polls + 1, published);
    });
}

int mic_recording_run_neural_check(void) {
    // Development launch only, from the projects screen. Never replace an
    // initialized user project. The in-memory test disappears on relaunch.
    if (sunvox_wrapper_is_initialized()) return -1;
    dispatch_async(dispatch_get_main_queue(), ^{
        table_init(); sample_bank_init(); playback_init();
        playback_set_mode(0);
        playback_set_region(0, 16);
        if ([[NSProcessInfo processInfo].environment[@"HP_MIC_INPUT_CHECK"] isEqualToString:@"front"])
            mic_recording_set_input(1);
        NSDictionary<NSString*, NSNumber*>* choices = @{@"enhanced": @0, @"echo-only": @1,
            @"dtln": @2, @"vocals": @3, @"cascade": @4, @"filter": @5,
            @"filter-vocals": @6, @"calibration": @7, @"nkf": @8, @"nkf-vocals": @9};
        NSString* requested = [NSProcessInfo processInfo].environment[@"HP_MIC_MODEL_CHECK"] ?: @"";
        NSNumber* choice = choices[requested];
        if (choice && mic_recording_set_model(choice.intValue) != 0) {
            fail("Requested diagnostic mode is not included in this build profile.");
            neural_check_poll(0, false);
            return;
        }
        if (s_mic_state.model_choice.load() == 7) {
            // Opt-in empty-project check: nonzero repeatable backing exercises
            // digital alignment and template subtraction, not only the zero path.
            MicAudioBuffer tone(9600);
            for (uint32_t i = 0; i < tone.size(); ++i)
                tone[i] = .06f * expf(-6.f * i / tone.size()) *
                    (sinf(2 * M_PI * 233 * i / 48000) + .4f * sinf(2 * M_PI * 617 * i / 48000));
            NSString* caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
            NSString* backing = [caches stringByAppendingPathComponent:@"mic_calibration_check_backing.wav"];
            if (!write_wav(backing.fileSystemRepresentation, tone.data(), (uint32_t)tone.size(), 48000, true) ||
                sample_bank_load(1, backing.fileSystemRepresentation) != 0) {
                fail("Calibration check could not load its backing sample."); return;
            }
            for (int step = 0; step < 16; step += 4) table_set_cell(step, 1, 1, 1, 1, 0, 0);
        }
        const int prepared = mic_recording_prepare();
        NSString* directory = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString* path = [directory stringByAppendingPathComponent:@"mic_neural_check_take.wav"];
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        if (prepared == 0) mic_recording_start(path.fileSystemRepresentation);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (mic_recording_state() == 2) playback_start(120, 0);
            NSString* stop_check = [NSProcessInfo processInfo].environment[@"HP_MIC_CALIBRATION_STOP_CHECK"];
            if (s_take_model == 7 && [stop_check isEqualToString:@"quiet"]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    mic_recording_stop(); playback_stop();
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                        NSDictionary* report = @{@"revision": @"mic-neural-11", @"state": @(mic_recording_state()),
                            @"calibrationCompleted": @(s_calibration_end.load() != 0),
                            @"fileExists": @([[NSFileManager defaultManager] fileExistsAtPath:path]),
                            @"timestamp": @([[NSDate date] timeIntervalSince1970])};
                        NSData* data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
                        [data writeToFile:[directory stringByAppendingPathComponent:@"mic_calibration_cancel_check.json"] atomically:YES];
                        mic_recording_shutdown();
                    });
                });
            } else {
                if (s_take_model == 7 && [stop_check isEqualToString:@"voice"])
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                        mic_recording_stop(); playback_stop();
                    });
                neural_check_poll(0, false);
            }
        });
    });
    return 0;
}
