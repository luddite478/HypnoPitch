#pragma once
#include "mic_subtracks.h"
#include <cstring>
#include <cstdlib>

// Derived WAVs have unique resource IDs but share their take's visual identity.
// FNV-1a is only a color lineage key; it never identifies audio/cache resources.
inline uint64_t mic_take_color_identity(const char* id, const char* path) {
    const char* marker = strstr(id, "_take_");
    if (strncmp(id, "project_mic_edit_", 17) == 0 && marker && strlen(marker + 6) == 16) {
        bool hex = true;
        for (const char* p = marker + 6; *p; ++p)
            hex &= (*p >= '0' && *p <= '9') || (*p >= 'a' && *p <= 'f');
        if (hex) return strtoull(marker + 6, nullptr, 16);
    }
    uint64_t hash = UINT64_C(14695981039346656037);
    const unsigned char* text = (const unsigned char*)(id[0] ? id : path);
    for (; *text; ++text) { hash ^= *text; hash *= UINT64_C(1099511628211); }
    return hash;
}

// Read just the RIFF format header; timeline cuts use the asset's source clock,
// including imported recordings at rates other than the mobile capture's 48 kHz.
inline uint32_t mic_resize_sample_rate(const char* path) {
    FILE* file = fopen(path, "rb");
    if (!file) return 0;
    char header[12]; uint32_t rate = 0;
    if (fread(header, 1, 12, file) == 12 &&
        memcmp(header, "RIFF", 4) == 0 && memcmp(header + 8, "WAVE", 4) == 0) {
        char tag[4]; uint32_t size = 0;
        while (fread(tag, 1, 4, file) == 4 && fread(&size, 4, 1, file) == 1) {
            if (memcmp(tag, "fmt ", 4) == 0 && size >= 16) {
                uint16_t pcm = 0, channels = 0;
                if (fread(&pcm, 2, 1, file) == 1 && fread(&channels, 2, 1, file) == 1 &&
                    fread(&rate, 4, 1, file) == 1 && pcm == 1 && channels == 1) break;
                rate = 0; break;
            }
            if (fseeko(file, (off_t)size + (size & 1u), SEEK_CUR) != 0) break;
        }
    }
    fclose(file);
    return rate;
}

// Repartition a chronological tape without resampling. base_duration records
// the logical length of a short final part, so joining/splitting never turns
// resize padding into new recorded time. Intentional punch-in silence remains.
inline bool mic_reflow_parts(const std::vector<MicSubtrackPass>& input,
        const std::vector<MicSubtrackPass>& windows,
        std::vector<MicSubtrackPass>& output) {
    if (input.empty() || windows.empty()) return false;
    std::vector<MicSubtrackSpan> tape;
    uint64_t length = 0;
    for (const auto& p : input) {
        // Older row trims retain hidden source spans beyond duration. The
        // logical tape includes those tails; padding beyond base is excluded.
        const uint64_t n = p.base_duration;
        if (!n || n > UINT32_MAX - length) return false;
        for (const auto& s : p.spans) {
            if (s.destination >= n) continue;
            tape.push_back({s.source, length + s.destination,
                std::min(s.length, n - s.destination)});
        }
        length += n;
    }
    output.clear();
    uint64_t cursor = 0;
    size_t window = 0;
    while (cursor < length) {
        const auto& w = windows[std::min(window, windows.size() - 1)];
        if (!w.duration || !w.steps || w.duration > UINT32_MAX) return false;
        MicSubtrackPass p = w;
        // Beyond Song end keep extra parts on its final section in the map.
        // The transport's repeat count excludes them from Song playback.
        p.repeat = output.empty() || output.back().section != w.section
            ? 0 : output.back().repeat + 1;
        p.spans.clear();
        p.base_duration = std::min(w.duration, length - cursor);
        p.base_steps = std::max<uint32_t>(1,
            (p.base_duration * w.steps + w.duration - 1) / w.duration);
        for (const auto& s : tape) {
            const uint64_t from = std::max(cursor, s.destination);
            const uint64_t to = std::min(cursor + p.base_duration,
                s.destination + s.length);
            if (to > from) p.spans.push_back({s.source + from - s.destination,
                from - cursor, to - from});
        }
        cursor += p.base_duration;
        output.push_back(std::move(p));
        ++window;
    }
    return !output.empty();
}

