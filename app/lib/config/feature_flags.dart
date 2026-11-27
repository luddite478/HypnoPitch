/// Centralized app feature flags.
///
/// Keep microphone integration hidden by default while integration stabilizes.
const bool enableMicrophoneIntegration = false;

/// Microphone-to-cell recording, independent of the legacy recording layers.
const bool enableMicSampleRecording =
    bool.fromEnvironment('MIC_SAMPLE_RECORDING', defaultValue: true);
