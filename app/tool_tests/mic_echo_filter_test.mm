// Release host check of the production adaptive subtraction adapter. No audio upload.
// HP_MIC_ECHO_MODEL_DIR=/path binary mic.f32 ref.f32 out.f32
#import <Foundation/Foundation.h>
#include "../native/ios_mic_echo_only.h"
#include <cassert>
#include <cmath>
#include <vector>
static bool cancelled(uint32_t) { return true; }
static bool running(uint32_t) { return false; }
static int cancel_checks = 0, cancel_after = 0;
static bool cancel_during(uint32_t) { return ++cancel_checks > cancel_after; }
int main(int argc, const char** argv) {
    @autoreleasepool {
        assert(argc == 4);
        NSData* mic = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        NSData* ref = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[2]]];
        assert(mic.length && mic.length == ref.length && mic.length % 4 == 0);
        const uint32_t frames = (uint32_t)mic.length / 4;
        std::vector<float> out(frames, NAN), repeated(frames, NAN);
        char error[512] = {};
        MicEchoOnlyDiagnostics diagnostics;
        assert(mic_echo_filter_process((const float*)mic.bytes, (const float*)ref.bytes,
            frames, out.data(), 0, cancelled, nullptr, &diagnostics, error, sizeof(error)) == -2);
        cancel_after = (int)((frames + 4095) / 4096) + 8; // Past validation/alignment, into block processing.
        assert(mic_echo_filter_process((const float*)mic.bytes, (const float*)ref.bytes,
            frames, out.data(), 0, cancel_during, nullptr, &diagnostics, error, sizeof(error)) == -2);
        std::vector<float> invalid((const float*)mic.bytes, (const float*)mic.bytes + frames);
        invalid[0] = NAN;
        assert(mic_echo_filter_process(invalid.data(), (const float*)ref.bytes,
            frames, out.data(), 0, running, nullptr, &diagnostics, error, sizeof(error)) == -1);
        const CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        for (int pass = 0; pass < 2; ++pass) {
            const int result = mic_echo_filter_process((const float*)mic.bytes, (const float*)ref.bytes,
                frames, pass ? repeated.data() : out.data(), 1, running, nullptr,
                &diagnostics, error, sizeof(error));
            if (result) { fprintf(stderr, "%s\n", error); return 1; }
        }
        for (uint32_t i = 0; i < frames; ++i) {
            assert(std::isfinite(out[i]) && out[i] == repeated[i]);
        }
        // A sustained decaying tone with zero playback must pass sample-exactly,
        // including a tail far below speech activity thresholds and a partial hop.
        std::vector<float> tone(32003), zero(tone.size(), 0), passed(tone.size(), NAN);
        for (size_t i = 0; i < tone.size(); ++i)
            tone[i] = .2f * std::exp(-5.0 * i / tone.size()) * std::sin(2 * 3.141592653589793 * 220 * i / 16000);
        assert(mic_echo_filter_process(tone.data(), zero.data(), (uint32_t)tone.size(),
            passed.data(), 2, running, nullptr, &diagnostics, error, sizeof(error)) == 0);
        assert(tone == passed);
        NSData* result = [NSData dataWithBytes:out.data() length:frames * sizeof(float)];
        assert([result writeToFile:[NSString stringWithUTF8String:argv[3]] atomically:YES]);
        printf("{\"frames\":%u,\"secondsPerPass\":%.4f,\"delaySamples\":%d,\"delayConfidence\":%.3f}\n",
            frames, (CFAbsoluteTimeGetCurrent() - start) / 2, diagnostics.delay_samples, diagnostics.delay_confidence);
    }
}
