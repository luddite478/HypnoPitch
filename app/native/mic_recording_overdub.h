#pragma once
#include "mic_audio_buffer.h"
#include "mic_recording_timing.h"
#include "mic_neural_audio.h"
#include "mic_recording_publication.h"
#include "miniaudio/miniaudio.h"
#include <array>

// One take's immutable source identities. Captured under native ownership;
// independent worker decoders never seek the live preview/playback decoders.
struct MicOverdub {
    std::atomic<bool> enabled{false};
    std::vector<MicSampleDependency> sources;
    bool capture(bool requested, const Cell* column, int rows) {
        try {
        enabled = requested; sources.clear();
        if (!enabled) return true;
        bool seen[MAX_SAMPLE_SLOTS]{};
        for (int row = 0; row < rows; ++row) {
            const int slot = column[row].sample_slot;
            if (slot < 0) continue;
            if (slot >= MAX_SAMPLE_SLOTS) return false;
            if (seen[slot]) continue;
            seen[slot] = true;
            const Sample* sample = sample_bank_get_sample(slot);
            if (!sample || !sample->loaded || sample->is_processing || !sample->file_path[0]) return false;
            sources.push_back({slot, *sample});
        }
        return true;
        } catch (const std::bad_alloc&) { enabled = false; sources.clear(); return false; }
    }
    const Sample* source(int slot) const {
        for (const auto& item : sources) if (item.slot == slot) return &item.sample;
        return nullptr;
    }
    void attach(MicPreparedPublication& publication) const {
        publication.dependencies = sources;
    }

    // Flatten only the destination column into a full-length stereo Loop.
    // Existing cell gain/pan/pitch/offset are baked once; layer FX remain live.
    // Every recorded pass is folded onto the same period after cleanup.
    bool mix(const Cell* column, int start, int steps, int punch, double seconds,
             const float* voice, uint32_t voice_frames, uint32_t voice_rate,
             float voice_gain, MicAudioBuffer& output,
             const std::atomic<uint32_t>& generation, uint32_t token) const {
        constexpr uint32_t rate = 48000;
        const double count = std::round(seconds * rate);
        if (!enabled || count < 1 || count > (UINT32_MAX - 36u) / 4u ||
            steps <= 0 || punch < start || punch >= start + steps) return false;
        const uint32_t frames = (uint32_t)count;
        output.assign((size_t)frames * 2, 0.f);
        auto cancelled = [&] { return generation.load() != token; };
        for (int row = start; row < start + steps; ++row) {
            if (cancelled()) return false;
            const Cell& cell = column[row];
            if (cell.sample_slot < 0) continue;
            const Sample* sample = source(cell.sample_slot);
            if (!sample) return false;
            ma_decoder decoder{};
            const ma_decoder_config config = ma_decoder_config_init(ma_format_f32, 2, 0);
            if (ma_decoder_init_file(sample->file_path, &config, &decoder) != MA_SUCCESS) return false;
            struct Close { ma_decoder* decoder; ~Close() { ma_decoder_uninit(decoder); } } close{&decoder};
            ma_uint64 length = 0;
            if (ma_decoder_get_length_in_pcm_frames(&decoder, &length) != MA_SUCCESS ||
                !length || length > UINT32_MAX || !decoder.outputSampleRate) return false;
            const uint32_t offset = (uint32_t)std::max(0, sample->offset_frames);
            if (offset >= length) continue;
            float pitch = cell.settings.pitch > 0 ? cell.settings.pitch : sample->settings.pitch;
            if (!std::isfinite(pitch) || pitch <= 0) pitch = 1;
            pitch = std::pow(2.f, std::round(12.f * std::log2(pitch)) / 12.f);
            const double advance = (double)decoder.outputSampleRate * pitch / rate;
            int next = 1;
            int command = CELL_EMPTY;
            for (; next < steps; ++next) {
                const int slot = column[start + (row - start + next) % steps].sample_slot;
                if (slot == CELL_EMPTY) continue;
                if (slot < 0) command = slot;
                break;
            }
            const uint32_t command_frame = (uint32_t)llround((double)next * frames / steps);
            const uint32_t release_frames = command == CELL_FADE
                ? (uint32_t)llround((double)(next + 1) * frames / steps) - command_frame
                : command == CELL_NOTE_OFF ? rate / 1000 : 0;
            const uint32_t span = command_frame + release_frames;
            const uint32_t n = (uint32_t)std::min<double>(span, std::ceil((length - offset) / advance));
            const uint32_t needed = (uint32_t)std::min<ma_uint64>(length - offset,
                (ma_uint64)std::ceil(n * advance) + 2);
            if (ma_decoder_seek_to_pcm_frame(&decoder, offset) != MA_SUCCESS) return false;
            MicAudioBuffer decoded((size_t)needed * 2);
            ma_uint64 read = 0;
            if (ma_decoder_read_pcm_frames(&decoder, decoded.data(), needed, &read) != MA_SUCCESS || read != needed) return false;
            MicAudioBuffer source_left(needed), source_right(needed);
            for (uint32_t i = 0; i < needed; ++i) {
                source_left[i] = decoded[i * 2]; source_right[i] = decoded[i * 2 + 1];
            }
            const auto rendered_left = mic_neural_resample<MicAudioAllocator<float>>(
                source_left.data(), needed, decoder.outputSampleRate, rate / (double)pitch);
            const auto rendered_right = mic_neural_resample<MicAudioAllocator<float>>(
                source_right.data(), needed, decoder.outputSampleRate, rate / (double)pitch);
            if (rendered_left.size() < n || rendered_right.size() < n) return false;
            const float volume = cell.settings.volume == DEFAULT_CELL_VOLUME ? sample->settings.volume : cell.settings.volume;
            const int velocity = std::max(1, std::min(128, (int)(volume * 128.f)));
            const float gain = (velocity - 1) / 127.f;
            // Offset events occupy the same controller field as pan in SunVox.
            const float pan = offset || cell.settings.pan < 0 ? .5f : std::max(0.f, std::min(1.f, cell.settings.pan));
            const float left = gain * std::min(1.f, 2.f * (1.f - pan));
            const float right = gain * std::min(1.f, 2.f * pan);
            const uint32_t begin = (uint32_t)llround((double)(row - start) * frames / steps);
            for (uint32_t i = 0; i < n; ++i) {
                if ((i & 4095) == 0 && cancelled()) return false;
                // Command envelopes start on their row. Ordinary retriggers
                // retain the backing mix's existing short transition.
                float release = 1.f;
                if (release_frames && i >= command_frame)
                    release = (span - 1 - i) / (float)release_frames;
                else if (command == CELL_EMPTY && n == span && i + 35 >= n)
                    release = (n - 1 - i) / 35.f;
                const size_t at = (size_t)((begin + i) % frames) * 2;
                output[at] += rendered_left[i] * left * release;
                output[at + 1] += rendered_right[i] * right * release;
            }
        }
        if (cancelled()) return false;
        const auto wide_voice = mic_neural_resample<MicAudioAllocator<float>>(voice, voice_frames, voice_rate, rate);
        const uint32_t begin = (uint32_t)llround((double)(punch - start) * frames / steps);
        if (wide_voice.size() > UINT32_MAX) return false;
        for (size_t i = 0; i < wide_voice.size(); ++i) {
            if ((i & 4095) == 0 && cancelled()) return false;
            const size_t at = (size_t)((begin + i) % frames) * 2;
            const float value = wide_voice[i] * voice_gain * mic_edge_gain((uint32_t)i, (uint32_t)wide_voice.size(), rate);
            output[at] += value; output[at + 1] += value;
        }
        return !cancelled();
    }
};

inline bool mic_write_overdub(const char* path, const MicAudioBuffer& samples,
    const std::atomic<uint32_t>& generation, uint32_t token) {
    const uint32_t rate = 48000, frames = (uint32_t)(samples.size() / 2);
    if (!frames || samples.size() != (size_t)frames * 2 || frames > (UINT32_MAX - 36u) / 4u) return false;
    float peak = 1.f;
    for (float value : samples) { if (!std::isfinite(value)) return false; peak = std::max(peak, std::abs(value)); }
    // Preserve balance; attenuate only when the sum would otherwise clip.
    const float gain = peak > 1 ? .98f / peak : 1.f;
    FILE* file = fopen(path, "wb"); if (!file) return false;
    const uint32_t bytes = frames * 4, riff = bytes + 36, fmt = 16, byte_rate = rate * 4;
    const uint16_t pcm = 1, channels = 2, align = 4, bits = 16;
    bool ok = true;
    auto put = [&](const void* data, size_t n) { ok &= fwrite(data, 1, n, file) == n; };
    put("RIFF", 4); put(&riff, 4); put("WAVEfmt ", 8); put(&fmt, 4); put(&pcm, 2);
    put(&channels, 2); put(&rate, 4); put(&byte_rate, 4); put(&align, 2); put(&bits, 2); put("data", 4); put(&bytes, 4);
    int16_t block[2048];
    for (uint32_t base = 0; ok && base < frames; base += 1024) {
        if (generation.load() != token) { ok = false; break; }
        const uint32_t n = std::min(1024u, frames - base);
        for (uint32_t i = 0; i < n; ++i) for (int channel = 0; channel < 2; ++channel)
            block[i * 2 + channel] = (int16_t)lrintf(samples[(size_t)(base + i) * 2 + channel] * gain * mic_edge_gain(base + i, frames, rate) * 32767.f);
        put(block, n * 4);
    }
    if (fclose(file) != 0) ok = false;
    if (!ok) unlink(path);
    return ok;
}
