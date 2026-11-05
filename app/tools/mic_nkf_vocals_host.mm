// Offline research helper: production resampler + production MDX adapter.
#import <Foundation/Foundation.h>
#include "../native/mic_neural_audio.h"
#include "../native/ios_mic_vocals.h"
#include <cstdio>

static bool running(uint32_t) { return false; }

int main(int argc, const char** argv) {
    @autoreleasepool {
        if (argc != 3) { fprintf(stderr, "Usage: helper input16k.f32 output44k1.f32\n"); return 1; }
        NSData* data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        if (!data.length || data.length % sizeof(float)) return 1;
        auto input = mic_neural_resample((const float*)data.bytes, (uint32_t)(data.length / 4), 16000, 44100);
        std::vector<float> output(input.size());
        char error[512] = {};
        if (mic_vocals_process(input.data(), (uint32_t)input.size(), output.data(),
                0, running, nullptr, error, sizeof(error))) {
            fprintf(stderr, "%s\n", error); return 1;
        }
        for (float x : output) if (!std::isfinite(x)) return 1;
        NSData* result = [NSData dataWithBytes:output.data() length:output.size() * sizeof(float)];
        if (![result writeToFile:[NSString stringWithUTF8String:argv[2]] atomically:YES]) return 1;
        printf("{\"sampleRate\":44100,\"frames\":%zu}\n", output.size());
    }
}
