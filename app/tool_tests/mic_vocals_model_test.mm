// Production 44.1 kHz vocal separator: finite/length, reset, cancel, and parity.
// HP_MIC_VOCAL_MODEL_DIR=/compiled binary mono44100.f32 out.f32
#import <Foundation/Foundation.h>
#include "../native/ios_mic_vocals.h"
#include <cassert>
#include <cmath>
#include <vector>
static bool cancelled(uint32_t) { return true; }
static bool running(uint32_t) { return false; }
static int checks = 0;
static bool cancel_during(uint32_t) { return ++checks > 270; }
int main(int argc, const char** argv) {
    @autoreleasepool {
        assert(argc == 3);
        NSData* input = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        assert(input.length && input.length % 4 == 0);
        const uint32_t frames = (uint32_t)input.length / 4;
        std::vector<float> out(frames, NAN), again(frames, NAN);
        char error[512] = {};
        assert(mic_vocals_process((const float*)input.bytes, frames, out.data(), 0, cancelled, nullptr, error, sizeof(error)) == -2);
        std::vector<float> invalid((const float*)input.bytes, (const float*)input.bytes + frames);
        invalid[0] = NAN;
        assert(mic_vocals_process(invalid.data(), frames, out.data(), 0, running, nullptr, error, sizeof(error)) == -1);
        const CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        for (int pass = 0; pass < 2; ++pass) {
            const int result = mic_vocals_process((const float*)input.bytes, frames, pass ? again.data() : out.data(), 1, running, nullptr, error, sizeof(error));
            if (result) { fprintf(stderr, "%s\n", error); return 1; }
        }
        double difference = 0;
        for (uint32_t i = 0; i < frames; ++i) {
            assert(std::isfinite(out[i]));
            difference = std::max(difference, (double)fabsf(out[i] - again[i]));
        }
        assert(difference < 0.00001); // Stateless model, stable GPU precision.
        assert(mic_vocals_process((const float*)input.bytes, frames, again.data(), 2, cancel_during, nullptr, error, sizeof(error)) == -2);
        const int recovered = mic_vocals_process((const float*)input.bytes, frames, again.data(), 3, running, nullptr, error, sizeof(error));
        if (recovered) { fprintf(stderr, "%s\n", error); return 1; }
        for (uint32_t i = 0; i < frames; ++i) assert(fabsf(out[i] - again[i]) < 0.00001f);
        NSData* result = [NSData dataWithBytes:out.data() length:frames * 4];
        assert([result writeToFile:[NSString stringWithUTF8String:argv[2]] atomically:YES]);
        printf("{\"frames\":%u,\"threePassAndCancelSeconds\":%.3f,\"maxRepeatDifference\":%.9f}\n", frames, CFAbsoluteTimeGetCurrent() - start, difference);
    }
}
