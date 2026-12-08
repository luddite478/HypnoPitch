#include "../native/mic_recording_overdub.h"
#include <cassert>
#include <cstring>
#include <unistd.h>
static Sample old_sample{};
extern "C" Sample* sample_bank_get_sample(int slot) { return slot == 0 ? &old_sample : nullptr; }
static void source_wav(const char* path) {
    MicAudioBuffer audio(48000 * 2 * 2);
    for (size_t i = 0; i < audio.size() / 2; ++i) { audio[i * 2] = .2f; audio[i * 2 + 1] = .1f; }
    std::atomic<uint32_t> generation{1};
    assert(mic_write_overdub(path, audio, generation, 1));
}
int main() {
    const char* source = "/tmp/hypnopitch-overdub-source.wav";
    const char* destination = "/tmp/hypnopitch-overdub-mixed.wav";
    source_wav(source);
    old_sample.loaded = 1; old_sample.settings.volume = old_sample.settings.pitch = 1;
    snprintf(old_sample.file_path, sizeof(old_sample.file_path), "%s", source);
    Cell cells[16]{};
    for (auto& cell : cells) { cell.sample_slot = -1; cell.settings = {-1,-1,-1}; }
    cells[0].sample_slot = 0;
    MicOverdub overdub; assert(overdub.capture(true, cells, 16));
    std::atomic<uint32_t> generation{1};
    MicAudioBuffer voice(8000, .1f), mixed;
    assert(overdub.mix(cells, 0, 16, 4, 2, voice.data(), voice.size(), 16000, 1, mixed, generation, 1));
    assert(mixed.size() == 48000 * 2 * 2);
    auto at = [&](double seconds, int channel) { return mixed[(size_t)llround(seconds * 48000) * 2 + channel]; };
    assert(std::abs(at(.25, 0) - .2f) < .0001f && std::abs(at(.25, 1) - .1f) < .0001f);
    assert(std::abs(at(.75, 0) - .3f) < .0001f && std::abs(at(.75, 1) - .2f) < .0001f);
    assert(std::abs(at(1.25, 0) - .2f) < .0001f); // Uncovered old audio survives.
    assert(mic_write_overdub(destination, mixed, generation, 1));
    // The reported regression: sing one 16-step pass, leave REC on for two
    // silent passes. Earlier audio must survive; later voiced passes also add.
    MicLoopTape tape; tape.reset(true, 96000); tape.start(1);
    const auto overwrite = mic_loop_capture_window(tape, 288001, false);
    const auto all_passes = mic_loop_capture_window(tape, 288001, true);
    assert(overwrite.start == 192001 && all_passes.start == 1 && all_passes.end == 288001);
    MicAudioBuffer three_passes(16000 * 6, 0.f);
    std::fill_n(three_passes.begin(), 16000 * 2, .1f);
    MicAudioBuffer accumulated;
    assert(overdub.mix(cells, 0, 16, 0, 2, three_passes.data(), three_passes.size(), 16000, 1, accumulated, generation, 1));
    const size_t mid = 48000 / 2 * 2;
    assert(std::abs(accumulated[mid] - .3f) < .0002f);
    std::fill_n(three_passes.begin() + 16000 * 2, 16000 * 2, .15f);
    assert(overdub.mix(cells, 0, 16, 0, 2, three_passes.data(), three_passes.size(), 16000, 1, accumulated, generation, 1));
    assert(std::abs(accumulated[mid] - .45f) < .0002f);
    // Offset punch and partial final pass retain their position after wrapping.
    MicAudioBuffer partial_passes(16000 * 2 + 8000, 0.f);
    std::fill_n(partial_passes.begin() + 16000 * 2, 8000, .1f);
    assert(overdub.mix(cells, 0, 16, 4, 2, partial_passes.data(), partial_passes.size(), 16000, 1, accumulated, generation, 1));
    assert(std::abs(accumulated[36000 * 2] - .3f) < .0002f);
    assert(std::abs(accumulated[60000 * 2] - .2f) < .0002f);
    const auto original = old_sample;
    snprintf(old_sample.file_path, sizeof(old_sample.file_path), "%s", destination);
    assert(overdub.capture(true, cells, 16));
    assert(overdub.mix(cells, 0, 16, 4, 2, voice.data(), voice.size(), 16000, 1, mixed, generation, 1));
    assert(std::abs(at(.75, 0) - .4f) < .0002f && std::abs(at(.75, 1) - .3f) < .0002f);
    assert(std::abs(at(.25, 0) - .2f) < .0002f); // A second REC adds once.
    old_sample = original;
    assert(overdub.capture(true, cells, 16));
    cells[0].settings.volume = .5f; cells[0].settings.pan = 0;
    assert(overdub.mix(cells, 0, 16, 0, 2, voice.data(), voice.size(), 16000, 1, mixed, generation, 1));
    assert(std::abs(at(.25, 0) - (.2f * 63 / 127 + .1f)) < .0001f);
    assert(std::abs(at(.25, 1) - .1f) < .0001f);
    cells[0].settings = {-1,-1,-1};
    MicAudioBuffer ramp(48000 * 4 * 2);
    for (size_t i = 0; i < ramp.size() / 2; ++i) {
        ramp[i * 2] = (float)i / 48000 * .1f;
        ramp[i * 2 + 1] = ramp[i * 2] * .5f;
    }
    assert(mic_write_overdub(source, ramp, generation, 1));
    old_sample.offset_frames = 48000; cells[0].settings.pitch = 2; cells[0].settings.pan = 0;
    assert(overdub.capture(true, cells, 16));
    MicAudioBuffer silence(8000, 0.f);
    assert(overdub.mix(cells, 0, 16, 0, 2, silence.data(), silence.size(), 16000, 1, mixed, generation, 1));
    assert(std::abs(at(.25, 0) - .15f) < .0002f);
    assert(std::abs(at(.25, 1) - .075f) < .0002f); // Offset owns pan controller, matching live playback.
    assert(std::abs(at(1.25, 0) - .35f) < .0002f);
    assert(std::abs(at(1.75, 0)) < .0001f);
    generation.store(2);
    assert(!overdub.mix(cells, 0, 16, 0, 2, voice.data(), voice.size(), 16000, 1, mixed, generation, 1));
    assert(!mic_write_overdub(destination, mixed, generation, 1));
    assert(access(destination, F_OK) != 0);
    generation.store(1);
    snprintf(old_sample.file_path, sizeof(old_sample.file_path), "/no-such-overdub-source.wav");
    assert(overdub.capture(true, cells, 16));
    assert(!overdub.mix(cells, 0, 16, 0, 2, voice.data(), voice.size(), 16000, 1, mixed, generation, 1));
    assert(overdub.capture(false, cells, 16) && !overdub.enabled && overdub.sources.empty());
    unlink(source);
    puts("Overdub: stereo baseline, partial punch alignment, repeated REC addition, gain/pan, cancellation and missing-file safety passed");
}
