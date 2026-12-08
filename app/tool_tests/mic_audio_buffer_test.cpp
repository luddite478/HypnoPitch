#include "../native/mic_audio_buffer.h"
#include "../native/mic_neural_audio.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <sys/stat.h>

int main() {
    char directory[] = "/tmp/hypnopitch-mic-scratch-XXXXXX";
    assert(mkdtemp(directory));
    char take[1200]; snprintf(take, sizeof(take), "%s/take.wav", directory);
    {
        MicAudioScratchScope scratch(take);
        std::vector<float> source(48000);
        for (size_t i = 0; i < source.size(); ++i) source[i] = std::sin(i * .131f) * .2f;
        auto heap16 = mic_neural_downsample(source.data(), (uint32_t)source.size());
        auto disk16 = mic_neural_downsample<MicAudioAllocator<float>>(source.data(), (uint32_t)source.size());
        assert(std::equal(heap16.begin(), heap16.end(), disk16.begin()));
        auto heap44 = mic_neural_resample(heap16.data(), (uint32_t)heap16.size(), 16000, 44100);
        auto disk44 = mic_neural_resample<MicAudioAllocator<float>>(disk16.data(), (uint32_t)disk16.size(), 16000, 44100);
        assert(std::equal(heap44.begin(), heap44.end(), disk44.begin()));
        const auto h = mic_neural_voice_level(heap44.data(), (uint32_t)heap44.size(), 44100);
        const auto d = mic_neural_voice_level(disk44.data(), (uint32_t)disk44.size(), 44100);
        assert(h.gain == d.gain && h.peak == d.peak && h.loud_window_rms == d.loud_window_rms);
        MicAudioBuffer copied = disk44;
        assert(copied == disk44);
        MicAudioBuffer moved = std::move(copied);
        moved.resize(100000);
        assert(std::equal(disk44.begin(), disk44.end(), moved.begin()));
    }
    // Scratch files are unlinked immediately and released by their owners.
    assert(rmdir(directory) == 0);
    bool failed = false;
    try {
        MicAudioScratchScope scratch("/no-such-microphone-directory/take.wav");
        MicAudioBuffer unavailable(48000);
    } catch (const std::bad_alloc&) { failed = true; }
    assert(failed);
    puts("Disk-backed audio matches heap DSP exactly; scratch lifetime and storage failure passed");
}
