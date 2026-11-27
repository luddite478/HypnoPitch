// Release host check of the production echo-only adapter. No audio upload.
// HP_MIC_ECHO_MODEL_DIR=/path binary mic.f32 ref.f32 out.f32
#import <Foundation/Foundation.h>
#include "../native/ios_mic_echo_only.h"
#include <cassert>
#include <cmath>
#include <vector>
static bool cancelled(uint32_t) { return true; }
static bool running(uint32_t) { return false; }
static int cancel_checks = 0;
static bool cancel_during(uint32_t) { return ++cancel_checks > 3; }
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
        assert(mic_echo_only_process((const float*)mic.bytes, (const float*)ref.bytes,
            frames, out.data(), 0, cancelled, nullptr, &diagnostics, error, sizeof(error)) == -2);
        assert(mic_echo_only_process((const float*)mic.bytes, (const float*)ref.bytes,
            frames, out.data(), 0, cancel_during, nullptr, &diagnostics, error, sizeof(error)) == -2);
        std::vector<float> invalid((const float*)mic.bytes, (const float*)mic.bytes + frames);
        invalid[0] = NAN;
        assert(mic_echo_only_process(invalid.data(), (const float*)ref.bytes,
            frames, out.data(), 0, running, nullptr, &diagnostics, error, sizeof(error)) == -1);
        const CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        for (int pass = 0; pass < 2; ++pass) {
            const int result = mic_echo_only_process((const float*)mic.bytes, (const float*)ref.bytes,
                frames, pass ? repeated.data() : out.data(), 1, running, nullptr,
                &diagnostics, error, sizeof(error));
            if (result) { fprintf(stderr, "%s\n", error); return 1; }
        }
        for (uint32_t i = 0; i < frames; ++i) {
            assert(std::isfinite(out[i]) && out[i] == repeated[i]);
        }
        NSData* result = [NSData dataWithBytes:out.data() length:frames * sizeof(float)];
        assert([result writeToFile:[NSString stringWithUTF8String:argv[3]] atomically:YES]);
        printf("{\"frames\":%u,\"secondsPerPass\":%.4f,\"delaySamples\":%d,\"delayConfidence\":%.3f}\n",
            frames, (CFAbsoluteTimeGetCurrent() - start) / 2, diagnostics.delay_samples, diagnostics.delay_confidence);
    }
}
