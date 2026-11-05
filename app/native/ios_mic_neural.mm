#import <CoreML/CoreML.h>
#import <TargetConditionals.h>
#include "ios_mic_neural.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

static MLModel* s_model; // Owned exclusively by the mic worker; reused between takes.
static std::atomic<int> s_progress{0};
int mic_neural_progress() { return s_progress.load(std::memory_order_relaxed); }

static int error_result(NSString* message, char* error, size_t size) {
    snprintf(error, size, "%s", message.UTF8String ?: "Neural voice cleanup failed.");
    return -1;
}

int mic_neural_process(const float* mic, const float* reference, uint32_t frames,
                       float* output, uint32_t generation,
                       bool (*cancelled)(uint32_t), char* error, size_t error_size) {
    @autoreleasepool {
        s_progress.store(0);
        if (!frames || !mic || !reference || !output)
            return error_result(@"Empty neural microphone input.", error, error_size);
        if (@available(iOS 17.0, macOS 14.0, *)) {} else {
            return error_result(@"Neural mic test requires iOS 17 or later.", error, error_size);
        }
        if (cancelled(generation)) return -2;
        NSError* failure = nil;
        if (!s_model) {
            NSURL* url = [[NSBundle mainBundle] URLForResource:@"localvqe-v1.3-4.8M-256ms"
                withExtension:@"mlmodelc" subdirectory:@"NeuralMicModels"];
            // Used only by the desktop parity test, never a network download.
#if !TARGET_OS_IPHONE
            const char* override_path = getenv("HP_MIC_MODEL_PATH");
            if (override_path) url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:override_path]];
#endif
            if (!url) return error_result(@"Neural microphone model is missing from this build.", error, error_size);
            MLModelConfiguration* config = [MLModelConfiguration new];
            config.computeUnits = MLComputeUnitsCPUOnly;
            s_model = [MLModel modelWithContentsOfURL:url configuration:config error:&failure];
            if (!s_model) return error_result(failure.localizedDescription, error, error_size);
        }
        NSDictionary<NSString*, MLFeatureDescription*>* inputs = s_model.modelDescription.inputDescriptionsByName;
        NSArray<NSNumber*>* shape = inputs[@"mic"].multiArrayConstraint.shape;
        if (![shape isEqual:inputs[@"ref"].multiArrayConstraint.shape])
            return error_result(@"Neural microphone model input mismatch.", error, error_size);
        MLMultiArray* mic_array = [[MLMultiArray alloc] initWithShape:shape dataType:MLMultiArrayDataTypeFloat32 error:&failure];
        MLMultiArray* ref_array = [[MLMultiArray alloc] initWithShape:shape dataType:MLMultiArrayDataTypeFloat32 error:&failure];
        const uint32_t chunk = 4096, delay = 256;
        if (!mic_array || !ref_array || mic_array.count != chunk || ref_array.count != chunk)
            return error_result(@"Unsupported neural microphone chunk shape.", error, error_size);
        NSMutableDictionary<NSString*, MLFeatureValue*>* features = [NSMutableDictionary new];
        features[@"mic"] = [MLFeatureValue featureValueWithMultiArray:mic_array];
        features[@"ref"] = [MLFeatureValue featureValueWithMultiArray:ref_array];
        NSMutableArray<NSString*>* states = [NSMutableArray new];
        for (NSString* key in inputs) {
            if (![key hasPrefix:@"in_"]) continue;
            MLMultiArray* state = [[MLMultiArray alloc] initWithShape:inputs[key].multiArrayConstraint.shape
                dataType:MLMultiArrayDataTypeFloat32 error:&failure];
            if (!state) return error_result(failure.localizedDescription, error, error_size);
            memset(state.dataPointer, 0, state.count * sizeof(float));
            features[key] = [MLFeatureValue featureValueWithMultiArray:state];
            [states addObject:key];
        }
        if (states.count != 33) return error_result(@"Unsupported neural microphone state schema.", error, error_size);
        const uint32_t padded = ((frames + delay + chunk - 1) / chunk) * chunk;
        for (uint32_t base = 0; base < padded; base += chunk) {
            @autoreleasepool {
                if (cancelled(generation)) return -2;
                float* m = (float*)mic_array.dataPointer;
                float* r = (float*)ref_array.dataPointer;
                for (uint32_t i = 0; i < chunk; ++i) {
                    m[i] = base + i < frames ? mic[base + i] : 0;
                    r[i] = base + i < frames ? reference[base + i] : 0;
                    if (!std::isfinite(m[i]) || !std::isfinite(r[i]))
                        return error_result(@"Nonfinite microphone input.", error, error_size);
                }
                MLDictionaryFeatureProvider* provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:features error:&failure];
                id<MLFeatureProvider> result = provider ? [s_model predictionFromFeatures:provider error:&failure] : nil;
                if (!result) return error_result(failure.localizedDescription, error, error_size);
                for (NSString* key in states) {
                    NSString* output_key = [@"out_" stringByAppendingString:[key substringFromIndex:3]];
                    MLFeatureValue* state = [result featureValueForName:output_key];
                    if (!state.multiArrayValue) return error_result(@"Missing neural microphone state.", error, error_size);
                    features[key] = state;
                }
                MLMultiArray* enhanced = [result featureValueForName:@"enhanced"].multiArrayValue;
                if (!enhanced || enhanced.count != chunk)
                    return error_result(@"Invalid neural microphone output.", error, error_size);
                for (uint32_t i = 0; i < chunk; ++i) {
                    const uint32_t index = base + i;
                    if (index < delay || index >= frames + delay) continue;
                    const float value = enhanced[i].floatValue; // Handles tensor strides.
                    if (!std::isfinite(value)) return error_result(@"Nonfinite neural microphone output.", error, error_size);
                    output[index - delay] = value;
                }
                s_progress.store((int)(100ull * (base + chunk) / padded), std::memory_order_relaxed);
            }
        }
        return cancelled(generation) ? -2 : 0;
    }
}
