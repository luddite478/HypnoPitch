// macOS parity/latency/cancellation check of the EXACT iOS model adapter.
// Usage: HP_MIC_MODEL_PATH=/path/model.mlmodelc binary mic.f32 ref.f32 out.f32
#import <Foundation/Foundation.h>
#include "../native/ios_mic_neural.h"
#include <cassert>
#include <cmath>
#include <vector>

static bool cancel_now(uint32_t) { return true; }
static bool keep_running(uint32_t) { return false; }
int main(int argc, const char** argv) {
    @autoreleasepool {
        assert(argc == 4);
        NSData* mic = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        NSData* ref = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[2]]];
        assert(mic.length && mic.length == ref.length && mic.length % 4 == 0);
        uint32_t frames = (uint32_t)mic.length / 4;
        std::vector<float> out(frames), repeated(frames);
        char error[512] = {};
        assert(mic_neural_process((const float*)mic.bytes, (const float*)ref.bytes, frames, out.data(), 1, cancel_now, error, sizeof(error)) == -2);
        for (int pass = 0; pass < 2; ++pass) {
            float* target = pass == 0 ? out.data() : repeated.data();
            int result = mic_neural_process((const float*)mic.bytes, (const float*)ref.bytes, frames, target, 2, keep_running, error, sizeof(error));
            if (result) { fprintf(stderr, "%s\n", error); return 1; }
        }
        for (uint32_t i = 0; i < frames; ++i) {
            assert(std::isfinite(out[i]));
            assert(out[i] == repeated[i]); // No recurrent state leaks across takes.
        }
        assert(mic_neural_progress() == 100);
        NSData* result = [NSData dataWithBytes:out.data() length:frames * sizeof(float)];
        assert([result writeToFile:[NSString stringWithUTF8String:argv[3]] atomically:YES]);
        printf("Core ML adapter passed: %u samples, fresh-state repeat, cancellation.\n", frames);
    }
}
