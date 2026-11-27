#pragma once
#import <Foundation/Foundation.h>
#include "mic_calibration.h"

// Developer-only, worker-thread export. All ranges describe the SAME voice
// interval. Keep the exact MDX input: resampling a cropped 48 kHz file later
// would change its boundary context and fractional sample phase.
struct MicCalibrationComparisonWindow {
    uint32_t begin48, frames48, begin44, frames44, input_offset44;
};

template<class Allocator>
inline bool mic_calibration_export_comparison(NSString* directory,
    const std::vector<float, Allocator>& mic48, const std::vector<float, Allocator>& subtraction48,
    const std::vector<float, Allocator>& vocal_input44, const std::vector<float, Allocator>& vocals44,
    const MicCalibrationComparisonWindow& w, const MicCalibrationDiagnostics& d,
    float production_gain, uint32_t generation, bool (*cancelled)(uint32_t)) {
    NSFileManager* files = [NSFileManager defaultManager];
    NSString* manifest = [directory stringByAppendingPathComponent:@"comparison.json"];
    // A manifest is the commit marker; never leave an older successful report
    // pointing at partially replaced stage files.
    [files removeItemAtPath:manifest error:nil];
    if (!w.frames48 || !w.frames44 || w.begin44 < w.input_offset44 ||
        (uint64_t)w.begin48 + w.frames48 > mic48.size() ||
        (uint64_t)w.begin48 + w.frames48 > subtraction48.size() ||
        (uint64_t)w.begin44 + w.frames44 > vocals44.size() ||
        (uint64_t)(w.begin44 - w.input_offset44) + w.frames44 > vocal_input44.size() ||
        !std::isfinite(production_gain) || production_gain <= 0 || cancelled(generation)) return false;
    if (![files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]) return false;
    auto save = [&](NSString* name, const float* samples, uint32_t frames) {
        for (uint32_t i = 0; i < frames; ++i) {
            if ((i % 4096) == 0 && cancelled(generation)) return false;
            if (!std::isfinite(samples[i])) return false;
        }
        return (bool)[[NSData dataWithBytes:samples length:(size_t)frames * sizeof(float)]
            writeToFile:[directory stringByAppendingPathComponent:name] atomically:YES];
    };
    if (!save(@"raw_voice_48k.f32", mic48.data() + w.begin48, w.frames48) ||
        !save(@"subtraction_48k.f32", subtraction48.data() + w.begin48, w.frames48) ||
        !save(@"vocals_input_44k1.f32", vocal_input44.data() + w.begin44 - w.input_offset44, w.frames44) ||
        !save(@"vocals_unscaled_44k1.f32", vocals44.data() + w.begin44, w.frames44) ||
        cancelled(generation)) return false;
    NSDictionary* report = @{
        @"schemaVersion": @1, @"revision": @"mic-neural-11",
        @"format": @"little-endian float32 mono", @"normalized": @NO, @"faded": @NO,
        @"frames48k": @(w.frames48), @"frames44k1": @(w.frames44),
        @"voiceBeginFrame48k": @(w.begin48), @"voiceBeginFrame44k1": @(w.begin44),
        @"vocalInputOffsetFrame44k1": @(w.input_offset44),
        // Production MDX adapter returns the same sample count with no codec
        // delay. Difference listening uses this timeline, never a fitted gain.
        @"separatorDelaySamples44k1": @0,
        @"calibrationActive": @(d.active), @"calibrationShift48k": @(d.shift),
        @"calibrationCorrelation": @(d.correlation), @"calibrationGain": @(d.gain),
        @"publishedOutputGain": @(production_gain),
        @"files": @{
            @"raw": @"raw_voice_48k.f32", @"subtraction": @"subtraction_48k.f32",
            @"vocalsInput": @"vocals_input_44k1.f32", @"vocals": @"vocals_unscaled_44k1.f32"
        }
    };
    NSData* json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    return json && [json writeToFile:manifest atomically:YES];
}
