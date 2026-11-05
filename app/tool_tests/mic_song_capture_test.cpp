#include "../native/mic_song_capture.h"
#include "../native/mic_recording_timing.h"
#include <cassert>
#include <cmath>
#include <thread>

int main() {
    MicSongTimeline song;
    song.reset(2); song.start(1000000);
    assert(song.advance(2, 1048000)); // repeat: same sample
    assert(song.advance(2, 1096000));
    assert(song.count == 1);
    assert(song.advance(3, 1144000));
    assert(song.advance(4, 1216000)); // a different section length
    assert(song.count == 3);
    assert(song.sections[0].section == 2 && song.sections[1].section == 3);
    assert(!song.advance(5, 1215999)); // nonmonotonic markers rejected

    // Split the SAME continuous stream, even when boundaries land mid-callback.
    // Every wanted frame belongs to exactly one section: no gaps or duplicates.
    const uint64_t end = 1250321; // early Stop in the last section
    for (uint32_t block : {32u, 128u, 480u, 1024u, 4096u}) {
        uint64_t total = 0;
        for (uint32_t part = 0; part < song.count; ++part) {
            uint64_t captured = 0;
            const uint64_t begin = song.sections[part].start;
            const uint64_t finish = part + 1 < song.count ? song.sections[part + 1].start : end;
            for (uint64_t host = 999000; host < end + block; host += block) {
                const auto range = mic_frame_range(host, block, 1, begin, finish);
                captured += range.end - range.begin;
            }
            assert(captured == finish - begin);
            total += captured;
        }
        assert(total == end - song.sections[0].start);
    }
    for (int loop = 0; loop < 8; ++loop) {
        assert(mic_cell_should_trigger(true, true, loop) == (loop == 0));
        assert(mic_cell_should_trigger(true, false, loop));
        assert(mic_cell_should_trigger(false, true, loop));
    }
    // Sample end and next sample start meet at zero, including held/nonzero audio.
    for (uint32_t frames : {2400u, 48000u, 144000u}) {
        assert(mic_edge_gain(frames - 1, frames, 48000) == mic_edge_gain(0, frames, 48000));
        assert(mic_edge_gain(frames - 2, frames, 48000) < .0001f);
        assert(mic_edge_gain(1, frames, 48000) < .0001f);
    }

    // Wraparound and backpressure must preserve exact sample order/stride.
    MicAudioSpool spool;
    spool.reset(8);
    FILE* file = tmpfile(); assert(file);
    float stereo[32];
    for (int i = 0; i < 16; ++i) { stereo[i * 2] = (float)i; stereo[i * 2 + 1] = -1; }
    assert(spool.append(stereo, 6, 2));
    assert(!spool.append(stereo + 12, 3, 2)); // overflow does not overwrite
    assert(spool.flush(file));
    assert(spool.append(stereo + 12, 7, 2));
    assert(spool.flush(file));
    assert(spool.append(stereo + 26, 3, 2));
    assert(spool.flush(file));
    rewind(file);
    for (int i = 0; i < 16; ++i) { float sample; assert(fread(&sample, sizeof(float), 1, file) == 1); assert(sample == i); }
    fclose(file);

    // Concurrent input + disk drain, with thousands of wraparounds.
    spool.reset(1024);
    file = tmpfile(); assert(file);
    constexpr int count = 200000;
    std::atomic<bool> finished{false};
    std::thread writer([&] {
        for (int i = 0; i < count; ++i) {
            const float value = (float)i;
            while (!spool.append(&value, 1, 1)) std::this_thread::yield();
        }
        finished.store(true, std::memory_order_release);
    });
    while (!finished.load(std::memory_order_acquire)) assert(spool.flush(file));
    writer.join(); assert(spool.flush(file)); rewind(file);
    for (int i = 0; i < count; ++i) { float sample; assert(fread(&sample, sizeof(float), 1, file) == 1); assert(sample == i); }
    fclose(file);
    puts("Song capture: continuous sections, repeats, fades and concurrent spooling passed");
}
