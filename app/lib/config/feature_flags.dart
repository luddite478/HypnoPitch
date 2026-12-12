/// Centralized app feature flags.
///
/// Keep microphone integration hidden by default while integration stabilizes.
const bool enableMicrophoneIntegration = false;

/// Microphone-to-cell recording, independent of the legacy recording layers.
const bool enableMicSampleRecording =
    bool.fromEnvironment('MIC_SAMPLE_RECORDING', defaultValue: true);

/// Launch directly into the editor and use the single-screen controls.
const bool simpleSequencerUi =
    bool.fromEnvironment('SIMPLE_SEQUENCER_UI', defaultValue: true);

/// Use the matte pads and compact action dialogs in the single-screen editor.
const bool softPadSequencerUi = simpleSequencerUi &&
    bool.fromEnvironment('SOFT_PAD_SEQUENCER_UI', defaultValue: true);
