// HP_MIC_NKF_MODEL_DIR=/compiled binary mic16.f32 reference16.f32 out.f32
#import <Foundation/Foundation.h>
#include "../native/ios_mic_nkf.h"
#include <cassert>
#include <cmath>
#include <limits>
#include <vector>
static bool running(uint32_t) { return false; }
static bool cancelled(uint32_t) { return true; }
static int last_progress;
static void progress(int value) { last_progress = value; }
static bool cancel_during(uint32_t) { return last_progress >= 5; }
int main(int argc, const char** argv) {
    @autoreleasepool {
        assert(argc == 4);
        NSData* mic = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        NSData* ref = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[2]]];
        assert(mic.length && mic.length % 4 == 0 && mic.length == ref.length);
        const uint32_t frames = (uint32_t)mic.length / 4;
        std::vector<float> result(frames), again(frames);
        char error[512] = {};
        int delay = 0; float confidence = 0;
        auto run = [&](const float* m, const float* r, float* out, bool (*stop)(uint32_t)) {
            return mic_nkf_process(m, r, frames, out, 1, stop, progress,
                &delay, &confidence, error, sizeof(error));
        };
        assert(run((const float*)mic.bytes, (const float*)ref.bytes, result.data(), cancelled) == -2);
        auto invalid = std::vector<float>((const float*)mic.bytes, (const float*)mic.bytes + frames);
        invalid[3] = std::numeric_limits<float>::quiet_NaN();
        assert(run(invalid.data(), (const float*)ref.bytes, result.data(), running) == -1);
        std::vector<float> note(8197), zero(note.size()), clean(note.size());
        for (size_t i = 0; i < note.size(); ++i)
            note[i] = .1f * expf(-4.f * i / 16000.f) * sinf(2.f * M_PI * 220 * i / 16000.f);
        assert(mic_nkf_process(note.data(), zero.data(), (uint32_t)note.size(), clean.data(),
            0, running, nullptr, nullptr, nullptr, error, sizeof(error)) == 0);
        float passthrough = 0;
        for (size_t i = 0; i < note.size(); ++i) passthrough = std::max(passthrough, fabsf(note[i] - clean[i]));
        assert(passthrough < 2e-6);
        last_progress = 0;
        assert(run((const float*)mic.bytes, (const float*)ref.bytes, result.data(), cancel_during) == -2);
        const CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        for (int pass = 0; pass < 2; ++pass) {
            if (run((const float*)mic.bytes, (const float*)ref.bytes, pass ? again.data() : result.data(), running)) {
                fprintf(stderr, "%s\n", error); return 1;
            }
            assert(last_progress == 100);
        }
        float difference = 0;
        for (uint32_t i = 0; i < frames; ++i) {
            assert(std::isfinite(result[i]));
            difference = std::max(difference, fabsf(result[i] - again[i]));
        }
        assert(difference < 1e-6);
        assert([[NSData dataWithBytes:result.data() length:frames * 4]
            writeToFile:[NSString stringWithUTF8String:argv[3]] atomically:YES]);
        printf("{\"frames\":%u,\"delaySamples\":%d,\"delayConfidence\":%.6f,\"secondsPerPass\":%.4f,\"passthroughMaxError\":%.9f,\"repeatMaxDifference\":%.9f}\n",
            frames, delay, confidence, (CFAbsoluteTimeGetCurrent() - start) / 2, passthrough, difference);
    }
}
