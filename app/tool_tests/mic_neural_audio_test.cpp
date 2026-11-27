#include "../native/mic_neural_audio.h"
#include <cassert>
#include <cstdio>
#include <fstream>
#include <iterator>

static double rms(const std::vector<float>& data) {
    double sum = 0;
    for (size_t i = 100; i + 100 < data.size(); ++i) sum += data[i] * data[i];
    return std::sqrt(sum / (data.size() - 200));
}

int main(int argc, char** argv) {
    constexpr double pi = 3.14159265358979323846;
    std::vector<float> voice(48000), alias(48000);
    for (size_t i = 0; i < voice.size(); ++i) {
        voice[i] = std::sin(2 * pi * 1000 * i / 48000);
        alias[i] = std::sin(2 * pi * 11000 * i / 48000);
    }
    auto low = mic_neural_downsample(voice.data(), (uint32_t)voice.size());
    auto high = mic_neural_downsample(alias.data(), (uint32_t)alias.size());
    assert(low.size() == 16000);
    assert(std::abs(rms(low) - std::sqrt(0.5)) < 0.001);
    assert(rms(high) < 0.0001); // >76 dB anti-alias rejection at 11 kHz.
    const auto wide = mic_neural_resample(voice.data(), (uint32_t)voice.size(), 48000, 44100);
    assert(wide.size() == 44100);
    assert(std::abs(rms(wide) - std::sqrt(0.5)) < 0.001);
    for (size_t i = 100; i + 100 < wide.size(); ++i)
        assert(std::abs(wide[i] - std::sin(2 * pi * 1000 * i / 44100)) < 0.001);
    const auto band_limited = mic_neural_resample(alias.data(), (uint32_t)alias.size(), 48000, 16000);
    assert(rms(band_limited) < 0.0001);
    const auto up = mic_neural_resample(low.data(), (uint32_t)low.size(), 16000, 44100);
    assert(up.size() == 44100 && std::abs(rms(up) - std::sqrt(0.5)) < 0.001);
    for (size_t i = 100; i + 100 < low.size(); ++i)
        assert(std::abs(low[i] - std::sin(2 * pi * 1000 * i / 16000)) < 0.001);
    for (uint32_t n : {1, 2, 3, 4095, 4096, 48001}) {
        std::vector<float> data(n, 0);
        assert(mic_neural_downsample(data.data(), n).size() == (n + 2) / 3);
    }
    // Removing a known low-band echo must preserve the high-band mic and timing.
    auto mixed = alias;
    for (size_t i = 0; i < mixed.size(); ++i) mixed[i] += voice[i];
    const auto mixed16 = mic_neural_downsample(mixed.data(), (uint32_t)mixed.size());
    std::vector<float> residual16(mixed16.size());
    for (size_t i = 0; i < residual16.size(); ++i) residual16[i] = mixed16[i] - low[i];
    const auto subtracted = mic_neural_subtract_echo(mixed, mixed16, residual16);
    assert(subtracted.size() == mixed.size());
    for (size_t i = 200; i + 200 < mixed.size(); ++i)
        assert(std::abs(subtracted[i] - alias[i]) < 0.001);
    assert(mic_neural_subtract_echo(mixed, mixed16, mixed16) == mixed);
    assert(mic_neural_subtract_echo(mixed, {}, {}) .empty());
    for (uint32_t n : {1, 2, 3, 4095, 4096, 48001}) {
        std::vector<float> data(n, .1f);
        const auto band = mic_neural_downsample(data.data(), n);
        assert(mic_neural_subtract_echo(data, band, band) == data);
    }
    std::vector<float> timeline(20, 0);
    const float samples[] = {1, 2, 3, 4};
    assert(mic_neural_place(timeline, samples, 4, 7));
    assert(timeline[6] == 0 && timeline[7] == 1 && timeline[10] == 4 && timeline[11] == 0);
    assert(!mic_neural_place(timeline, samples, 4, -1));
    assert(!mic_neural_place(timeline, samples, 4, 20));
    assert(mic_neural_place(timeline, samples, 4, 18));
    assert(timeline[18] == 1 && timeline[19] == 2);

    std::vector<float> quiet(16000);
    for (size_t i = 0; i < quiet.size(); ++i)
        quiet[i] = 0.04f * std::sin(2 * pi * 1000 * i / 16000);
    const auto quiet_level = mic_neural_voice_level(quiet.data(), (uint32_t)quiet.size());
    assert(quiet_level.gain > 4 && quiet_level.gain < 5);
    assert(std::abs(quiet_level.loud_window_rms * quiet_level.gain - std::pow(10., -18. / 20)) < 0.00001);
    // Long silent pauses must not prevent the same phrase getting the same gain.
    auto padded = quiet;
    padded.resize(320000, 0);
    const auto padded_level = mic_neural_voice_level(padded.data(), (uint32_t)padded.size());
    assert(std::abs(padded_level.gain - quiet_level.gain) < 0.00001);
    const auto quiet44 = mic_neural_resample(quiet.data(), (uint32_t)quiet.size(), 16000, 44100);
    const auto level44 = mic_neural_voice_level(quiet44.data(), (uint32_t)quiet44.size(), 44100);
    assert(std::abs(level44.gain - quiet_level.gain) < 0.01);
    quiet[8000] = 0.9f; // A plosive must constrain gain instead of clipping.
    const auto transient = mic_neural_voice_level(quiet.data(), (uint32_t)quiet.size());
    assert(transient.peak * transient.gain <= 0.891251f);
    std::vector<float> silence(16000, 0), residue(16000, 0.0001f), faint(16000, 0.0032f), over(16000, 1.2f);
    assert(mic_neural_voice_level(silence.data(), 16000).gain == 1);
    assert(mic_neural_voice_level(residue.data(), 16000).gain == 1);
    assert(mic_neural_voice_level(faint.data(), 16000).gain <= std::pow(10., 18. / 20) + 0.00001);
    const auto over_level = mic_neural_voice_level(over.data(), 16000);
    assert(over_level.gain < 1 && over_level.peak * over_level.gain <= 0.891251f);
    assert(mic_neural_voice_level(nullptr, 0).gain == 1);
    puts("Neural mic resampling, timing placement, voice level and peak-ceiling checks passed.");
    if (argc == 2) {
        std::ifstream file(argv[1], std::ios::binary | std::ios::ate);
        assert(file.good() && file.tellg() % 4 == 0);
        const size_t bytes = (size_t)file.tellg();
        std::vector<float> take(bytes / 4);
        file.seekg(0); file.read((char*)take.data(), bytes);
        const auto level = mic_neural_voice_level(take.data(), (uint32_t)take.size());
        printf("Take gain: %.2f dB, peak before: %.2f dBFS, peak after: %.2f dBFS\n",
            20 * std::log10(level.gain), 20 * std::log10(level.peak), 20 * std::log10(level.peak * level.gain));
    }
}
