#include "conversion.h"
#include "playback.h"
#include <algorithm>
#include <memory>

// Platform-specific includes and definitions
#ifdef __APPLE__
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "CONVERSION"
#elif defined(__ANDROID__)
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "CONVERSION"
#else
    #include "log.h"
    #undef LOG_TAG
    #define LOG_TAG "CONVERSION"
#endif

// Include all standard headers that LAME needs
#include <stdio.h>
#include <stdlib.h>    // malloc, free, calloc, exit
#include <string.h>    // memset, strlen, strcpy, etc.
#include <strings.h>   // bcopy on macOS/BSD
#include <memory.h>    // memory functions
#include <unistd.h>    // POSIX functions
#include <stdint.h>    // integer types
#include <math.h>      // math functions
#include <float.h>

// Define missing functions for iOS/macOS compatibility
#ifndef bcopy
#define bcopy(src, dst, len) memmove(dst, src, len)
#endif

#include "ebur128.h"
#include "lame.h"

// Conversion state
static int g_conversion_initialized = 0;

// EBU R128 integrated loudness target (consumer/music reference; broadcast is often -23 LUFS).
// Adjust here if product should target a different level.
static const double kAppRecordedAudioTargetIntegratedLufs = -14.0;

/** Linear headroom multiplier so normalizing does not slam against full scale (helps limit inter-sample overs). */
static const float kNormalizationLinearHeadroom = 0.999f;

/** Peak below this (linear) is treated as silence for clipping math. */
static const float kSilencePeakLinear = 1e-12f;

// WAV file header structure (canonical 44-byte header with 16-byte fmt chunk)
typedef struct {
    char riff[4];           // "RIFF"
    uint32_t chunk_size;
    char wave[4];           // "WAVE"
    char fmt[4];            // "fmt "
    uint32_t fmt_chunk_size;
    uint16_t audio_format;   // 1 = PCM int, 3 = IEEE float
    uint16_t num_channels;
    uint32_t sample_rate;
    uint32_t byte_rate;
    uint16_t block_align;
    uint16_t bits_per_sample;
    char data[4];           // "data"
    uint32_t data_size;
} wav_header_t;

static int validate_wav_header(const wav_header_t* header, int* out_bytes_per_frame) {
    if (memcmp(header->riff, "RIFF", 4) != 0 || memcmp(header->wave, "WAVE", 4) != 0) {
        prnt_err("🔴 [CONVERSION] Invalid WAV file format");
        return -1;
    }
    if (header->audio_format != 3 && !(header->audio_format == 1 && header->bits_per_sample == 16)) {
        prnt_err("🔴 [CONVERSION] Unsupported WAV format: format=%d, bits=%d",
                 header->audio_format, header->bits_per_sample);
        return -1;
    }
    if (header->num_channels < 1 || header->num_channels > 8) {
        prnt_err("🔴 [CONVERSION] Unsupported channel count: %u", header->num_channels);
        return -1;
    }
    if (out_bytes_per_frame) *out_bytes_per_frame = (header->bits_per_sample / 8) * header->num_channels;
    return 0;
}

/**
 * Converts one buffer of WAV PCM to interleaved float in [-1, 1].
 */
static void wav_chunk_to_floats(const wav_header_t* header, const void* wav_buffer, int frames, float* float_out) {
    const int n = frames * header->num_channels;
    if (header->audio_format == 3 && header->bits_per_sample == 32) {
        const float* float_samples = (const float*)wav_buffer;
        memcpy(float_out, float_samples, sizeof(float) * (size_t)n);
    } else if (header->audio_format == 1 && header->bits_per_sample == 16) {
        const int16_t* s = (const int16_t*)wav_buffer;
        for (int i = 0; i < n; i++) {
            float_out[i] = (float)s[i] * (1.0f / 32768.0f);
        }
    }
}

/** Updates max_peak with max(abs(x)) across decoded floats. */
static void update_peak_mag(const wav_header_t* header, const void* wav_buffer, int frames, float* max_peak) {
    const int n = frames * header->num_channels;
    if (header->audio_format == 3 && header->bits_per_sample == 32) {
        const float* float_samples = (const float*)wav_buffer;
        for (int i = 0; i < n; i++) {
            float a = fabsf(float_samples[i]);
            if (a > *max_peak) *max_peak = a;
        }
    } else if (header->audio_format == 1 && header->bits_per_sample == 16) {
        const int16_t* s = (const int16_t*)wav_buffer;
        for (int i = 0; i < n; i++) {
            float a = fabsf((float)s[i] * (1.0f / 32768.0f));
            if (a > *max_peak) *max_peak = a;
        }
    }
}

/**
 * Replay entire PCM area for EBU integrated loudness; file must be rewound past header afterward for peak scan / encode.
 */
static int meter_wav_pcm_ebur128(FILE* wav_file,
                                 long header_bytes,
                                 const wav_header_t* header,
                                 int bytes_per_frame,
                                 int wav_buffer_size,
                                 void* wav_buffer,
                                 float* float_meter_buffer,
                                 double* out_integrated_lufs) {
    if (fseek(wav_file, header_bytes, SEEK_SET) != 0) return -1;
    ebur128_state* st = ebur128_init(header->num_channels, header->sample_rate, EBUR128_MODE_I);
    if (!st) {
        prnt_err("🔴 [CONVERSION] ebur128_init failed");
        return -1;
    }
    if (header->num_channels == 1) {
        ebur128_set_channel(st, 0, EBUR128_DUAL_MONO);
    }

    while (true) {
        size_t bytes_read = fread(wav_buffer, 1, (size_t)wav_buffer_size, wav_file);
        int read_frames = (int)(bytes_read / (size_t)bytes_per_frame);
        if (read_frames <= 0) break;

        wav_chunk_to_floats(header, wav_buffer, read_frames, float_meter_buffer);

        int err = ebur128_add_frames_float(st, float_meter_buffer, (size_t)read_frames);
        if (err != EBUR128_SUCCESS) {
            prnt_err("🔴 [CONVERSION] ebur128_add_frames_float failed (%d)", err);
            ebur128_destroy(&st);
            return -1;
        }
    }

    double lufs = 0.0;
    int lg = ebur128_loudness_global(st, &lufs);
    ebur128_destroy(&st);
    if (lg != EBUR128_SUCCESS || !isfinite(lufs)) {
        prnt("[CONVERSION] EBU metering: insufficient valid audio or silence (loudness_global=%d)", lg);
        *out_integrated_lufs = -HUGE_VAL;
        return 0;
    }
    *out_integrated_lufs = lufs;
    return 0;
}

int conversion_init(void) {
    if (g_conversion_initialized) {
        prnt("✅ [CONVERSION] Already initialized");
        return 0;
    }

    // Test LAME availability by creating and destroying an encoder
    lame_t test_lame = lame_init();
    if (!test_lame) {
        prnt_err("🔴 [CONVERSION] Failed to initialize test encoder");
        return -1;
    }

    lame_close(test_lame);
    g_conversion_initialized = 1;

    prnt("✅ [CONVERSION] Initialized successfully");
    return 0;
}

static int encode_mp3(const char* wav_path, const char* mp3_path, int bitrate_kbps,
    const uint32_t* render_generation) {
    if (!g_conversion_initialized) {
        prnt_err("🔴 [CONVERSION] Not initialized. Call conversion_init() first");
        return -1;
    }

    if (!wav_path || !mp3_path) {
        prnt_err("🔴 [CONVERSION] Invalid file paths");
        return -1;
    }

    prnt("🎵 [CONVERSION] Starting conversion: %s -> %s at %d kbps", wav_path, mp3_path, bitrate_kbps);

    FILE* wav_file = fopen(wav_path, "rb");
    if (!wav_file) {
        prnt_err("🔴 [CONVERSION] Failed to open WAV file: %s", wav_path);
        return -1;
    }

    wav_header_t header;
    size_t header_read = fread(&header, 1, sizeof(wav_header_t), wav_file);
    if (header_read != sizeof(wav_header_t)) {
        prnt_err("🔴 [CONVERSION] Failed to read WAV header");
        fclose(wav_file);
        return -1;
    }

    int bytes_per_frame = 0;
    if (validate_wav_header(&header, &bytes_per_frame) != 0) {
        fclose(wav_file);
        return -1;
    }

    const long wav_header_byte_len = sizeof(wav_header_t);
    prnt("📊 [WAV] Format: %d, Channels: %d, Sample Rate: %d Hz, Bits: %d",
         header.audio_format, header.num_channels, header.sample_rate, header.bits_per_sample);

    const int FRAMES_PER_BUFFER = 4096;
    const int wav_buffer_size = FRAMES_PER_BUFFER * bytes_per_frame;
    const int MP3_BUFFER_SIZE = 8192;

    void* wav_buffer = malloc((size_t)wav_buffer_size);
    float* float_meter_buffer =
        (float*)malloc(sizeof(float) * (size_t)FRAMES_PER_BUFFER * (size_t)header.num_channels);
    short int* pcm_buffer =
        (short int*)malloc((size_t)FRAMES_PER_BUFFER * (size_t)header.num_channels * sizeof(short int));
    unsigned char* mp3_buffer = (unsigned char*)malloc(MP3_BUFFER_SIZE);

    if (!wav_buffer || !float_meter_buffer || !pcm_buffer || !mp3_buffer) {
        prnt_err("🔴 [CONVERSION] Failed to allocate buffers");
        free(wav_buffer);
        free(float_meter_buffer);
        free(pcm_buffer);
        free(mp3_buffer);
        fclose(wav_file);
        return -1;
    }

    double measured_lufs = -HUGE_VAL;
    int meter_rc = render_generation ? 0 : meter_wav_pcm_ebur128(wav_file,
                                         wav_header_byte_len,
                                         &header,
                                         bytes_per_frame,
                                         wav_buffer_size,
                                         wav_buffer,
                                         float_meter_buffer,
                                         &measured_lufs);
    if (meter_rc != 0) {
        free(wav_buffer);
        free(float_meter_buffer);
        free(pcm_buffer);
        free(mp3_buffer);
        fclose(wav_file);
        return -1;
    }

    double loud_lin = 1.0;
    if (isfinite(measured_lufs)) {
        loud_lin = pow(10.0, (kAppRecordedAudioTargetIntegratedLufs - measured_lufs) / 20.0);
        prnt("📏 [CONVERSION] EBU integrated %.2f LUFS → target %.1f LUFS (linear %.5f)",
             measured_lufs, kAppRecordedAudioTargetIntegratedLufs, loud_lin);
    } else {
        prnt("[CONVERSION] Skipping EBU normalization (silent or invalid metering)");
    }

    float peak_max_abs = 0.0f;
    if (fseek(wav_file, wav_header_byte_len, SEEK_SET) != 0) {
        prnt_err("🔴 [CONVERSION] WAV seek failed before peak scan");
        free(wav_buffer);
        free(float_meter_buffer);
        free(pcm_buffer);
        free(mp3_buffer);
        fclose(wav_file);
        return -1;
    }
    while (!render_generation) {
        size_t bytes_read = fread(wav_buffer, 1, (size_t)wav_buffer_size, wav_file);
        int rf = (int)(bytes_read / (size_t)bytes_per_frame);
        if (rf <= 0) break;
        update_peak_mag(&header, wav_buffer, rf, &peak_max_abs);
    }

    float loud_gain = (float)loud_lin;
    float final_gain = loud_gain;
    if (peak_max_abs > kSilencePeakLinear) {
        float clip_cap = kNormalizationLinearHeadroom / peak_max_abs;
        if (final_gain > clip_cap) {
            final_gain = clip_cap;
            prnt("📏 [CONVERSION] Peak limit: max_abs=%.5f capped gain (was lin %.5f)", peak_max_abs, loud_gain);
        }
    }

    FILE* mp3_file = fopen(mp3_path, "wb");
    if (!mp3_file) {
        prnt_err("🔴 [CONVERSION] Failed to create MP3 file: %s", mp3_path);
        free(wav_buffer);
        free(float_meter_buffer);
        free(pcm_buffer);
        free(mp3_buffer);
        fclose(wav_file);
        return -1;
    }

    lame_t lame = lame_init();
    if (!lame) {
        prnt_err("🔴 [CONVERSION] Failed to initialize encoder");
        free(wav_buffer);
        free(float_meter_buffer);
        free(pcm_buffer);
        free(mp3_buffer);
        fclose(wav_file);
        fclose(mp3_file);
        return -1;
    }

    lame_set_in_samplerate(lame, header.sample_rate);
    lame_set_num_channels(lame, header.num_channels);
    lame_set_brate(lame, bitrate_kbps);

    if (header.num_channels == 1) {
        lame_set_mode(lame, MONO);
    } else {
        lame_set_mode(lame, STEREO);
    }

    lame_set_quality(lame, 2);
    lame_set_bWriteVbrTag(lame, 0);

    if (lame_init_params(lame) < 0) {
        prnt_err("🔴 [CONVERSION] Failed to initialize encoder parameters");
        lame_close(lame);
        free(wav_buffer);
        free(float_meter_buffer);
        free(pcm_buffer);
        free(mp3_buffer);
        fclose(wav_file);
        fclose(mp3_file);
        return -1;
    }

    if (fseek(wav_file, wav_header_byte_len, SEEK_SET) != 0) {
        prnt_err("🔴 [CONVERSION] WAV seek failed before encode");
        lame_close(lame);
        free(wav_buffer);
        free(float_meter_buffer);
        free(pcm_buffer);
        free(mp3_buffer);
        fclose(wav_file);
        fclose(mp3_file);
        return -1;
    }

    size_t total_samples_processed = 0;
    int read_frames = 0;
    int write_bytes = 0;

    bool write_failed = false;
    do {
        if (render_generation && playback_render_cancelled(*render_generation)) break;
        size_t bytes_read = fread(wav_buffer, 1, (size_t)wav_buffer_size, wav_file);
        read_frames = (int)(bytes_read / (size_t)bytes_per_frame);

        if (read_frames == 0) {
            write_bytes = lame_encode_flush(lame, mp3_buffer, MP3_BUFFER_SIZE);
        } else {
            if (header.audio_format == 3 && header.bits_per_sample == 32) {
                float* float_samples = (float*)wav_buffer;
                for (int i = 0; i < read_frames * header.num_channels; i++) {
                    float sample = float_samples[i] * final_gain;
                    if (sample > 1.0f)
                        sample = 1.0f;
                    else if (sample < -1.0f)
                        sample = -1.0f;
                    pcm_buffer[i] = (short int)(sample * 32767.0f);
                }
            } else if (render_generation && header.audio_format == 1 && header.bits_per_sample == 16) {
                memcpy(pcm_buffer, wav_buffer, (size_t)read_frames * bytes_per_frame);
            } else if (header.audio_format == 1 && header.bits_per_sample == 16) {
                const int16_t* samps = (const int16_t*)wav_buffer;
                for (int i = 0; i < read_frames * header.num_channels; i++) {
                    float sample = ((float)samps[i]) * (1.0f / 32768.0f) * final_gain;
                    if (sample > 1.0f)
                        sample = 1.0f;
                    else if (sample < -1.0f)
                        sample = -1.0f;
                    pcm_buffer[i] = (short int)(sample * 32767.0f);
                }
            } else {
                prnt_err("🔴 [CONVERSION] Unsupported WAV format: format=%d, bits=%d",
                         header.audio_format, header.bits_per_sample);
                break;
            }

            if (header.num_channels == 1) {
                write_bytes =
                    lame_encode_buffer(lame, pcm_buffer, NULL, read_frames, mp3_buffer, MP3_BUFFER_SIZE);
            } else {
                write_bytes = lame_encode_buffer_interleaved(
                    lame, pcm_buffer, read_frames, mp3_buffer, MP3_BUFFER_SIZE);
            }

            total_samples_processed += read_frames;
        }

        if (write_bytes < 0) {
            prnt_err("🔴 [CONVERSION] Encoding error: %d", write_bytes);
            break;
        }

        if (write_bytes > 0) {
            size_t written = fwrite(mp3_buffer, 1, (size_t)write_bytes, mp3_file);
            if (written != (size_t)write_bytes) {
                write_failed = true;
                prnt_err("🔴 [CONVERSION] Failed to write MP3 data");
                break;
            }
        }

    } while (read_frames != 0);

    free(wav_buffer);
    free(float_meter_buffer);
    free(pcm_buffer);
    free(mp3_buffer);
    lame_close(lame);
    fclose(wav_file);
    const bool close_failed = fclose(mp3_file) != 0;
    if (render_generation && (playback_render_cancelled(*render_generation) ||
        read_frames != 0 || write_bytes < 0 || write_failed || close_failed)) return -1;

    double duration_seconds = (double)total_samples_processed / (double)header.sample_rate;
    prnt("✅ [CONVERSION] Conversion completed successfully");
    prnt("📊 [CONVERSION] Processed %zu samples (%.2f seconds) at %d Hz",
         total_samples_processed, duration_seconds, header.sample_rate);

    return 0;
}

int conversion_convert_wav_to_mp3(const char* wav_path, const char* mp3_path, int bitrate_kbps) {
    return encode_mp3(wav_path, mp3_path, bitrate_kbps, nullptr);
}

namespace {
struct RenderFades {
    int64_t in;
    int64_t out;
    int64_t frames;

    double gain(int64_t frame) const {
        const int64_t from_end = frames - 1 - frame;
        const auto ramp = [](int64_t elapsed, int64_t length) {
            if (elapsed >= length) return 1.0;
            if (length == 1) return 0.0;
            return .5 - .5 * cos(3.14159265358979323846 * elapsed / (length - 1));
        };
        return ramp(frame, in) * ramp(from_end, out);
    }
};
}  // namespace

int conversion_finish_render(const char* scratch, const char* pcm_path,
    const char* mp3_path, int64_t frames, int fade_in_ms, int fade_out_ms,
    uint32_t generation) {
    if (frames <= 0 || fade_in_ms < 0 || fade_out_ms < 0 ||
        fade_in_ms > 10000 || fade_out_ms > 10000) return -1;
    using File = std::unique_ptr<FILE, decltype(&fclose)>;
    File input(fopen(scratch, "rb"), fclose);
    wav_header_t header{};
    if (!input || fread(&header, sizeof(header), 1, input.get()) != 1 ||
        validate_wav_header(&header, nullptr) != 0) return -1;
    if (header.audio_format != 3 || header.bits_per_sample != 32 ||
        header.num_channels != 2 || header.sample_rate != 48000 ||
        memcmp(header.data, "data", 4) != 0 || frames > header.data_size / 8) return -1;

    RenderFades fades{fade_in_ms * 48, fade_out_ms * 48, frames};
    if (fades.in + fades.out > frames) {
        fades.in = frames * fades.in / (fades.in + fades.out);
        fades.out = frames - fades.in;
    }
    const auto destroy_meter = [](ebur128_state* meter) { ebur128_destroy(&meter); };
    std::unique_ptr<ebur128_state, decltype(destroy_meter)> meter(
        ebur128_init(2, 48000, EBUR128_MODE_I | EBUR128_MODE_TRUE_PEAK), destroy_meter);
    if (!meter) return -1;
    constexpr int block = 4096;
    float pcm[block * 2];
    const auto read_faded = [&](int64_t start, int count) {
        if (fread(pcm, 2 * sizeof(float), count, input.get()) != (size_t)count) return false;
        for (int frame = 0; frame < count; ++frame) {
            const float gain = fades.gain(start + frame);
            for (int channel = 0; channel < 2; ++channel) {
                float& sample = pcm[frame * 2 + channel];
                sample = isfinite(sample) ? sample * gain : 0.f;
            }
        }
        return true;
    };
    for (int64_t start = 0; start < frames;) {
        if (playback_render_cancelled(generation)) return -2;
        const int count = std::min<int64_t>(block, frames - start);
        if (!read_faded(start, count) ||
            ebur128_add_frames_float(meter.get(), pcm, count) != EBUR128_SUCCESS) return -1;
        start += count;
    }
    double lufs = -HUGE_VAL, left = 0, right = 0;
    if (ebur128_loudness_global(meter.get(), &lufs) != EBUR128_SUCCESS ||
        ebur128_true_peak(meter.get(), 0, &left) != EBUR128_SUCCESS ||
        ebur128_true_peak(meter.get(), 1, &right) != EBUR128_SUCCESS) return -1;
    double gain = isfinite(lufs) ? pow(10.0, (kAppRecordedAudioTargetIntegratedLufs - lufs) / 20.0) : 1.0;
    const double peak = std::max(left, right);
    if (peak > 0) gain = std::min(gain, pow(10.0, -1.0 / 20.0) / peak);

    if (fseek(input.get(), sizeof(header), SEEK_SET) != 0) return -1;
    File output(fopen(pcm_path, "wb"), fclose);
    header.audio_format = 1;
    header.bits_per_sample = 16;
    header.block_align = 4;
    header.byte_rate = 48000 * 4;
    header.data_size = frames * 4;
    header.chunk_size = header.data_size + 36;
    if (!output || fwrite(&header, sizeof(header), 1, output.get()) != 1) return -1;
    int16_t quantized[block * 2];
    for (int64_t start = 0; start < frames;) {
        if (playback_render_cancelled(generation)) return -2;
        const int count = std::min<int64_t>(block, frames - start);
        if (!read_faded(start, count)) return -1;
        for (int i = 0; i < count * 2; ++i) {
            quantized[i] = lround(fmax(-1.0, fmin(1.0, pcm[i] * gain)) * 32767.0);
        }
        if (fwrite(quantized, 2 * sizeof(int16_t), count, output.get()) != (size_t)count) return -1;
        start += count;
    }
    if (fclose(output.release()) != 0) return -1;
    if (mp3_path && (conversion_init() || encode_mp3(pcm_path, mp3_path, 320, &generation))) return -1;
    return playback_render_cancelled(generation) ? -2 : 0;
}

int conversion_get_file_size(const char* file_path) {
    if (!file_path) return -1;

    FILE* file = fopen(file_path, "rb");
    if (!file) return -1;

    fseek(file, 0, SEEK_END);
    long size = ftell(file);
    fclose(file);

    return (int)size;
}

int conversion_is_available(void) {
    return g_conversion_initialized ? 1 : 0;
}

const char* conversion_get_version(void) {
    return get_lame_version();
}

void conversion_cleanup(void) {
    if (g_conversion_initialized) {
        g_conversion_initialized = 0;
        prnt("✅ [CONVERSION] Cleanup completed");
    }
}
