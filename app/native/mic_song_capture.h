#pragma once
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <vector>

// One producer (audio), one consumer (disk worker). Audio never waits on disk,
// allocates, or changes the input/output graph at a section boundary.
class MicAudioSpool {
    std::vector<float> samples;
    std::atomic<uint64_t> written{0}, read{0};
public:
    void reset(uint32_t capacity) {
        samples.assign(capacity, 0);
        written.store(0); read.store(0);
    }
    bool append(const float* source, uint32_t frames, uint32_t stride) {
        const uint64_t end = written.load(std::memory_order_relaxed);
        if (frames > samples.size() - (end - read.load(std::memory_order_acquire))) return false;
        for (uint32_t i = 0; i < frames; ++i)
            samples[(end + i) % samples.size()] = source[i * stride];
        written.store(end + frames, std::memory_order_release);
        return true;
    }
    bool flush(FILE* file) {
        uint64_t begin = read.load(std::memory_order_relaxed);
        const uint64_t end = written.load(std::memory_order_acquire);
        while (begin < end) {
            const size_t offset = begin % samples.size();
            const size_t count = std::min<uint64_t>(end - begin, samples.size() - offset);
            if (fwrite(samples.data() + offset, sizeof(float), count, file) != count) return false;
            begin += count;
            read.store(begin, std::memory_order_release);
        }
        return true;
    }
};

struct MicSongSection { int section; uint64_t start; };

// Only the output callback writes markers. Read them after both streams finish.
// Repeats stay in the same sample. A section transition adds a marker only.
struct MicSongTimeline {
    MicSongSection sections[64]{};
    uint32_t count = 0;
    void reset(int first_section) { sections[0] = {first_section, 0}; count = 1; }
    void start(uint64_t host) { sections[0].start = host; }
    bool advance(int next_section, uint64_t host) {
        if (next_section == sections[count - 1].section) return true;
        if (next_section < 0 || count >= 64 || host <= sections[count - 1].start) return false;
        sections[count++] = {next_section, host};
        return true;
    }
};

inline bool mic_cell_should_trigger(bool song_mode, bool play_once, int loop) {
    return !song_mode || !play_once || loop == 0;
}
