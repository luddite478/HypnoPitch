#include "../native/mic_recording_timing.h"
#include "../native/mic_recording_speaker.h"
#include <cassert>
#include <cstdio>

int main() {
    auto range = mic_frame_range(1000, 100, 1, 1050, 1080);
    assert(range.begin == 50 && range.end == 80);
    range = mic_frame_range(1000, 100, 1, 1100, 1200);
    assert(range.begin == 100 && range.end == 100);
    range = mic_frame_range(1200, 100, 1, 1050, 1080);
    assert(range.begin == 0 && range.end == 0);
    range = mic_frame_range(1000, 100, 1, 900, 0);
    assert(range.begin == 0 && range.end == 100);

    // The same capture interval must be independent of callback subdivision,
    // including a boundary falling inside a large callback and all later loops.
    for (uint32_t size : {32u, 128u, 480u, 1024u, 4096u}) {
        uint32_t captured = 0;
        for (uint32_t base = 0; base < 48000 * 3; base += size) {
            const uint32_t frames = std::min(size, 48000u * 3 - base);
            range = mic_frame_range(1000000 + base, frames, 1, 1000000 + 1234, 1000000 + 48000);
            captured += range.end - range.begin;
            if (base >= 48000) assert(range.begin == range.end);
        }
        assert(captured == 48000 - 1234);
    }
    // Different input rate and independent host/sample counters.
    range = mic_frame_range(9000000000ULL, 441, 1e9 / 44100, 9002500000ULL, 9007500000ULL);
    assert(range.begin == 111 && range.end == 331);

    // Callback scheduling jitter is irrelevant; sample timestamps must advance
    // by exactly the previous frame count, even with variable-sized buffers.
    MicInputContinuity continuity;
    assert(continuity.observe(72000, 480, true) == 0);
    assert(continuity.observe(72480, 960, true) == 0);
    assert(continuity.observe(73440, 128, true) == 0);
    assert(continuity.observe(74048, 480, true) == 480); // dropped buffer
    assert(continuity.observe(74048, 480, true) == -480); // duplicate buffer
    assert(continuity.observe(0, 480, false) == 0);
    assert(continuity.observe(200000, 480, true) == 0); // re-anchor
    assert(continuity.observe(200480.001, 480, true) == 0); // roundoff

    for (double rate : {44100., 48000.}) {
        for (uint32_t frames : {1u, 80u, 2400u, 48000u}) {
            assert(mic_edge_gain(0, frames, rate) == 0);
            assert(mic_edge_gain(frames - 1, frames, rate) == 0);
            for (uint32_t i = 0; i < frames; ++i) {
                const float gain = mic_edge_gain(i, frames, rate);
                assert(gain >= 0 && gain <= 1);
                assert(gain == mic_edge_gain(frames - 1 - i, frames, rate));
            }
            if (frames >= 2400) {
                assert(mic_edge_gain(frames / 2, frames, rate) == 1);
                assert(mic_edge_gain(1, frames, rate) < 0.0001f);
            }
        }
    }
    // The first backing frame is already quiet. The restore ramp must be
    // independent of callback subdivision and return exactly to normal gain.
    assert(mic_speaker_db_supported(-12) && mic_speaker_db_supported(0));
    assert(!mic_speaker_db_supported(6) && !mic_speaker_db_supported(-7));
    const float quiet = mic_speaker_gain_for_db(-12);
    assert(std::abs(quiet - 0.25118864f) < 0.000001f);
    for (uint32_t size : {32u, 480u, 960u, 1024u, 4096u}) {
        MicSpeakerEnvelope speaker;
        speaker.reset(quiet);
        assert(speaker.next() == quiet);
        for (int i = 0; i < 48000; ++i) assert(speaker.next() == quiet);
        float last = quiet;
        uint32_t frame = 0;
        while (frame < 4800) {
            speaker.set_target(1.f, 2400);
            for (uint32_t i = 0; i < size && frame < 4800; ++i, ++frame) {
                const float gain = speaker.next();
                assert(gain >= last && gain <= 1.f);
                assert(gain - last < 0.0004f);
                if (frame >= 2399) assert(gain == 1.f);
                last = gain;
            }
        }
        speaker.reset(mic_speaker_gain_for_db(0));
        assert(speaker.next() == 1.f); // explicit original-level comparison
    }
    puts("Mic timing, continuity, fades and speaker levels: all tests passed");
}
