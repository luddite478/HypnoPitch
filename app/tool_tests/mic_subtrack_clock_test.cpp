#include "../native/mic_subtracks.h"
#include <cassert>
#include <cstdio>

int main() {
    // The interval between these markers was captured on the affected iPhone.
    // It is 7.999920 seconds, rather than exactly 8 seconds. A first marker
    // one cleaned sample late must not discard an otherwise complete take.
    constexpr uint64_t first_marker = 4453412871806ULL;
    constexpr uint64_t second_marker = 4453604869890ULL;
    constexpr uint64_t capture_start = first_marker - 192001500ULL;
    constexpr double ticks_per_second = 24000000.0;
    const std::vector<MicSubtrackBoundary> markers{
        {first_marker, 0, 1, 384000}, {second_marker, 0, 2, 384000}};
    for (uint32_t rate : {16000u, 44100u, 48000u}) {
        const uint64_t source_frames = (uint64_t)rate * 16 + rate / 4;
        const uint64_t capture_end = capture_start +
            (uint64_t)llround(source_frames * ticks_per_second / rate);
        std::vector<MicSubtrackPass> passes;
        assert(mic_subtrack_plan_from_clock(capture_start, capture_end,
            ticks_per_second, rate, source_frames, 0, 0, 384000, 0,
            markers, passes));
        assert(passes.size() == 3);
        assert(passes[0].spans[0].destination == 0);
        uint64_t covered = 0;
        for (const auto& pass : passes) {
            assert(pass.spans.size() == 1);
            assert(pass.spans[0].source == covered);
            covered += pass.spans[0].length;
        }
        assert(covered == source_frames);
        assert(passes.front().duration == passes.front().spans.front().length);
    }
    // A whole missing boundary is still rejected; this is clock jitter only.
    std::vector<MicSubtrackPass> invalid;
    assert(!mic_subtrack_plan_from_clock(0, 24000000ULL * 20,
        ticks_per_second, 16000, 16000 * 20, 0, 0, 384000, 0,
        {{24000000ULL * 16, 0, 1, 384000}}, invalid));
    puts("Sub-track clock regression passed");
}
