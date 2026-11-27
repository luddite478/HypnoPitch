#include "ios_mic_recording.h"
#include "mic_recording_timing.h"
#include "mic_recording_overwrite.h"
#include "mic_song_capture.h"
#include "mic_neural_audio.h"
#include "android_mic_dtln.h"
#include "android_mic_nkf.h"
#include "android_mic_vocals.h"
#include "third_party/localvqe_aec/LocalVQEAECFrontend.h"
#include "sample_bank.h"
#include "sunvox_wrapper.h"
#include "table.h"
#include "playback.h"
#include "native_state_guard.h"
#include "mic_recording_publication.h"
#include "mic_recording_overdub.h"
#include "mic_audio_buffer.h"
#include "mic_subtracks.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <climits>
#include <cstdio>
#include <cstring>
#include <memory>
#include <pthread.h>
#include <unistd.h>
#include <vector>

static_assert(offsetof(MicRecordingNativeState, take_start_step) == 40 &&
              offsetof(MicRecordingNativeState, recording_column) == 44 &&
              offsetof(MicRecordingNativeState, take_path) == 72 &&
              offsetof(MicRecordingNativeState, error) == 80,
              "Dart microphone prefix changed");

namespace {
constexpr uint32_t kRate = 48000;
constexpr int kRawModel = 10;
constexpr int kDtlnModel = 2;
constexpr int kFilterModel = 5;
constexpr int kNkfVocalsModel = 9;
constexpr uint32_t kAvailableModels = (1u << kRawModel) | (1u << kDtlnModel) |
    (1u << kNkfVocalsModel);
MicRecordingNativeState state{};
std::once_flag state_views_once;
std::atomic<bool> worker_running{false};
pthread_t worker{};
std::atomic<uint64_t> rendered{0}, received{0}, render_start{0};
std::atomic<uint64_t> take_start{0}, take_stop{0}, recorded{0};
std::atomic<uint32_t> generation{0};
std::atomic<uint32_t> ready_generation{0}, cancelled_generation{UINT32_MAX};
// Counts the complete render/capture callback, including SunVox marker hooks.
// Cancellation cannot acknowledge Ready while that callback still uses a take.
std::atomic<uint32_t> audio_callbacks{0};
uint32_t prepared_generation = 0; // Worker -> audio callback, handed off by phase 6.
std::atomic<int> section_index{0};
std::atomic<bool> song{false}, loop{false};
std::atomic<bool> subtracks{false};
std::atomic<uint32_t> pass_repeat{0};
MicLoopTape loop_tape;
MicSongTimeline timeline;
MicAudioSpool spool, reference_spool;
MicSubtrackBoundarySpool pass_spool;
FILE *song_file = nullptr, *reference_file = nullptr, *pass_file = nullptr;
char song_file_path[1100]{}, reference_file_path[1100]{}, pass_file_path[1100]{};
char model_directory[1024]{};
int take_model = kRawModel;
char path[1024]{};
char published_path[1024]{};
char source_path[SAMPLE_MAX_PATH]{};
int subtrack_pass_count = 0, subtrack_period_frames = 0, subtrack_total_frames = 0;
char asset_path[SAMPLE_MAX_PATH]{};
char sample_id[SAMPLE_MAX_ID]{};
char error_text[256]{};
int slot = -1, step = -1, column = -1;
int first_section = -1;
int original_rows = 0;
Cell original_cell{};
Cell original_column[MAX_SEQUENCER_STEPS]{};
bool erase_rows[MAX_SEQUENCER_STEPS]{};
MicOverwriteCoverage<MAX_SEQUENCER_STEPS> coverage;
MicPreparedPublication publication;
std::vector<MicPreparedPublication> song_publications;
std::vector<MicSubtrackSongSection> song_layout;
MicOverdub overdub;
std::atomic<bool> ready_requested{false};
std::atomic<const char*> callback_error{nullptr};
std::atomic<bool> route_fault{false};
const char* const kRouteError = "Phone microphone or speaker route changed. Prepare MIC again.";

void fail_route(int phase) {
    callback_error.store(kRouteError, std::memory_order_release);
    state.capture_phase.compare_exchange_strong(phase, 8, std::memory_order_release);
}

void fail(const char* reason) {
    if (reason != error_text) snprintf(error_text, sizeof(error_text), "%s", reason);
    state.capture_phase.store(8, std::memory_order_release);
}

// A delayed callback/worker result must never overwrite cancellation or shutdown.
void fail_in_phase(int phase, const char* reason) {
    if (phase == 2 || phase == 6) {
        if (state.capture_phase.load(std::memory_order_acquire) != phase) return;
        callback_error.store(reason, std::memory_order_release);
        state.capture_phase.compare_exchange_strong(phase, 8, std::memory_order_release);
        return;
    }
    if (reason != error_text) snprintf(error_text, sizeof(error_text), "%s", reason);
    state.capture_phase.compare_exchange_strong(phase, 8, std::memory_order_release);
}

void publish_prefix() {
    state.version.fetch_add(1, std::memory_order_acq_rel);
    state.phase = state.capture_phase.load(std::memory_order_acquire);
    state.level = state.input_level.load(std::memory_order_relaxed);
    const uint64_t start = take_start.load(std::memory_order_acquire);
    const uint64_t end = take_stop.load(std::memory_order_acquire);
    const uint64_t now = end ? end : rendered.load(std::memory_order_acquire);
    state.seconds = start && now > start ? (float)(now - start) / kRate : 0.f;
    state.progress = state.processing_progress.load();
    state.model = state.model_choice.load();
    state.loop_mode = state.loop_mode_choice.load();
    state.input = 0;
    state.backing_db = 0;
    state.calibrating = 0;
    const uint32_t index = section_index.load();
    state.take_section = state.phase >= 3 && state.phase <= 7 && song.load() && index < timeline.count
        ? timeline.sections[index].section : -1;
    state.take_start_step = state.saved_step.load();
    state.recording_column = state.target_column.load();
    state.rendered_frames = rendered.load();
    state.input_frames = received.load();
    state.available_models = kAvailableModels;
    state.generation = (state.phase == 0 || state.phase == 1)
        ? ready_generation.load(std::memory_order_acquire) : generation.load();
    if (state.phase == 4 || state.phase == 7)
        snprintf(state.path_view, sizeof(state.path_view), "%s", published_path);
    if (state.phase == 8)
        snprintf(state.error_view, sizeof(state.error_view), "%s", mic_recording_error());
    else state.error_view[0] = 0;
    state.version.fetch_add(1, std::memory_order_release);
}

// Called on the recording worker. The versioned FFI prefix remains single-writer
// while Flutter can observe model progress before the whole take finishes.
void publish_processing_progress(int percent) {
    state.processing_progress.store(percent, std::memory_order_relaxed);
    publish_prefix();
}

void publish_nkf_progress(int percent) {
    publish_processing_progress(std::max(0, std::min(20, percent / 5)));
}

void publish_vocals_progress(int percent) {
    publish_processing_progress(std::max(20, std::min(100, 20 + percent * 4 / 5)));
}

bool write_wav(const char* destination, const float* samples, uint32_t frames, uint32_t rate, bool fade, float output_gain = 1.f) {
    // RIFF's data size is 32-bit; reject an unrepresentable file rather than
    // wrapping its header. This is a file-format bound, not a take timer.
    if (frames > (UINT32_MAX - 36u) / 2u) return false;
    FILE* file = fopen(destination, "wb");
    if (!file) return false;
    const uint32_t size = 36 + frames * 2, format_size = 16, byte_rate = rate * 2;
    const uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    bool ok = true;
    auto put = [&](const void* p, size_t n) { ok &= fwrite(p, 1, n, file) == n; };
    put("RIFF", 4); put(&size, 4); put("WAVEfmt ", 8); put(&format_size, 4);
    put(&pcm, 2); put(&channels, 2); put(&rate, 4); put(&byte_rate, 4);
    put(&align, 2); put(&bits, 2); put("data", 4);
    const uint32_t bytes = frames * 2;
    put(&bytes, 4);
    int16_t block[1024];
    for (uint32_t base = 0; base < frames; base += 1024) {
        const uint32_t n = std::min<uint32_t>(1024, frames - base);
        for (uint32_t i = 0; i < n; ++i) {
            const uint32_t at = base + i;
            const float gain = fade ? mic_edge_gain(at, frames, rate) : 1.f;
            const float value = std::max(-1.f, std::min(1.f, samples[at] * gain * output_gain));
            block[i] = (int16_t)lrintf(value * 32767.f);
        }
        put(block, n * sizeof(int16_t));
    }
    return fclose(file) == 0 && ok;
}

bool filter_process(const MicAudioBuffer& mic, const MicAudioBuffer& reference,
                    MicAudioBuffer& output, uint32_t token) {
    char weights_path[1200];
    snprintf(weights_path, sizeof(weights_path), "%s/localvqe14_frontend.f32", model_directory);
    FILE* file = fopen(weights_path, "rb");
    if (!file) { snprintf(error_text, sizeof(error_text), "Adaptive-filter weights are missing."); return false; }
    MicAudioBuffer weights(2742 + 512);
    const bool read = fread(weights.data(), sizeof(float), weights.size(), file) == weights.size() && fgetc(file) == EOF;
    fclose(file);
    if (!read) { snprintf(error_text, sizeof(error_text), "Adaptive-filter weights are invalid."); return false; }
    for (float value : weights)
        if (!std::isfinite(value)) { snprintf(error_text, sizeof(error_text), "Adaptive-filter weights are nonfinite."); return false; }
    std::unique_ptr<localvqe_aec_daf, decltype(&localvqe_aec_daf_destroy)> frontend(
        localvqe_aec_daf_create(weights.data(), 2742), localvqe_aec_daf_destroy);
    if (!frontend) { snprintf(error_text, sizeof(error_text), "Adaptive filter could not initialize."); return false; }
    localvqe_aec_daf_set_prealignment(frontend.get(), true);
    if (!localvqe_aec_daf_prime_delay(frontend.get(), mic.data(), reference.data(), mic.size())) {
        snprintf(error_text, sizeof(error_text), "Adaptive-filter alignment failed."); return false;
    }
    output.resize(mic.size());
    int last_progress = -1;
    for (size_t base = 0; base < mic.size(); base += 256) {
        if (generation.load() != token) return false;
        float m[256]{}, r[256]{}, residual[256]{}, estimate[256]{};
        const size_t count = std::min<size_t>(256, mic.size() - base);
        std::copy_n(mic.data() + base, count, m);
        std::copy_n(reference.data() + base, count, r);
        if (!localvqe_aec_daf_process(frontend.get(), m, r, 256, residual, estimate)) {
            snprintf(error_text, sizeof(error_text), "Adaptive-filter processing failed."); return false;
        }
        for (size_t i = 0; i < count; ++i) {
            if (!std::isfinite(residual[i])) { snprintf(error_text, sizeof(error_text), "Adaptive filter returned nonfinite audio."); return false; }
            output[base + i] = residual[i];
        }
        const int percent = (int)(100 * (base + count) / mic.size());
        if (percent != last_progress) {
            publish_processing_progress(percent);
            last_progress = percent;
        }
    }
    return true;
}

bool read_song_range(FILE* file, uint64_t offset, MicAudioBuffer& output) {
    return file && fflush(file) == 0 &&
        fseeko(file, (off_t)(offset * sizeof(float)), SEEK_SET) == 0 &&
        fread(output.data(), sizeof(float), output.size(), file) == output.size() &&
        fseeko(file, 0, SEEK_END) == 0;
}

bool load_recording_section() {
    const uint32_t index = section_index.load();
    const uint32_t token = generation.load(std::memory_order_acquire);
    uint64_t first = take_start.load(), last = take_stop.load();
    if (song.load() && !subtracks.load()) {
        if (index >= timeline.count || !song_file || !reference_file ||
            !spool.flush(song_file) || !reference_spool.flush(reference_file)) return false;
        first = timeline.sections[index].start;
        if (index + 1 < timeline.count) last = timeline.sections[index + 1].start;
    } else if (loop.load()) {
        const MicLoopWindow window = mic_loop_capture_window(loop_tape, last,
            overdub.enabled || subtracks.load());
        if (!window.end) return false;
        first = window.start;
    }
    if (last <= first || last - first < kRate / 20 || last - first > UINT32_MAX)
        return false;
    MicAudioBuffer cleaned((size_t)(last - first));
    MicAudioBuffer reference_audio(cleaned.size());
    if (!spool.flush(song_file) || !reference_spool.flush(reference_file)) return false;
    const uint64_t offset = first - take_start.load();
    if (!read_song_range(song_file, offset, cleaned) ||
        !read_song_range(reference_file, offset, reference_audio)) return false;
    uint32_t output_rate = kRate;
    state.processing_progress.store(0);
    if (take_model == kDtlnModel || take_model == kFilterModel || take_model == kNkfVocalsModel) {
        const auto mic16 = mic_neural_downsample<MicAudioAllocator<float>>(cleaned.data(), (uint32_t)cleaned.size());
        const auto reference16 = mic_neural_downsample<MicAudioAllocator<float>>(reference_audio.data(), (uint32_t)reference_audio.size());
        MicAudioBuffer result(mic16.size());
        bool ok = false;
        if (take_model == kDtlnModel)
            ok = android_mic_dtln_process(mic16.data(), reference16.data(), (uint32_t)mic16.size(),
                result.data(), model_directory, &generation, token, publish_processing_progress,
                error_text, sizeof(error_text));
        else if (take_model == kFilterModel)
            ok = filter_process(mic16, reference16, result, token);
        else {
            ok = android_mic_nkf_process(mic16.data(), reference16.data(),
                (uint32_t)mic16.size(), result.data(), model_directory, &generation,
                token, publish_nkf_progress, error_text, sizeof(error_text));
            if (ok) {
                auto nkf44 = mic_neural_resample<MicAudioAllocator<float>>(result.data(), (uint32_t)result.size(),
                    16000, 44100);
                result.clear();
                MicAudioBuffer vocals(nkf44.size());
                publish_processing_progress(-1);
                ok = android_mic_vocals_process(nkf44.data(), (uint32_t)nkf44.size(),
                    vocals.data(), model_directory, &generation, token,
                    publish_vocals_progress, error_text, sizeof(error_text));
                if (ok) {
                    result.swap(vocals);
                    output_rate = 44100;
                }
            }
        }
        if (!ok) return false;
        cleaned.swap(result);
        if (take_model != kNkfVocalsModel) output_rate = 16000;
    }
    if (loop.load() && !overdub.enabled && !subtracks.load()) {
        const MicLoopWindow window = loop_tape.saved(last);
        if (!window.end || window.start != first) return false;
        if (window.full) {
            MicAudioBuffer rotated(cleaned.size());
            const uint32_t shift = (uint32_t)llround((double)window.rotation * output_rate / kRate) % cleaned.size();
            for (size_t i = 0; i < cleaned.size(); ++i)
                rotated[i] = cleaned[(i + shift) % cleaned.size()];
            const uint32_t seam = (uint32_t)((cleaned.size() - shift) % cleaned.size());
            const uint32_t fade = std::min<uint32_t>(output_rate / 200, cleaned.size() / 8);
            const MicAudioBuffer before = rotated;
            for (uint32_t i = 0; i < fade; ++i) {
                const uint32_t at = (seam + rotated.size() - fade + i) % rotated.size();
                const uint32_t after = (seam + i) % rotated.size();
                const float mix = (float)(.5 - .5 * cos(M_PI * (i + 1) / (fade + 1)));
                rotated[at] = before[at] * (1.f - mix) + before[after] * mix;
            }
            for (uint32_t i = 0; i < fade; ++i) {
                const size_t at = rotated.size() - fade + i;
                const float mix = (float)(.5 - .5 * cos(M_PI * (i + 1) / (fade + 1)));
                rotated[at] = rotated[at] * (1.f - mix) + rotated[i] * mix;
            }
            cleaned.swap(rotated);
        }
    }
    if (song.load() && !subtracks.load()) {
        char base[1024];
        snprintf(base, sizeof(base), "%s", path);
        char* dot = strrchr(base, '.');
        if (dot) *dot = 0;
        snprintf(published_path, sizeof(published_path), "%s_section_%d.wav", base, timeline.sections[index].section);
        state.saved_step.store(table_get_section_start_step(timeline.sections[index].section));
        if (index == 0 && state.first_step.load() >= 0) state.saved_step.store(state.first_step.load());
    } else {
        snprintf(published_path, sizeof(published_path), "%s", path);
    }
    const float output_gain = take_model == kRawModel ? 1.f
        : mic_neural_voice_level(cleaned.data(), (uint32_t)cleaned.size(), output_rate).gain;
    // A full tape's splice does not smooth a one-shot Sampler end/retrigger.
    // Keep the existing 5 ms playback edges, also when no model is selected.
    if (subtracks.load()) {
        const auto subtrack_error = [](const char* message) {
            snprintf(error_text, sizeof(error_text), "%s", message);
            return false;
        };
        std::vector<MicSubtrackBoundary> markers;
        std::vector<MicSubtrackPass> passes;
        MicAudioBuffer arranged;
        const int take_section = first_section;
        const int section_start = table_get_section_start_step(take_section);
        const int section_steps = table_get_section_step_count(take_section);
        const uint64_t period48 = (uint64_t)llround(section_steps * 60.0 * kRate /
            (playback_get_mic_state().bpm * 4.0));
        const uint64_t fallback = index == 0 && state.first_step.load() >= section_start && section_steps > 0
            ? (uint64_t)(state.first_step.load() - section_start) * period48 / section_steps : 0;
        const uint32_t initial_repeat = song.load() && index == 0 ? pass_repeat.load() : 0;
        if (strlen(published_path) + 12 >= sizeof(source_path) ||
            !pass_spool.flush(pass_file) ||
            !mic_subtrack_read_boundaries(pass_file, markers)) return subtrack_error("Could not read the Sub-tracks loop markers.");
        if (!mic_subtrack_plan_from_clock(first, last, kRate, output_rate, cleaned.size(),
                take_section, initial_repeat,
                period48, fallback, markers, passes) ||
            passes.empty()) return subtrack_error("Could not align Sub-tracks with the recorded loop boundaries.");
        if (initial_repeat) {
            std::vector<MicSubtrackPass> prefix;
            prefix.reserve(initial_repeat + passes.size());
            for (uint32_t repeat = 0; repeat < initial_repeat; ++repeat)
                prefix.push_back({take_section, repeat, passes.front().duration, {}});
            prefix.insert(prefix.end(), passes.begin(), passes.end());
            passes.swap(prefix);
        }
        for (auto& pass : passes) {
            const int steps = table_get_section_step_count(pass.section);
            if (steps <= 0) return subtrack_error("The recorded section is no longer available.");
            pass.steps = (uint32_t)steps;
            pass.base_steps = (uint32_t)steps;
        }
        if (song.load() && !mic_subtrack_song_layout(passes, song_layout)) return subtrack_error("Could not arrange the recorded Sub-tracks sections.");
        if (!mic_subtrack_render_all(cleaned.data(), cleaned.size(), passes, arranged) ||
            passes.size() > INT_MAX || passes.front().duration > INT_MAX || arranged.size() > INT_MAX) return subtrack_error("Could not assemble the recorded Sub-tracks audio.");
        subtrack_pass_count = (int)passes.size();
        subtrack_period_frames = (int)passes.front().duration;
        subtrack_total_frames = (int)arranged.size();
        snprintf(source_path, sizeof(source_path), "%s.source.wav", published_path);
        if (!write_wav(source_path, cleaned.data(), (uint32_t)cleaned.size(), output_rate,
                       false, output_gain) ||
            !write_wav(published_path, arranged.data(), (uint32_t)arranged.size(), output_rate,
                       !song.load(), output_gain) ||
            !mic_subtrack_write_wav_map(published_path, passes))
            return subtrack_error("Could not save the Sub-tracks recording. Check available storage.");
        state.saved_step.store(section_start);
    } else if (overdub.enabled) {
        MicAudioBuffer mixed;
        const int start = table_get_section_start_step(first_section);
        const int steps = table_get_section_step_count(first_section);
        if (!overdub.mix(original_column, start, steps, state.saved_step.load(),
                (double)loop_tape.period / kRate, cleaned.data(), (uint32_t)cleaned.size(),
                output_rate, output_gain, mixed, generation, token) ||
            !mic_write_overdub(published_path, mixed, generation, token)) return false;
        state.saved_step.store(start);
    } else if (!write_wav(published_path, cleaned.data(), (uint32_t)cleaned.size(), output_rate,
                   true, output_gain)) return false;
    const int section = song.load() && !subtracks.load()
        ? timeline.sections[index].section : first_section;
    std::fill_n(erase_rows, MAX_SEQUENCER_STEPS, false);
    if (section >= 0 && column >= 0 && !subtracks.load()) {
        const int start = table_get_section_start_step(section);
        const int steps = table_get_section_step_count(section);
        const double step_seconds = 60.0 / (playback_get_mic_state().bpm * 4.0);
        for (int row = start; row < start + steps && row < original_rows; ++row) {
            const Cell& old = original_column[row];
            if (old.sample_slot < 0) continue;
            const Sample* sample = sample_bank_get_sample(old.sample_slot);
            const double pitch = old.settings.pitch > 0 ? old.settings.pitch : sample && sample->settings.pitch > 0 ? sample->settings.pitch : 1;
            const double duration = sample_bank_get_duration_seconds(old.sample_slot);
            const int extent = (int)std::min<double>(steps, std::max(1.0, std::ceil(duration / (step_seconds * pitch))));
            erase_rows[row] = coverage.overlaps(row, start, steps, extent, !song.load());
        }
    }
    if (subtracks.load()) {
        if (song.load()) {
            for (const auto& part : song_layout) {
                const int start = table_get_section_start_step(part.section);
                const int steps = table_get_section_step_count(part.section);
                for (int row = start; row < start + steps; ++row) erase_rows[row] = true;
            }
        } else {
            const int start = table_get_section_start_step(section);
            const int steps = table_get_section_step_count(section);
            for (int row = start; row < start + steps; ++row) erase_rows[row] = true;
        }
    } else if (overdub.enabled) {
        const int start = table_get_section_start_step(first_section);
        const int steps = table_get_section_step_count(first_section);
        for (int row = start; row < start + steps; ++row) erase_rows[row] = true;
    }
    return true;
}

bool prepare_song_publications() {
    if (song_layout.empty()) return false;
    std::vector<MicPreparedPublication> next;
    next.reserve(song_layout.size());
    for (const auto& part : song_layout) {
        const int anchor = table_get_section_start_step(part.section);
        if (anchor < 0 || part.start_frame > INT_MAX || part.pass_count > INT_MAX ||
            part.frame_count > INT_MAX) return false;
        bool section_erase[MAX_SEQUENCER_STEPS]{};
        const int section_end = anchor + table_get_section_step_count(part.section);
        if (section_end > original_rows) return false;
        for (int row = anchor; row < section_end; ++row) section_erase[row] = true;
        MicPreparedPublication prepared;
        if (!mic_prepare_publication(prepared, slot, anchor, column,
                asset_path, sample_id, original_column[anchor], original_column,
                section_erase, original_rows, true)) return false;
        prepared.sample.mic_mode = 2;
        prepared.sample.mic_pass_count = subtrack_pass_count;
        prepared.sample.mic_period_frames = subtrack_period_frames;
        prepared.sample.mic_total_frames = subtrack_total_frames;
        snprintf(prepared.sample.mic_source_path, SAMPLE_MAX_PATH, "%s", source_path);
        if (!mic_prepare_subtrack_anchor(prepared, (int)part.start_frame,
                (int)part.pass_count, (int)part.frame_count)) return false;
        next.push_back(std::move(prepared));
    }
    song_publications = std::move(next);
    return true;
}

void commit(bool at_loop_boundary = false) {
    if ((overdub.enabled || subtracks.load()) && playback_get_mic_state().is_playing &&
        !song.load() && !at_loop_boundary) return;
    if (state.capture_phase.load() != 6 ||
        prepared_generation != generation.load(std::memory_order_acquire)) return;
    if (route_fault.load(std::memory_order_acquire)) { fail_route(6); return; }
    const int result = song.load() && subtracks.load()
        ? mic_commit_song_publication(song_publications, generation, prepared_generation)
        : mic_commit_publication(publication, generation, prepared_generation);
    if (result == 0) return;
    if (result > 0) {
        if (subtracks.load()) {
            if (song.load()) {
                for (const auto& part : song_layout)
                    sunvox_wrapper_reset_subtrack_playback(part.section, column);
            } else sunvox_wrapper_reset_subtrack_playback(publication.section, publication.column);
        }
        int expected = 6;
        state.capture_phase.compare_exchange_strong(expected, 7, std::memory_order_release);
    } else fail_in_phase(6, "Recording destination changed. Original cells are intact.");
}

void close_song_file();

void* worker_main(void*) {
    while (worker_running.load(std::memory_order_acquire)) {
        const int phase = state.capture_phase.load();
        if (route_fault.load(std::memory_order_acquire) &&
            ((phase >= 2 && phase <= 6) ||
             (phase == 1 && cancelled_generation.load() != generation.load()))) {
            fail_route(phase);
            publish_prefix();
            usleep(5000);
            continue;
        }
        if (phase == 2 && song_file && reference_file &&
            (!spool.flush(song_file) || !reference_spool.flush(reference_file) ||
             (subtracks.load() && !pass_spool.flush(pass_file))))
            fail_in_phase(2, "Storage could not keep up with microphone recording.");
        if (phase == 3) {
            publish_prefix();
            const uint32_t token = generation.load();
            bool ok = false;
            try {
                MicAudioScratchScope scratch(path);
                ok = load_recording_section();
            } catch (const std::bad_alloc&) {
                snprintf(error_text, sizeof(error_text), "Not enough storage or memory to process this take.");
            }
            if (token == generation.load()) {
                if (ok) {
                    int expected = 3;
                    state.capture_phase.compare_exchange_strong(expected, 4, std::memory_order_release);
                } else fail_in_phase(3, error_text[0] ? error_text : "Could not prepare a microphone sample. Check available storage.");
            }
        } else if (phase == 5) {
            const uint32_t token = generation.load(std::memory_order_acquire);
            int result = sunvox_wrapper_load_unused_sample(slot, asset_path);
            if (result == 0 && subtracks.load())
                result = sunvox_wrapper_configure_mic_sample_loop(slot, subtrack_total_frames,
                    !playback_get_mic_state().song_mode);
            if (token == generation.load(std::memory_order_acquire)) {
                if (result == 0) result = sample_bank_prepare_mic_decoder(slot, asset_path);
                if (result == 0 && song.load() && subtracks.load()) {
                    if (!prepare_song_publications()) result = -1;
                } else if (result == 0 && !mic_prepare_publication(publication, slot, step, column,
                    asset_path, sample_id, original_cell, original_column, erase_rows,
                    original_rows, song.load())) result = -1;
                if (result == 0 && !(song.load() && subtracks.load())) {
                    publication.sample.mic_mode = subtracks.load() ? 2 : overdub.enabled ? 1 : 0;
                    publication.sample.mic_pass_count = subtracks.load() ? subtrack_pass_count : 1;
                    publication.sample.mic_period_frames = subtracks.load() ? subtrack_period_frames : 0;
                    publication.sample.mic_total_frames = subtracks.load() ? subtrack_total_frames : 0;
                    if (subtracks.load())
                        snprintf(publication.sample.mic_source_path, SAMPLE_MAX_PATH, "%s", source_path);
                }
                if (result == 0 && subtracks.load() && !song.load() &&
                    !mic_prepare_subtrack_anchor(publication, 0,
                        subtrack_pass_count, subtrack_total_frames)) result = -1;
                if (result == 0 && !song.load()) overdub.attach(publication);
                if (result == 0) {
                    prepared_generation = token;
                    int expected = 5;
                    state.capture_phase.compare_exchange_strong(expected, 6, std::memory_order_release);
                } else fail_in_phase(5, "Could not load the recorded WAV. Original cells are intact.");
            }
        } else if (phase == 9 && audio_callbacks.load() == 0) {
            close_song_file();
            int expected = 9;
            ready_generation.store(generation.load(), std::memory_order_release);
            state.capture_phase.compare_exchange_strong(expected, 1);
        } else if (phase == 7 && ready_requested.load() && audio_callbacks.load() == 0) {
            close_song_file();
            int expected = 7;
            ready_generation.store(generation.load(), std::memory_order_release);
            state.capture_phase.compare_exchange_strong(expected, 1);
        }
        publish_prefix();
        usleep(5000);
    }
    return nullptr;
}

void close_song_file() {
    if (song_file) { fclose(song_file); song_file = nullptr; }
    if (reference_file) { fclose(reference_file); reference_file = nullptr; }
    if (pass_file) { fclose(pass_file); pass_file = nullptr; }
    if (song_file_path[0]) { unlink(song_file_path); song_file_path[0] = 0; }
    if (reference_file_path[0]) { unlink(reference_file_path); reference_file_path[0] = 0; }
    if (pass_file_path[0]) { unlink(pass_file_path); pass_file_path[0] = 0; }
    subtracks.store(false);
}
} // namespace

extern "C" {
void mic_recording_report_route_error(void) { route_fault.store(true, std::memory_order_release); }

int mic_recording_prepare(void) {
    if (worker_running.load() && state.capture_phase.load() == 1 && !route_fault.load()) return 0;
    mic_recording_shutdown();
    route_fault.store(false);
    cancelled_generation.store(UINT32_MAX);
    callback_error.store(nullptr);
    error_text[0] = 0;
    mic_recording_get_state_ptr();
    state.available_models = kAvailableModels;
    if (playback_set_mic_duplex(1) != 0) {
        playback_set_mic_duplex(0);
        fail("Could not open Android microphone and speaker together.");
        publish_prefix();
        return -1;
    }
    state.capture_phase.store(1);
    worker_running.store(true);
    if (pthread_create(&worker, nullptr, worker_main, nullptr) != 0) {
        worker_running.store(false);
        playback_set_mic_duplex(0);
        fail("Could not start microphone worker.");
        publish_prefix();
        return -1;
    }
    return 0;
}

const MicRecordingNativeState* mic_recording_get_state_ptr(void) {
    std::call_once(state_views_once, [] {
        state.take_path = state.path_view;
        state.error = state.error_view;
    });
    return &state;
}

void mic_recording_shutdown(void) {
    generation.fetch_add(1);
    state.capture_phase.store(0, std::memory_order_release);
    // Error recovery can arrive without the ordinary cancel/Ready handoff.
    // Drain capture before closing spool resources or reusing take buffers.
    playback_set_mic_duplex(0);
    if (worker_running.exchange(false)) pthread_join(worker, nullptr);
    close_song_file();
    ready_generation.store(generation.load(), std::memory_order_release);
    publish_prefix();
}

uint32_t mic_recording_begin_shutdown(void) {
    const uint32_t token = mic_recording_cancel();
    // Releasing hardware must not wait for an in-flight model invocation.
    // Cancellation keeps the worker's project buffers alive until Ready.
    playback_set_mic_duplex(0);
    return token;
}

static int start_take(const char* destination, bool in_song, int section, bool in_loop) {
    NativeStateLock state_lock(native_state_mutex());
    if (route_fault.load(std::memory_order_acquire)) {
        if (state.capture_phase.load() == 1) fail_route(1);
        return -1;
    }
    if (state.capture_phase.load() != 1 || !destination || strlen(destination) >= sizeof(path) ||
        state.target_column.load() < 0 || (in_song && (!playback_get_mic_state().song_mode || section < 0))) return -1;
    close_song_file();
    snprintf(path, sizeof(path), "%s", destination);
    published_path[0] = 0;
    source_path[0] = 0;
    subtrack_pass_count = subtrack_period_frames = subtrack_total_frames = 0;
    song_layout.clear();
    song_publications.clear();
    error_text[0] = 0;
    callback_error.store(nullptr);
    ready_requested.store(false);
    song.store(in_song); loop.store(in_loop);
    subtracks.store(in_song || (in_loop && state.loop_mode_choice.load() == 2));
    pass_repeat.store(in_song && playback_get_mic_state().is_playing
        ? (uint32_t)std::max(0, playback_get_state_ptr()->current_section_loop) : 0);
    take_model = state.model_choice.load();
    first_section = in_song ? section : playback_get_mic_state().current_section;
    column = state.target_column.load();
    const int start = table_get_section_start_step(first_section);
    const int steps = table_get_section_step_count(first_section);
    const int first = playback_get_mic_state().is_playing
        ? std::max(start, std::min(playback_get_state_ptr()->current_step, start + steps - 1)) : -1;
    state.first_step.store(first);
    state.saved_step.store(first);
    loop_tape.reset(first < 0, (uint64_t)llround(steps * 60.0 * kRate / (playback_get_mic_state().bpm * 4.0)));
    timeline.reset(first_section);
    coverage.reset();
    original_rows = std::min(table_get_max_steps(), MAX_SEQUENCER_STEPS);
    for (int row = 0; row < original_rows; ++row) {
        const Cell* cell = table_get_cell(row, column);
        if (cell) original_column[row] = *cell;
    }
    if (!overdub.capture(in_loop && state.loop_mode_choice.load() == 1, original_column, original_rows)) return -1;
    {
        snprintf(song_file_path, sizeof(song_file_path), "%s.mic.f32", destination);
        snprintf(reference_file_path, sizeof(reference_file_path), "%s.reference.f32", destination);
        if (subtracks.load())
            snprintf(pass_file_path, sizeof(pass_file_path), "%s.passes.bin", destination);
        song_file = fopen(song_file_path, "w+b");
        reference_file = fopen(reference_file_path, "w+b");
        if (subtracks.load()) pass_file = fopen(pass_file_path, "w+b");
        if (!song_file || !reference_file || (subtracks.load() && !pass_file)) {
            close_song_file(); return -1;
        }
        spool.reset(kRate * 2);
        reference_spool.reset(kRate * 2);
        if (subtracks.load()) pass_spool.reset(4096);
    }
    section_index.store(0);
    recorded.store(0);
    take_start.store(playback_get_mic_state().is_playing ? rendered.load() : 0);
    if (take_start.load()) {
        timeline.start(take_start.load());
        loop_tape.start(take_start.load());
    }
    take_stop.store(0);
    state.input_level.store(0);
    state.processing_progress.store(0);
    generation.fetch_add(1);
    state.capture_phase.store(2, std::memory_order_release);
    return 0;
}
int mic_recording_start(const char* p) { return start_take(p, false, -1, false); }
int mic_recording_start_loop(const char* p) { return start_take(p, false, -1, true); }
int mic_recording_start_song(const char* p, int section) { return start_take(p, true, section, false); }
int mic_recording_set_target_column(int col) {
    if (state.capture_phase.load() != 1 || col < 0 || col >= table_get_max_cols()) return -1;
    state.target_column.store(col);
    return 0;
}
void mic_recording_stop(void) {
    if (state.capture_phase.load() == 2) {
        uint64_t expected = 0;
        take_stop.compare_exchange_strong(expected, rendered.load(), std::memory_order_release);
    }
}
uint32_t mic_recording_cancel(void) {
    NativeStateLock state_lock(native_state_mutex());
    const uint32_t token = generation.fetch_add(1) + 1;
    cancelled_generation.store(token);
    if (worker_running.load() && state.capture_phase.load() != 0) {
        state.capture_phase.store(9);
    } else {
        state.capture_phase.store(0);
        ready_generation.store(token, std::memory_order_release);
        publish_prefix();
    }
    return token;
}
int mic_recording_state(void) { return state.capture_phase.load(); }
int mic_recording_calibrating(void) { return 0; }
float mic_recording_level(void) { return state.input_level.load(); }
float mic_recording_seconds(void) { return state.seconds; }
int mic_recording_processing_progress(void) { return state.processing_progress.load(); }
uint64_t mic_recording_rendered_frames(void) { return rendered.load(); }
uint64_t mic_recording_input_frames(void) { return received.load(); }
int mic_recording_set_backing_db(int db) { return db == 0 ? 0 : -1; }
int mic_recording_set_model(int model) {
    if (state.capture_phase.load() != 1 && state.capture_phase.load() != 0) return -1;
    if (model != kRawModel && model != kDtlnModel && model != kNkfVocalsModel) return -1;
    state.model_choice.store(model);
    return 0;
}
int mic_recording_set_loop_mode(int mode) {
    NativeStateLock state_lock(native_state_mutex());
    const int phase = state.capture_phase.load();
    if ((mode != 0 && mode != 1 && mode != 2) ||
        (phase != 0 && phase != 1 && phase != 2)) return -1;
    state.loop_mode_choice.store(mode);
    if (!worker_running.load()) publish_prefix();
    return 0;
}
int mic_recording_model_available(int model) {
    return model == kRawModel || model == kDtlnModel || model == kNkfVocalsModel;
}
int mic_recording_set_model_directory(const char* directory) {
    NativeStateLock state_lock(native_state_mutex());
    const int phase = state.capture_phase.load();
    if (!directory || strlen(directory) >= sizeof(model_directory) ||
        (phase != 0 && phase != 1 && phase != 8)) return -1;
    snprintf(model_directory, sizeof(model_directory), "%s", directory);
    return 0;
}
// Android routes use explicit AudioDeviceInfo IDs supplied by the platform.
int mic_recording_set_input(int input) { return input == 0 ? 0 : -1; }
int mic_recording_set_output(int output) { return output == 0 || output == 1 ? 0 : -1; }
int mic_recording_route_availability(void) { return 0; } // Platform channel discovery.
const char* mic_recording_error(void) {
    const char* reason = callback_error.load(std::memory_order_acquire);
    return reason ? reason : error_text;
}
int mic_recording_publish(int new_slot, int new_step, int new_col, const char* p, const char* id) {
    NativeStateLock state_lock(native_state_mutex());
    if (route_fault.load(std::memory_order_acquire)) return -1;
    if (state.capture_phase.load() != 4 || new_slot < 0 || new_slot >= MAX_SAMPLE_SLOTS - 1 ||
        !p || !id || strlen(p) >= sizeof(asset_path) || strlen(id) >= sizeof(sample_id) ||
        sample_bank_is_loaded(new_slot) || !table_get_cell(new_step, new_col)) return -1;
    for (int row = 0; row < table_get_max_steps(); ++row)
        for (int col = 0; col < table_get_max_cols(); ++col)
            if (table_get_cell(row, col)->sample_slot == new_slot) return -1;
    slot = new_slot; step = new_step; column = new_col;
    original_cell = *table_get_cell(step, column);
    snprintf(asset_path, sizeof(asset_path), "%s", p);
    snprintf(sample_id, sizeof(sample_id), "%s", id);
    state.capture_phase.store(5, std::memory_order_release);
    return 0;
}
int mic_recording_acknowledge(void) {
    NativeStateLock state_lock(native_state_mutex());
    if (state.capture_phase.load() != 7) return state.capture_phase.load();
    if (song.load() && !subtracks.load() && section_index.fetch_add(1) + 1 < timeline.count)
        state.capture_phase.store(3, std::memory_order_release);
    else {
        ready_requested.store(true, std::memory_order_release);
    }
    return state.capture_phase.load();
}
int mic_recording_run_output_check(void) { return -1; }
int mic_recording_run_neural_check(void) { return -1; }

void mic_recording_render_begin(uint32_t) {
    audio_callbacks.fetch_add(1);
    render_start.store(rendered.load(), std::memory_order_relaxed);
}
void mic_recording_render_end(void) { audio_callbacks.fetch_sub(1); }
void mic_recording_audio_callback(const float* input, float* reference, uint32_t frames) {
    const uint64_t base = render_start.load(std::memory_order_relaxed);
    rendered.store(base + frames, std::memory_order_release);
    if (input) {
        received.fetch_add(frames, std::memory_order_release);
        float peak = 0;
        for (uint32_t i = 0; i < frames; ++i) peak = std::max(peak, fabsf(input[i]));
        state.input_level.store(peak, std::memory_order_relaxed);
    }
    if (state.capture_phase.load() == 6) commit();
    if (state.capture_phase.load() != 2) return;
    if (!input || !reference) { fail_in_phase(2, "Microphone or speaker reference stopped. Prepare MIC again."); return; }
    // A mono canceller needs the same waveform from both phone speakers.
    // Averaging only the reference would leave the stereo acoustic sum unknown.
    for (uint32_t i = 0; i < frames; ++i) {
        const float mono = .5f * (reference[i * 2] + reference[i * 2 + 1]);
        reference[i * 2] = reference[i * 2 + 1] = mono;
    }
    uint64_t start = take_start.load(std::memory_order_acquire);
    if (!start) {
        const MicPlaybackState transport = playback_get_mic_state();
        const MicPlaybackState* playback = &transport;
        if (!playback->is_playing) return;
        // Stopped REC is armed before Play selects its section. Resolve the
        // Loop destination and period once here, matching the iOS start rule.
        if (!song.load() && state.first_step.load() < 0) {
            first_section = playback->current_section;
            const int first = table_get_section_start_step(first_section);
            const int steps = table_get_section_step_count(first_section);
            const int row = std::max(first, std::min(playback->current_step, first + steps - 1));
            state.first_step.store(row);
            state.saved_step.store(row);
            loop_tape.period = (uint64_t)llround(steps * 60.0 * kRate / (playback->bpm * 4.0));
            timeline.reset(first_section);
        }
        start = base;
        take_start.store(start, std::memory_order_release);
        timeline.start(start);
        loop_tape.start(start);
        if (state.saved_step.load() < 0)
            state.saved_step.store(table_get_section_start_step(first_section));
    }
    const uint64_t stop = take_stop.load(std::memory_order_acquire);
    const uint64_t begin = std::max(base, start);
    const uint64_t end = stop ? std::min(base + frames, stop) : base + frames;
    if (end > begin) {
        const uint32_t n = (uint32_t)(end - begin);
        const float* samples = input + (begin - base);
        const uint64_t current = recorded.load(std::memory_order_relaxed);
        if (!spool.append(samples, n, 1) ||
            !reference_spool.append(reference + (begin - base) * 2, n, 2)) {
            fail_in_phase(2, "Storage could not keep up with microphone recording."); return;
        }
        recorded.store(current + n, std::memory_order_release);
    }
    if (stop && base + frames >= stop) {
        int expected = 2;
        state.capture_phase.compare_exchange_strong(expected, 3, std::memory_order_release);
    }
}
int hypnopitch_mic_overwrite_column(void) {
    const int phase = state.capture_phase.load(std::memory_order_acquire);
    return !overdub.enabled && phase >= 2 && phase <= 6 ? state.target_column.load() : -1;
}
int mic_recording_suppress_cell(int row, int col, int) {
    if (col != hypnopitch_mic_overwrite_column()) return 0;
    if (state.capture_phase.load() == 2) coverage.touch(row);
    return 1;
}
void hypnopitch_mic_loop_boundary(int frame_offset) {
    if ((overdub.enabled || subtracks.load()) && state.capture_phase.load() == 6) { commit(true); return; }
    if (state.capture_phase.load() != 2 || song.load() || !take_start.load()) return;
    loop_tape.boundary(render_start.load() + frame_offset);
}
void hypnopitch_mic_pattern_boundary(int frame_offset, int pattern, int next_pattern) {
    if (state.capture_phase.load() != 2 || !song.load() || !take_start.load() || pattern == next_pattern) return;
    const uint64_t at = render_start.load() + frame_offset;
    if (next_pattern < 0) {
        uint64_t expected = 0;
        take_stop.compare_exchange_strong(expected, at, std::memory_order_release);
    } else {
        const int section = sunvox_wrapper_section_for_pattern(next_pattern);
        if (!timeline.advance(section, at)) fail_in_phase(2, "Song section changed during recording.");
    }
}
void hypnopitch_mic_pass_boundary(int frame_offset, int pattern, int next_pattern, int next_repeat) {
    sunvox_wrapper_note_pass_boundary(pattern, next_pattern, next_repeat);
    if (!subtracks.load(std::memory_order_acquire) || state.capture_phase.load() != 2 ||
        !take_start.load() || take_stop.load() || next_pattern < 0) return;
    const int next_section = sunvox_wrapper_section_for_pattern(next_pattern);
    if (next_section < 0) return;
    const uint32_t repeat = song.load() ? (uint32_t)std::max(0, next_repeat)
        : pass_repeat.fetch_add(1, std::memory_order_relaxed) + 1;
    const MicPlaybackState playback = playback_get_mic_state();
    const uint64_t period = (uint64_t)llround(table_get_section_step_count(next_section) *
        60.0 * kRate / (playback.bpm * 4.0));
    if (!pass_spool.append({render_start.load() + (uint64_t)frame_offset,
                            next_section, repeat, period}))
        fail_in_phase(2, "Storage could not keep up with microphone pass markers.");
}
} // extern C
