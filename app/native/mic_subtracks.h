#pragma once

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <limits>
#include <new>
#include <utility>
#include <vector>

// A pass is one visit to a section. Source spans refer to the one continuous
// processed take; destination spans include silence before/after a punch-in.
// All positions are frames at the processed take's sample rate.
struct MicSubtrackSpan {
    uint64_t source = 0;
    uint64_t destination = 0;
    uint64_t length = 0;
    MicSubtrackSpan() = default;
    MicSubtrackSpan(uint64_t source_, uint64_t destination_, uint64_t length_)
        : source(source_), destination(destination_), length(length_) {}
};

struct MicSubtrackPass {
    int section = -1;
    uint32_t repeat = 0;
    uint64_t duration = 0;
    std::vector<MicSubtrackSpan> spans;
    uint32_t steps = 0; // Section length when this playback map was rendered.
    uint64_t base_duration = 0; // Original length, including punch-in silence.
    uint32_t base_steps = 0; // Original step count; end trims remain reversible.
    MicSubtrackPass() = default;
    MicSubtrackPass(int section_, uint32_t repeat_, uint64_t duration_,
                    std::vector<MicSubtrackSpan> spans_)
        : section(section_), repeat(repeat_), duration(duration_),
          spans(std::move(spans_)), base_duration(duration_) {}
};

// Boundary starts the next pass. Exact callback frame positions are retained;
// Song's repeat is absolute within its section (zero based).
struct MicSubtrackBoundary {
    uint64_t frame = 0;
    int section = -1;
    uint32_t repeat = 0;
    uint64_t period = 0;
    MicSubtrackBoundary() = default;
    MicSubtrackBoundary(uint64_t frame_, int section_, uint32_t repeat_, uint64_t period_)
        : frame(frame_), section(section_), repeat(repeat_), period(period_) {}
};

struct MicSubtrackSongSection {
    int section = -1;
    uint64_t start_frame = 0;
    uint32_t pass_count = 0;
    uint64_t frame_count = 0;
    MicSubtrackSongSection() = default;
    MicSubtrackSongSection(int section_, uint64_t start_frame_,
                            uint32_t pass_count_, uint64_t frame_count_)
        : section(section_), start_frame(start_frame_),
          pass_count(pass_count_), frame_count(frame_count_) {}
};

// The arrangement is one playable timeline. Section anchors refer to exact
// offsets into that timeline; only the earliest anchor heard on a normal Song
// run starts the voice. A later anchor can start the same file when seeking.
inline bool mic_subtrack_song_layout(const std::vector<MicSubtrackPass>& passes,
        std::vector<MicSubtrackSongSection>& output) {
    if (passes.empty()) return false;
    std::vector<MicSubtrackSongSection> next;
    uint64_t position = 0;
    for (const auto& pass : passes) {
        if (pass.section < 0 || !pass.duration ||
            pass.duration > std::numeric_limits<uint64_t>::max() - position)
            return false;
        if (next.empty() || next.back().section != pass.section) {
            if (!next.empty() && pass.section <= next.back().section) return false;
            next.push_back({pass.section, position, 0, 0});
        }
        auto& section = next.back();
        if (pass.repeat != section.pass_count || section.pass_count == UINT32_MAX ||
            pass.duration > std::numeric_limits<uint64_t>::max() - section.frame_count)
            return false;
        ++section.pass_count;
        section.frame_count += pass.duration;
        position += pass.duration;
    }
    output = std::move(next);
    return true;
}

// Audio callback: one bounded, allocation-free append. The worker continuously
// drains to a file, so the take has no fixed pass-count limit.
class MicSubtrackBoundarySpool {
    std::vector<MicSubtrackBoundary> ring_;
    std::atomic<uint64_t> written_{0}, read_{0};
public:
    void reset(size_t capacity) {
        ring_.assign(capacity, {});
        written_.store(0, std::memory_order_relaxed);
        read_.store(0, std::memory_order_relaxed);
    }
    bool append(const MicSubtrackBoundary& boundary) {
        const uint64_t at = written_.load(std::memory_order_relaxed);
        if (ring_.empty() || at - read_.load(std::memory_order_acquire) >= ring_.size())
            return false;
        ring_[at % ring_.size()] = boundary;
        written_.store(at + 1, std::memory_order_release);
        return true;
    }
    bool flush(FILE* file) {
        if (!file) return false;
        uint64_t at = read_.load(std::memory_order_relaxed);
        const uint64_t end = written_.load(std::memory_order_acquire);
        while (at < end) {
            if (fwrite(&ring_[at % ring_.size()], sizeof(MicSubtrackBoundary), 1, file) != 1)
                return false;
            read_.store(++at, std::memory_order_release);
        }
        return true;
    }
};

inline bool mic_subtrack_plan(uint64_t capture_start, uint64_t capture_end,
                              int first_section, uint32_t first_repeat,
                              uint64_t first_period, uint64_t first_offset,
                              const std::vector<MicSubtrackBoundary>& boundaries,
                              std::vector<MicSubtrackPass>& output,
                              uint64_t tolerance = 2) {
    if (capture_end <= capture_start || first_section < 0 || !first_period ||
        first_offset >= first_period) return false;
    uint64_t at = capture_start;
    uint64_t offset = first_offset;
    int section = first_section;
    uint32_t repeat = first_repeat;
    uint64_t period = first_period;
    std::vector<MicSubtrackPass> next;
    next.reserve(boundaries.size() + 1);
    for (size_t i = 0; i <= boundaries.size(); ++i) {
        const uint64_t end = i < boundaries.size() ? boundaries[i].frame : capture_end;
        if (end <= at || end > capture_end || offset >= period) return false;
        const uint64_t captured = end - at;
        // Completed passes use actual boundary spacing. Rounding the same BPM
        // period repeatedly can otherwise drift a frame at every Song handoff.
        const uint64_t duration = i < boundaries.size() ? offset + captured
            : std::max(period, offset + captured);
        if (i < boundaries.size()) {
            if (duration > period + tolerance || duration + tolerance < period) return false;
        } else if (duration > period + tolerance) return false;
        next.push_back({section, repeat, duration,
                        {{at - capture_start, offset, end - at}}});
        if (i == boundaries.size()) break;
        const auto& marker = boundaries[i];
        if (marker.section < 0 || !marker.period) return false;
        at = end; offset = 0; section = marker.section;
        repeat = marker.repeat; period = marker.period;
    }
    output = std::move(next);
    return true;
}

inline int mic_subtrack_song_pass(const std::vector<MicSubtrackPass>& passes,
                                  int section, uint32_t repeat) {
    for (size_t i = 0; i < passes.size(); ++i)
        if (passes[i].section == section && passes[i].repeat == repeat)
            return static_cast<int>(i);
    return -1;
}

// Convert exact render-clock markers to the cleaned audio's frame clock. The
// first boundary fixes a live punch-in's offset more accurately than a row
// index; the row-derived fallback is used only when REC stops before a wrap.
inline bool mic_subtrack_plan_from_clock(uint64_t capture_start_host,
        uint64_t capture_end_host, double host_ticks_per_second,
        uint32_t output_rate, uint64_t source_frames,
        int first_section, uint32_t first_repeat,
        uint64_t first_period_48k, uint64_t fallback_offset_48k,
        const std::vector<MicSubtrackBoundary>& host_markers,
        std::vector<MicSubtrackPass>& output) {
    if (capture_end_host <= capture_start_host || host_ticks_per_second <= 0 ||
        !output_rate || !source_frames || !first_period_48k) return false;
    const auto convert = [=](uint64_t host) -> uint64_t {
        return (uint64_t)llround((host - capture_start_host) *
                                 (double)output_rate / host_ticks_per_second);
    };
    // The processed buffer is authoritative. Capture and render clocks can
    // round the final sample differently, especially after resampling.
    const uint64_t total = source_frames;
    const uint64_t period = (uint64_t)llround(first_period_48k *
                                             (double)output_rate / 48000.0);
    if (!period || !total) return false;
    std::vector<MicSubtrackBoundary> markers;
    markers.reserve(host_markers.size());
    for (const auto& marker : host_markers) {
        if (marker.frame <= capture_start_host || marker.frame >= capture_end_host)
            continue;
        const uint64_t at = convert(marker.frame);
        const uint64_t next_period = (uint64_t)llround(marker.period *
                                                     (double)output_rate / 48000.0);
        if (!at || !next_period) return false;
        if (at >= total) continue;
        markers.push_back({at, marker.section, marker.repeat, next_period});
    }
    const uint64_t fallback = (uint64_t)llround(fallback_offset_48k *
                                                (double)output_rate / 48000.0);
    // AVAudioTime's host clock is not exactly the nominal sample clock. Keep
    // the observed boundaries (and every captured frame), allowing up to 1 ms
    // of clock variation. A slightly late first boundary means zero punch-in
    // offset, not a whole-period offset, which would reject the entire take.
    const uint64_t tolerance = std::max<uint64_t>(2, output_rate / 1000);
    if (!markers.empty() && markers.front().frame > period &&
        markers.front().frame - period > tolerance) return false;
    const uint64_t first_offset = markers.empty() ? fallback :
        (markers.front().frame <= period ? period - markers.front().frame : 0);
    return mic_subtrack_plan(0, total, first_section, first_repeat, period,
                             first_offset, markers, output, tolerance);
}

// Non-destructive step edits. The same edit is applied to each pass; source
// positions never change, so Undo can restore discarded audio.
inline bool mic_subtrack_insert_silence(MicSubtrackPass& pass, uint64_t at,
                                        uint64_t frames) {
    if (at > pass.duration || frames > std::numeric_limits<uint64_t>::max() - pass.duration)
        return false;
    std::vector<MicSubtrackSpan> next;
    next.reserve(pass.spans.size() * 2);
    for (const auto& span : pass.spans) {
        if (span.destination > pass.duration ||
            span.length > pass.duration - span.destination ||
            span.source > std::numeric_limits<uint64_t>::max() - span.length)
            return false;
        if (span.destination + span.length <= at) next.push_back(span);
        else if (span.destination >= at) next.push_back({span.source, span.destination + frames, span.length});
        else {
            const uint64_t left = at - span.destination;
            next.push_back({span.source, span.destination, left});
            next.push_back({span.source + left, at + frames, span.length - left});
        }
    }
    pass.spans = std::move(next);
    pass.duration += frames;
    return true;
}

inline bool mic_subtrack_delete_time(MicSubtrackPass& pass, uint64_t at,
                                     uint64_t frames) {
    if (at > pass.duration || frames > pass.duration - at) return false;
    const uint64_t end = at + frames;
    std::vector<MicSubtrackSpan> next;
    next.reserve(pass.spans.size() * 2);
    for (const auto& span : pass.spans) {
        if (span.destination > pass.duration ||
            span.length > pass.duration - span.destination ||
            span.source > std::numeric_limits<uint64_t>::max() - span.length)
            return false;
        const uint64_t left_end = std::min(span.destination + span.length, at);
        if (left_end > span.destination)
            next.push_back({span.source, span.destination, left_end - span.destination});
        const uint64_t right_begin = std::max(span.destination, end);
        if (right_begin < span.destination + span.length)
            next.push_back({span.source + right_begin - span.destination,
                            right_begin - frames, span.destination + span.length - right_begin});
    }
    pass.spans = std::move(next);
    pass.duration -= frames;
    return true;
}

inline bool mic_subtrack_render(const float* source, uint64_t source_frames,
                                const MicSubtrackPass& pass, float* destination) {
    if (!destination || (source_frames && !source)) return false;
    for (const auto& span : pass.spans)
        if (span.source > source_frames || span.length > source_frames - span.source ||
            span.destination > UINT32_MAX || span.length > UINT32_MAX - span.destination)
            return false;
    std::fill_n(destination, pass.duration, 0.0f);
    for (const auto& span : pass.spans)
        if (span.destination < pass.duration)
            std::copy_n(source + span.source,
                std::min(span.length, pass.duration - span.destination),
                destination + span.destination);
    return true;
}

inline bool mic_subtrack_resize_section_end(std::vector<MicSubtrackPass>& passes,
        int section, uint32_t new_steps) {
    if (!new_steps) return false;
    bool found = false;
    for (auto& pass : passes) {
        if (pass.section != section) continue;
        if (!pass.base_steps || !pass.base_duration ||
            pass.base_duration > UINT32_MAX / new_steps) return false;
        const uint64_t duration = (pass.base_duration * new_steps +
                                   pass.base_steps / 2) / pass.base_steps;
        if (!duration || duration > UINT32_MAX) return false;
        pass.duration = duration;
        pass.steps = new_steps;
        found = true;
    }
    return found;
}

struct MicSubtrackSectionSelection {
    int section = -1; // New section index in Song order.
    uint64_t previous_start_frame = 0; // Anchor in the current playback WAV.
    uint32_t steps = 0;
    MicSubtrackSectionSelection() = default;
    MicSubtrackSectionSelection(int section_, uint64_t start_, uint32_t steps_)
        : section(section_), previous_start_frame(start_), steps(steps_) {}
};

// Select groups by their current file offsets, not their old section indices.
// This covers section deletion, reordering and copying (the same group may be
// selected twice). Source spans still point into the immutable source WAV.
inline bool mic_subtrack_resequence(const std::vector<MicSubtrackPass>& current,
        const std::vector<MicSubtrackSectionSelection>& sections,
        std::vector<MicSubtrackPass>& output) {
    if (current.empty() || sections.empty()) return false;
    struct Group { uint64_t start; size_t begin, end; };
    std::vector<Group> groups;
    uint64_t cursor = 0;
    for (size_t i = 0; i < current.size();) {
        const size_t begin = i;
        const int section = current[i].section;
        const uint64_t start = cursor;
        uint32_t repeat = 0;
        do {
            if (current[i].repeat != repeat++ ||
                current[i].duration > UINT32_MAX - cursor) return false;
            cursor += current[i].duration;
            ++i;
        } while (i < current.size() && current[i].section == section);
        groups.push_back({start, begin, i});
    }
    std::vector<MicSubtrackPass> next;
    int previous_section = -1;
    for (const auto& selected : sections) {
        if (selected.section <= previous_section || !selected.steps) return false;
        previous_section = selected.section;
        const Group* group = nullptr;
        for (const auto& candidate : groups)
            if (candidate.start == selected.previous_start_frame) {
                group = &candidate; break;
            }
        if (!group) return false;
        for (size_t i = group->begin; i < group->end; ++i) {
            MicSubtrackPass pass = current[i];
            pass.section = selected.section;
            if (!pass.base_steps || !pass.base_duration ||
                pass.base_duration > UINT32_MAX / selected.steps) return false;
            pass.duration = (pass.base_duration * selected.steps +
                             pass.base_steps / 2) / pass.base_steps;
            if (!pass.duration || pass.duration > UINT32_MAX) return false;
            pass.steps = selected.steps;
            next.push_back(std::move(pass));
        }
    }
    std::vector<MicSubtrackSongSection> layout;
    if (!mic_subtrack_song_layout(next, layout)) return false;
    output = std::move(next);
    return true;
}

// Store the edit map as an ordinary RIFF chunk in the rendered WAV. The
// sample-bank path already survives snapshots and Undo, so its map does too.
// All mobile targets use little-endian RIFF and uint32/uint64 integers.
inline bool mic_subtrack_write_wav_map(const char* path,
        const std::vector<MicSubtrackPass>& passes) {
    if (!path || passes.empty() || passes.size() > UINT32_MAX) return false;
    uint64_t payload = 8; // Version and pass count.
    for (const auto& pass : passes) {
        if (pass.section < 0 || !pass.duration || !pass.steps ||
            !pass.base_duration || !pass.base_steps ||
            pass.spans.size() > UINT32_MAX ||
            payload > UINT32_MAX - 36 ||
            pass.spans.size() > (UINT32_MAX - payload - 36) / 24)
            return false;
        payload += 36 + pass.spans.size() * 24;
    }
    FILE* file = fopen(path, "r+b");
    if (!file) return false;
    char riff[4], wave[4];
    uint32_t old_size = 0;
    bool ok = fread(riff, 1, 4, file) == 4 &&
        fread(&old_size, 4, 1, file) == 1 &&
        fread(wave, 1, 4, file) == 4 &&
        riff[0] == 'R' && riff[1] == 'I' && riff[2] == 'F' && riff[3] == 'F' &&
        wave[0] == 'W' && wave[1] == 'A' && wave[2] == 'V' && wave[3] == 'E' &&
        old_size <= UINT32_MAX - payload - 8 &&
        fseeko(file, 0, SEEK_END) == 0 &&
        (uint64_t)ftello(file) == (uint64_t)old_size + 8;
    auto put = [&](const void* value, size_t bytes) {
        ok = ok && fwrite(value, 1, bytes, file) == bytes;
    };
    if (ok) {
        const uint32_t size = (uint32_t)payload, version = 2;
        const uint32_t count = (uint32_t)passes.size();
        put("HPST", 4); put(&size, 4);
        put(&version, 4); put(&count, 4);
        for (const auto& pass : passes) {
            const int32_t section = pass.section;
            const uint32_t spans = (uint32_t)pass.spans.size();
            put(&section, 4); put(&pass.repeat, 4); put(&pass.duration, 8);
            put(&pass.steps, 4); put(&pass.base_duration, 8);
            put(&pass.base_steps, 4); put(&spans, 4);
            for (const auto& span : pass.spans) {
                put(&span.source, 8); put(&span.destination, 8); put(&span.length, 8);
            }
        }
        const uint32_t riff_size = old_size + 8 + size;
        ok = ok && fseeko(file, 4, SEEK_SET) == 0 &&
            fwrite(&riff_size, 4, 1, file) == 1;
    }
    return fclose(file) == 0 && ok;
}

inline bool mic_subtrack_read_wav_map(const char* path,
        std::vector<MicSubtrackPass>& output) {
    if (!path) return false;
    FILE* file = fopen(path, "rb");
    if (!file) return false;
    char riff[4], wave[4];
    uint32_t riff_size = 0;
    bool ok = fread(riff, 1, 4, file) == 4 &&
        fread(&riff_size, 4, 1, file) == 1 &&
        fread(wave, 1, 4, file) == 4 &&
        riff[0] == 'R' && riff[1] == 'I' && riff[2] == 'F' && riff[3] == 'F' &&
        wave[0] == 'W' && wave[1] == 'A' && wave[2] == 'V' && wave[3] == 'E';
    uint64_t at = 12;
    std::vector<MicSubtrackPass> next;
    while (ok && at + 8 <= (uint64_t)riff_size + 8) {
        char tag[4]; uint32_t size = 0;
        ok = fread(tag, 1, 4, file) == 4 && fread(&size, 4, 1, file) == 1;
        at += 8;
        if (!ok || size > (uint64_t)riff_size + 8 - at) { ok = false; break; }
        if (tag[0] == 'H' && tag[1] == 'P' && tag[2] == 'S' && tag[3] == 'T') {
            uint32_t version = 0, count = 0;
            ok = size >= 8 && fread(&version, 4, 1, file) == 1 &&
                fread(&count, 4, 1, file) == 1 && version == 2 &&
                count > 0 && count <= size / 36;
            uint64_t consumed = 8;
            for (uint32_t i = 0; ok && i < count; ++i) {
                int32_t section = -1; uint32_t repeat = 0, steps = 0, spans = 0;
                uint32_t base_steps = 0;
                uint64_t duration = 0, base_duration = 0;
                ok = consumed + 36 <= size &&
                    fread(&section, 4, 1, file) == 1 &&
                    fread(&repeat, 4, 1, file) == 1 &&
                    fread(&duration, 8, 1, file) == 1 &&
                    fread(&steps, 4, 1, file) == 1 &&
                    fread(&base_duration, 8, 1, file) == 1 &&
                    fread(&base_steps, 4, 1, file) == 1 &&
                    fread(&spans, 4, 1, file) == 1;
                consumed += 36;
                if (!ok || section < 0 || !duration || !steps ||
                    !base_duration || !base_steps ||
                    spans > (size - consumed) / 24) { ok = false; break; }
                MicSubtrackPass pass{section, repeat, duration, {}};
                pass.steps = steps;
                pass.base_duration = base_duration;
                pass.base_steps = base_steps;
                pass.spans.reserve(spans);
                for (uint32_t j = 0; ok && j < spans; ++j) {
                    MicSubtrackSpan span;
                    ok = fread(&span.source, 8, 1, file) == 1 &&
                        fread(&span.destination, 8, 1, file) == 1 &&
                        fread(&span.length, 8, 1, file) == 1 &&
                        span.destination <= base_duration &&
                        span.length <= base_duration - span.destination;
                    if (ok) pass.spans.push_back(span);
                }
                consumed += (uint64_t)spans * 24;
                if (ok) next.push_back(std::move(pass));
            }
            ok = ok && consumed == size;
            break;
        }
        const uint64_t skip = size + (size & 1u);
        ok = skip <= (uint64_t)riff_size + 8 - at &&
            fseeko(file, (off_t)skip, SEEK_CUR) == 0;
        at += skip;
    }
    fclose(file);
    if (!ok || next.empty()) return false;
    output = std::move(next);
    return true;
}

// Source assets written by the mic workers are mono PCM16 WAVs. Keep this
// reader deliberately narrow so a malformed/foreign file fails preparation.
inline bool mic_subtrack_read_source_wav(const char* path,
        std::vector<float>& output, uint32_t& rate) {
    if (!path) return false;
    FILE* file = fopen(path, "rb");
    if (!file) return false;
    char riff[4], wave[4]; uint32_t riff_size = 0;
    bool ok = fread(riff, 1, 4, file) == 4 &&
        fread(&riff_size, 4, 1, file) == 1 &&
        fread(wave, 1, 4, file) == 4 &&
        riff[0] == 'R' && riff[1] == 'I' && riff[2] == 'F' && riff[3] == 'F' &&
        wave[0] == 'W' && wave[1] == 'A' && wave[2] == 'V' && wave[3] == 'E';
    uint64_t at = 12;
    uint32_t sample_rate = 0;
    bool format_seen = false, data_seen = false;
    std::vector<float> next;
    while (ok && at + 8 <= (uint64_t)riff_size + 8) {
        char tag[4]; uint32_t size = 0;
        ok = fread(tag, 1, 4, file) == 4 && fread(&size, 4, 1, file) == 1;
        at += 8;
        if (!ok || size > (uint64_t)riff_size + 8 - at) { ok = false; break; }
        if (tag[0] == 'f' && tag[1] == 'm' && tag[2] == 't' && tag[3] == ' ') {
            uint16_t pcm = 0, channels = 0, align = 0, bits = 0;
            uint32_t bytes_per_second = 0;
            ok = !format_seen && size >= 16 &&
                fread(&pcm, 2, 1, file) == 1 &&
                fread(&channels, 2, 1, file) == 1 &&
                fread(&sample_rate, 4, 1, file) == 1 &&
                fread(&bytes_per_second, 4, 1, file) == 1 &&
                fread(&align, 2, 1, file) == 1 &&
                fread(&bits, 2, 1, file) == 1 &&
                pcm == 1 && channels == 1 && bits == 16 && align == 2 &&
                sample_rate > 0 && bytes_per_second == sample_rate * 2 &&
                fseeko(file, (off_t)(size - 16 + (size & 1u)), SEEK_CUR) == 0;
            format_seen = ok;
        } else if (tag[0] == 'd' && tag[1] == 'a' && tag[2] == 't' && tag[3] == 'a') {
            ok = format_seen && !data_seen && (size & 1u) == 0 &&
                size / 2 <= UINT32_MAX / sizeof(float);
            if (ok) {
                next.resize(size / 2);
                int16_t block[1024];
                for (size_t base = 0; ok && base < next.size(); base += 1024) {
                    const size_t n = std::min<size_t>(1024, next.size() - base);
                    ok = fread(block, sizeof(int16_t), n, file) == n;
                    for (size_t i = 0; ok && i < n; ++i)
                        next[base + i] = block[i] / 32768.f;
                }
                data_seen = ok;
            }
        } else {
            ok = fseeko(file, (off_t)(size + (size & 1u)), SEEK_CUR) == 0;
        }
        at += size + (size & 1u);
    }
    fclose(file);
    if (!ok || !format_seen || !data_seen || next.empty()) return false;
    output = std::move(next);
    rate = sample_rate;
    return true;
}

inline bool mic_subtrack_write_playback_wav(const char* path,
        const std::vector<float>& audio, uint32_t rate,
        const std::vector<MicSubtrackPass>& passes) {
    if (!path || !rate || audio.empty() || audio.size() > (UINT32_MAX - 36u) / 2u)
        return false;
    FILE* file = fopen(path, "wb");
    if (!file) return false;
    const uint32_t bytes = (uint32_t)audio.size() * 2;
    const uint32_t riff_size = 36 + bytes, format_size = 16, byte_rate = rate * 2;
    const uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    bool ok = true;
    auto put = [&](const void* data, size_t size) {
        ok = ok && fwrite(data, 1, size, file) == size;
    };
    put("RIFF", 4); put(&riff_size, 4); put("WAVEfmt ", 8);
    put(&format_size, 4); put(&pcm, 2); put(&channels, 2);
    put(&rate, 4); put(&byte_rate, 4); put(&align, 2); put(&bits, 2);
    put("data", 4); put(&bytes, 4);
    int16_t block[1024];
    for (size_t base = 0; ok && base < audio.size(); base += 1024) {
        const size_t n = std::min<size_t>(1024, audio.size() - base);
        for (size_t i = 0; i < n; ++i) {
            const float value = std::max(-1.f, std::min(1.f, audio[base + i]));
            block[i] = (int16_t)lrintf(value * 32767.f);
        }
        put(block, n * sizeof(int16_t));
    }
    ok = fclose(file) == 0 && ok;
    return ok && mic_subtrack_write_wav_map(path, passes);
}

inline void mic_subtrack_smooth_edited_joins(std::vector<float>& audio,
        const std::vector<MicSubtrackPass>& passes, uint32_t rate) {
    if (!rate || passes.size() < 2) return;
    const uint64_t fade = std::max<uint64_t>(1, rate / 400); // 2.5 ms each side.
    uint64_t boundary = 0;
    for (size_t i = 0; i + 1 < passes.size(); ++i) {
        const auto& left = passes[i];
        const auto& right = passes[i + 1];
        boundary += left.duration;
        if (boundary >= audio.size() || left.section == right.section) continue;
        bool left_full = false, right_full = false;
        uint64_t left_source_end = 0, right_source_start = 0;
        for (const auto& span : left.spans)
            if (span.destination <= left.duration &&
                span.length >= left.duration - span.destination) {
                left_full = true;
                left_source_end = span.source + left.duration - span.destination;
            }
        for (const auto& span : right.spans)
            if (span.destination == 0 && span.length) {
                right_full = true;
                right_source_start = span.source;
                break;
            }
        if (!left_full || !right_full || left_source_end == right_source_start)
            continue; // Keep the original continuous handoff sample-exact.
        const uint64_t n = std::min(fade, std::min(left.duration, right.duration));
        for (uint64_t j = 0; j < n; ++j) {
            audio[boundary - n + j] *= (float)(n - j - 1) / n;
            audio[boundary + j] *= (float)(j + 1) / n;
        }
    }
}

template<class Buffer>
bool mic_subtrack_render_all(const float* source, uint64_t source_frames,
        const std::vector<MicSubtrackPass>& passes, Buffer& output);

inline bool mic_subtrack_render_edited_asset(const char* source_path,
        const char* output_path, const std::vector<MicSubtrackPass>& passes) {
    try {
        std::vector<float> source, arranged;
        uint32_t rate = 0;
        if (!mic_subtrack_read_source_wav(source_path, source, rate) ||
            !mic_subtrack_render_all(source.data(), source.size(), passes, arranged))
            return false;
        mic_subtrack_smooth_edited_joins(arranged, passes, rate);
        return mic_subtrack_write_playback_wav(output_path, arranged, rate, passes);
    } catch (const std::bad_alloc&) {
        return false;
    }
}

inline uint32_t mic_subtrack_visible_start(uint32_t count, uint32_t active) {
    if (count <= 8) return 0;
    if (active >= count) active = count - 1;
    return std::min(active, count - 8);
}

inline bool mic_subtrack_read_boundaries(FILE* file,
        std::vector<MicSubtrackBoundary>& output) {
    if (!file || fflush(file) != 0 || fseeko(file, 0, SEEK_SET) != 0) return false;
    std::vector<MicSubtrackBoundary> next;
    MicSubtrackBoundary marker;
    while (fread(&marker, sizeof(marker), 1, file) == 1)
        next.push_back(marker);
    if (ferror(file)) return false;
    output = std::move(next);
    return true;
}

template<class Buffer>
bool mic_subtrack_render_all(const float* source, uint64_t source_frames,
        const std::vector<MicSubtrackPass>& passes, Buffer& output) {
    uint64_t total = 0;
    for (const auto& pass : passes) {
        if (pass.duration > std::numeric_limits<uint32_t>::max() - total)
            return false;
        total += pass.duration;
    }
    if (!total || total > output.max_size()) return false;
    output.resize((size_t)total);
    uint64_t at = 0;
    for (const auto& pass : passes) {
        if (!mic_subtrack_render(source, source_frames, pass, output.data() + at))
            return false;
        at += pass.duration;
    }
    return true;
}
