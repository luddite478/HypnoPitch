#import <Foundation/Foundation.h>
#include "../native/mic_calibration_comparison.h"
#include <cassert>
#include <limits>

static bool running(uint32_t) { return false; }
static bool cancelled(uint32_t) { return true; }

static void check_file(NSString* directory, NSString* filename,
                       const float* expected, uint32_t frames) {
    NSData* data = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:filename]];
    assert(data.length == frames * sizeof(float));
    assert(memcmp(data.bytes, expected, data.length) == 0);
}

int main() {
    @autoreleasepool {
        NSString* directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        // Distinct ramps expose off-by-one crops and accidentally included quiet
        // calibration frames. Peaks above full scale must survive byte-exactly.
        std::vector<float> mic(12001), subtraction(mic.size()), input(9103), vocals(11028);
        for (size_t i = 0; i < mic.size(); ++i) { mic[i] = i * .001f; subtraction[i] = -mic[i]; }
        for (size_t i = 0; i < input.size(); ++i) input[i] = i * .002f;
        for (size_t i = 0; i < vocals.size(); ++i) vocals[i] = i * .003f;
        const MicCalibrationComparisonWindow w{6001, 3773, 5513, 3466, 1925};
        MicCalibrationDiagnostics d;
        d.active = true; d.shift = -5; d.correlation = 1;
        assert(mic_calibration_export_comparison(directory, mic, subtraction, input, vocals, w, d, 2, 0, running));
        check_file(directory, @"raw_voice_48k.f32", mic.data() + w.begin48, w.frames48);
        check_file(directory, @"subtraction_48k.f32", subtraction.data() + w.begin48, w.frames48);
        check_file(directory, @"vocals_input_44k1.f32", input.data() + w.begin44 - w.input_offset44, w.frames44);
        check_file(directory, @"vocals_unscaled_44k1.f32", vocals.data() + w.begin44, w.frames44);
        NSString* manifest = [directory stringByAppendingPathComponent:@"comparison.json"];
        NSDictionary* report = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:manifest] options:0 error:nil];
        assert([report[@"frames48k"] unsignedIntValue] == w.frames48);
        assert([report[@"frames44k1"] unsignedIntValue] == w.frames44);
        assert(![report[@"normalized"] boolValue] && ![report[@"faded"] boolValue]);
        assert([report[@"publishedOutputGain"] floatValue] == 2);
        // Invalid/cancelled replacement must not leave a stale success manifest.
        assert(!mic_calibration_export_comparison(directory, mic, subtraction, input, vocals, w, d, 2, 0, cancelled));
        assert(![[NSFileManager defaultManager] fileExistsAtPath:manifest]);
        auto invalid = w; invalid.input_offset44 = w.begin44 + 1;
        assert(!mic_calibration_export_comparison(directory, mic, subtraction, input, vocals, invalid, d, 2, 0, running));
        invalid = w; invalid.frames48 = (uint32_t)mic.size();
        assert(!mic_calibration_export_comparison(directory, mic, subtraction, input, vocals, invalid, d, 2, 0, running));
        input[w.begin44 - w.input_offset44 + 5] = std::numeric_limits<float>::quiet_NaN();
        assert(!mic_calibration_export_comparison(directory, mic, subtraction, input, vocals, w, d, 2, 0, running));
        assert(![[NSFileManager defaultManager] fileExistsAtPath:manifest]);
        [[NSFileManager defaultManager] removeItemAtPath:directory error:nil];
        puts("Calibration comparison: exact partial crops, MDX context offset, unscaled peaks, metadata, invalid ranges, nonfinite input and cancellation passed.");
    }
}
