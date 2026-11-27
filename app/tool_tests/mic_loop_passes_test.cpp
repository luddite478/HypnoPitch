#include "../native/mic_recording_timing.h"
#include <cassert>
#include <cstdio>
#include <vector>

int main() {
    MicLoopTape loop;
    loop.reset(false, 100); loop.start(150);
    auto take = loop.saved(175);
    assert(take.start == 150 && take.end == 175 && !take.full && !take.rotation);
    loop.boundary(200); // A table wrap does not change the sample's anchor.
    take = loop.saved(225);
    assert(take.start == 150 && take.end == 225 && !take.full);
    take = loop.saved(250); // First complete turn around the original punch-in.
    assert(take.start == 150 && take.end == 250 && take.full && !take.rotation);
    take = loop.saved(275); // Replace touched positions and preserve the rest.
    assert(take.start == 175 && take.end == 275 && take.full && take.rotation == 75);
    loop.boundary(300); loop.boundary(400);
    take = loop.saved(350); // Rendered-ahead boundaries never include future audio.
    assert(take.start == 250 && take.end == 350 && take.full && !take.rotation);
    take = loop.saved(375);
    assert(take.start == 275 && take.end == 375 && take.rotation == 75);
    for (uint64_t boundary = 500; boundary < 1000000; boundary += 100) loop.boundary(boundary);
    take = loop.saved(1000025);
    assert(take.start == 999925 && take.end == 1000025 && take.rotation == 25);
    loop.reset(false, 101); loop.start(150); loop.boundary(200);
    assert(loop.period == 101); // Live first fragment is not a loop duration.
    loop.boundary(300); assert(loop.period == 100);
    assert(!loop.saved(149).start);
    loop.reset(true, 100); loop.start(200); loop.boundary(300);
    take = loop.saved(325);
    assert(take.start == 225 && take.end == 325 && take.rotation == 75);

    // Chronological [old2, old3, new0, new1] becomes [new0, new1, old2, old3].
    const float source[] = {99, 2, 3, 10, 11, 99};
    float rotated[4];
    assert(mic_cassette_rotate(rotated, source, 6, 1, 4, 2, 0));
    assert(rotated[0] == 10 && rotated[1] == 11 && rotated[2] == 2 && rotated[3] == 3);
    assert(!mic_cassette_rotate(rotated, source, 6, 4, 4, 2, 0));

    // A take anchored at row 15 of 16 stays anchored there after multiple
    // turns and a final partial overwrite. Every grid position gets its newest
    // captured frame, including the portion heard above the anchor after wrap.
    constexpr int step_frames = 10, rows = 16, anchor_row = 14;
    constexpr int elapsed = 370, period = rows * step_frames;
    loop.reset(false, period); loop.start(1);
    take = loop.saved(1 + elapsed);
    std::vector<float> chronological(period), aligned(period);
    for (int i = 0; i < period; ++i)
        chronological[i] = (float)(take.start - 1 + i);
    assert(mic_cassette_rotate(aligned.data(), chronological.data(), period,
        0, period, (uint32_t)take.rotation, 0));
    for (int offset = 0; offset < period; ++offset) {
        const int newest = offset + ((elapsed - 1 - offset) / period) * period;
        assert(aligned[offset] == newest);
        const int grid_row = (anchor_row + offset / step_frames) % rows;
        if (offset == 0) assert(grid_row == 14 && newest == 320);
        if (offset == 20) assert(grid_row == 0 && newest == 340);
    }

    // Smooth a discontinuous overwrite over 5 ms without shortening the tape
    // or changing samples outside the join. The join can cross file end/start.
    constexpr uint32_t frames = 2000, context = 200, rotation = 500, half = 120;
    std::vector<float> audio(frames + context * 2, .75f), smooth(frames);
    for (uint32_t i = context + frames / 2; i < audio.size(); ++i) audio[i] = -.75f;
    assert(mic_cassette_rotate(smooth.data(), audio.data(), (uint32_t)audio.size(),
                               context, frames, rotation, half * 2));
    const uint32_t seam = frames - rotation;
    assert(smooth[seam - half - 1] == -.75f && smooth[seam + half + 1] == .75f);
    for (uint32_t i = seam - half; i <= seam + half; ++i) {
        assert(std::abs(smooth[i]) <= .75f);
        assert(std::abs(smooth[i] - smooth[i - 1]) < .02f);
    }
    assert(smooth[0] == audio[context + rotation]);
    assert(mic_cassette_rotate(smooth.data(), audio.data(), (uint32_t)audio.size(),
                               context, frames, 0, half * 2));
    assert(std::abs(smooth.back() - smooth.front()) < .02f);
    assert(mic_cassette_rotate(rotated, source, 6, 1, 4, 2, 240)); // Tiny context.

    // Raw input and reference use independent indices in fixed-size rings.
    constexpr uint32_t capacity = 610;
    float ring[capacity];
    for (uint64_t i = 0; i < 5000; ++i) ring[i % capacity] = (float)i;
    std::vector<float> output(302);
    assert(mic_copy_rolling_window(ring, capacity, 5000, 4450, 302, output.data()));
    for (uint32_t i = 0; i < output.size(); ++i) assert(output[i] == 4450 + i);
    assert(!mic_copy_rolling_window(ring, capacity, 5000, 4300, 302, output.data()));
    assert(!mic_copy_rolling_window(ring, capacity, 5000, 4800, 302, output.data()));
    puts("Mic cassette: fixed anchor, progressive overwrite, smooth joins and bounded buffers passed");
}
