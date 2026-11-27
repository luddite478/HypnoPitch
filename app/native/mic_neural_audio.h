#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

// Offline band-limited fractional resampling with no hidden group delay.
// Precompute phase kernels once per conversion; only the worker calls this.
template<class Allocator = std::allocator<float>>
inline std::vector<float, Allocator> mic_neural_resample(const float* source, uint32_t frames,
                                             double input_rate, double output_rate) {
    if (!frames || !input_rate || !output_rate) return {};
    if (input_rate == output_rate) return {source, source + frames};
    constexpr int radius = 64, phases = 1024, taps = radius * 2 + 1;
    constexpr double pi = 3.14159265358979323846;
    const double cutoff = 0.47 * std::min(input_rate, output_rate) / input_rate;
    std::vector<float> kernels((phases + 1) * taps);
    for (int phase = 0; phase <= phases; ++phase) {
        const double fraction = (double)phase / phases;
        double sum = 0;
        for (int k = -radius; k <= radius; ++k) {
            const double x = k - fraction;
            const double sinc = std::abs(x) < 1e-12 ? 2 * cutoff : std::sin(2 * pi * cutoff * x) / (pi * x);
            const double window = std::abs(x) > radius ? 0 : 0.42 + 0.5 * std::cos(pi * x / radius) + 0.08 * std::cos(2 * pi * x / radius);
            kernels[phase * taps + k + radius] = (float)(sinc * window);
            sum += sinc * window;
        }
        for (int k = 0; k < taps; ++k) kernels[phase * taps + k] /= (float)sum;
    }
    std::vector<float, Allocator> result((size_t)llround((double)frames * output_rate / input_rate));
    for (size_t i = 0; i < result.size(); ++i) {
        const double position = (double)i * input_rate / output_rate;
        const int64_t center = (int64_t)std::floor(position);
        const int phase = (int)llround((position - center) * phases);
        const float* kernel = kernels.data() + phase * taps;
        double value = 0;
        for (int k = -radius; k <= radius; ++k) {
            const int64_t j = center + k;
            if (j >= 0 && j < frames) value += source[j] * kernel[k + radius];
        }
        result[i] = (float)value;
    }
    return result;
}

// Offline 48 -> 16 kHz conversion. A centered 127-tap Blackman-windowed sinc
// rejects frequencies above the model's Nyquist limit. Identical processing for
// mic/reference, with no hidden filter delay or phase shift between them.
template<class Allocator = std::allocator<float>>
inline std::vector<float, Allocator> mic_neural_downsample(const float* source, uint32_t frames) {
    constexpr int radius = 63;
    constexpr double pi = 3.14159265358979323846, cutoff = 7400.0 / 48000.0;
    double taps[2 * radius + 1], sum = 0;
    for (int k = -radius; k <= radius; ++k) {
        const double sinc = k ? std::sin(2 * pi * cutoff * k) / (pi * k) : 2 * cutoff;
        const double window = 0.42 + 0.5 * std::cos(pi * k / radius) + 0.08 * std::cos(2 * pi * k / radius);
        taps[k + radius] = sinc * window;
        sum += taps[k + radius];
    }
    for (double& tap : taps) tap /= sum;
    std::vector<float, Allocator> result((frames + 2) / 3);
    for (size_t i = 0; i < result.size(); ++i) {
        double value = 0;
        for (int k = -radius; k <= radius; ++k) {
            const int64_t j = (int64_t)i * 3 + k;
            if (j >= 0 && j < frames) value += source[j] * taps[k + radius];
        }
        result[i] = (float)value;
    }
    return result;
}

// Reconstruct a wideband residual by subtracting the filter's low-band echo
// estimate. A zero estimate preserves the original mic exactly, including highs.
template<class Allocator>
inline std::vector<float, Allocator> mic_neural_subtract_echo(const std::vector<float, Allocator>& mic48,
    const std::vector<float, Allocator>& mic16, const std::vector<float, Allocator>& residual16) {
    if (mic16.size() != residual16.size() || mic16.size() != (mic48.size() + 2) / 3)
        return {};
    std::vector<float, Allocator> echo16(mic16.size());
    for (size_t i = 0; i < echo16.size(); ++i) echo16[i] = mic16[i] - residual16[i];
    const auto echo48 = mic_neural_resample<Allocator>(echo16.data(), (uint32_t)echo16.size(), 16000, 48000);
    auto result = mic48;
    for (size_t i = 0; i < result.size(); ++i) result[i] -= echo48[i];
    return result;
}

// Integer frame alignment after mapping each stream's FIRST timestamp onto the
// shared host clock. Subsequent buffers append by continuous sample time.
template<class Allocator>
inline bool mic_neural_place(std::vector<float, Allocator>& timeline, const float* source,
                             uint32_t frames, int64_t offset) {
    if (!frames || offset < 0 || (uint64_t)offset >= timeline.size()) return false;
    const size_t n = std::min<size_t>(frames, timeline.size() - (size_t)offset);
    std::copy_n(source, n, timeline.data() + offset);
    return true;
}

struct MicVoiceLevel {
    float peak = 0;
    float loud_window_rms = 0;
    float gain = 1;
};

// One fixed gain for the entire finished take: no pumping or gating. Aim the
// 90th-percentile 50 ms window at -18 dBFS RMS, with an 18 dB maximum boost and
// a -1 dBFS sample-peak ceiling. Do not lift near-silent model output.
inline MicVoiceLevel mic_neural_voice_level(const float* samples, uint32_t frames, uint32_t rate = 16000) {
    MicVoiceLevel result;
    if (!frames) return result;
    const uint32_t window = std::max<uint32_t>(1, rate / 20); // 50 ms.
    std::vector<float> levels;
    levels.reserve((frames + window - 1) / window);
    for (uint32_t base = 0; base < frames; base += window) {
        const uint32_t count = std::min(window, frames - base);
        double energy = 0;
        for (uint32_t i = 0; i < count; ++i) {
            const float value = samples[base + i];
            result.peak = std::max(result.peak, std::abs(value));
            energy += (double)value * value;
        }
        // A tiny partial tail should not determine the take's loudness.
        if (count >= window / 2 || levels.empty())
            levels.push_back((float)std::sqrt(energy / count));
    }
    constexpr float target_rms = 0.1258925412f; // -18 dBFS
    constexpr float silence_floor = 0.0031622777f; // -50 dBFS
    constexpr float max_gain = 7.9432823472f; // +18 dB
    constexpr float peak_ceiling = 0.8912509381f; // -1 dBFS
    // Ignore silent pauses, so a short phrase in a long take still gets gain.
    const float active_floor = std::max(silence_floor, *std::max_element(levels.begin(), levels.end()) * 0.1f);
    levels.erase(std::remove_if(levels.begin(), levels.end(),
        [active_floor](float level) { return level < active_floor; }), levels.end());
    if (!levels.empty()) {
        std::sort(levels.begin(), levels.end());
        result.loud_window_rms = levels[(levels.size() - 1) * 9 / 10];
    }
    if (result.loud_window_rms >= silence_floor)
        result.gain = std::max(1.f, std::min(max_gain, target_rms / result.loud_window_rms));
    if (result.peak > 0)
        result.gain = std::min(result.gain, peak_ceiling / result.peak);
    return result;
}
