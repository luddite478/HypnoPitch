# Build and install the microphone experiments yourself

Current processing experiment label: **mic-neural-11**. The focused build includes
only **DTLN 512** and **NKF → Vocals**. Current source has cell **MIC / REC**
controls, a **SETTINGS** overlay, continuous Song recording split per section,
and layer/master **GAIN / DIST** playback controls. The latest source also
renames **KEY** to **PITCH** and places **RVB** after **GAIN / DIST**. The app's general
version remains 1.1.7 (35).

## Build and install

Use your Mac with Flutter, Xcode, and an iPhone running iOS 17 or later. From
the repository root:

```sh
cd app
(cd native/sunvox_lib/sunvox_lib/make && bash MAKE_IOS_DEVICE)
flutter pub get
python3 tools/fetch_mic_neural_model.py
flutter devices
flutter run --release -d YOUR_IPHONE_ID
```

Replace `YOUR_IPHONE_ID` with the physical iPhone identifier from `flutter devices`.
The final command builds, signs and installs using the project's configured
development team. Keep the existing bundle identifier to update your installed
app and retain its data. Model preparation downloads/checks the existing pinned
models and compiles NKF's bundled source package. Normal builds need standard
Python and Xcode; **no PyTorch or coremltools installation is required**.

The SunVox rebuild is required after pulling the Song microphone changes: the
Xcode build phase only selects/copies the prebuilt library. It does not compile
the vendored engine sources. The section-boundary and one-shot-cell hooks must
be present in that library. For simulator builds, rebuild with `MAKE_IOS` instead.

If Xcode reports a signing/account problem, open `ios/Runner.xcworkspace`, select
Runner → Signing & Capabilities, choose your development team and enable automatic
signing. Then rerun the Flutter command. The source currently has team
`25C7582VCX`; use the team available to your account if building on another setup.

For a build without installing, use `flutter build ios --release --no-pub`.
The local verification used `--no-codesign` as well; that unsigned artifact must
be signed before installing, so use `flutter run` above for your phone.

## Restore all experiments

All implementations, model IDs and download pins remain in the codebase. Existing
cached weights stay in `ios/NeuralMicModels`; the Xcode build copies only the
selected profile into the app and removes stale bundled weights. From `app`:

```sh
python3 tools/fetch_mic_neural_model.py --profile all
flutter run --release -d YOUR_IPHONE_ID
```

To return to the two-option build, prepare with `--profile focused` (also the
script's default) and rebuild. The local selection is kept under `.dart_tool`;
no source edits or clean build are needed. The focused app contains four compiled
model resources: both DTLN parts, NKF gain and MDX VOCALS. It is about **313.7 MB**
uncompressed versus **334.0 MB** previously, excluding user recordings and caches.

## Try the selected modes

1. Open the sequencer, select one destination cell and press **MIC** next to
   **SELECT SAMPLE** while stopped.
2. Open **SETTINGS** and select **DTLN 512** or **NKF → Vocals**, then close it.
3. Press **REC** to arm, then the main **Play** button. Record your
   voice immediately. **Neither option asks for a quiet calibration loop.**
4. Stop to save, or let the current loop finish recording. The take uses the
   existing sample-bank/cell/Microphone library flow. **REC** arms another take;
   **SAMPLE** returns to sample mode.

In **Song mode**, capture continues through subsequent sections. One sample is
saved per section including all repeats, on the first step of the selected column.
Stop saves finished sections and the current partial section. Cleanup runs after
capture; Song playback triggers each long section sample once. The current
30-second limit applies to each section including its repeats. Keep enough free
sample-bank slots for every remaining section.

NKF alone cancels against the playback reference. NKF → Vocals adds the existing
music vocal separator afterward. DTLN 512 remains the startup default; the older
comparison modes can be restored with the all profile. Recording backing stays at 0 dB by default,
with no microphone monitoring. Test at your normal handheld position and volume;
movement tolerance and musical quality still need your listening verdict.

## What is included

- NKF's 5302-parameter gain network is bundled as a small real-valued float32 Core
  ML source package in `native/models/NKFGain.mlpackage`. The normal model script
  checks its hashes and compiles it into `ios/NeuralMicModels/NKFGain.mlmodelc`.
- The iPhone runs native FFT/adaptive filtering plus Core ML on the recording
  worker. It does not run Python, download models at runtime or upload recordings.
- NKF operates at 16 kHz. The combined option runs VOCALS at 44.1 kHz after
  resampling; the original upper bandwidth is not recovered.
- A common internal model-input scale 0.1 is undone on output. This is the
  stabilized experimental variant used in the offline comparisons, not physical
  playback attenuation. Unstable/nonfinite results produce an error instead of
  publishing a blown-up or silently substituted sample.
- Every take starts fresh adaptive/recurrent state. Cancellation checks run
  between processing blocks; all processing is outside the audio callbacks.

## Verification and limits

Native checks pass for zero-reference decaying-note/tail passthrough, partial-hop
length, fresh-state repeat, invalid input, early/during-processing cancellation
and a fresh successful run afterward. On identical saved singing/speech inputs,
native output matches the pinned PyTorch reference at over 131 dB SNR (maximum
sample error 4.77e-7). Their delay estimates were 175 / 174 samples at 16 kHz.
The native NKF → production MDX chain returns finite, exact-length output.
Flutter analysis and all four microphone transport tests pass. An unsigned iOS
release build passes, and the built app contains the compiled NKF model and its
license. This verifies compilation/packaging without installing on the phone.

The native GCC uses a power-of-two FFT and the upstream nonnegative-delay/1 ms
allowance. Its grid can differ slightly from Python's arbitrary-length GCC;
parity checks therefore use the same reported delay and exact input boundaries.
Older offline packs had a few extra milliseconds of reference history before
their cropped input. The current evaluator treats each interval as a standalone
capture, matching the native boundary convention.

These checks establish implementation parity, not a successful vocal-isolation
or normal-movement result. At the user's later request, the agent also built and
signed r10, installed it over the existing iPhone app, and launched it normally
with diagnostics disabled. Existing project files were verified present. No NKF
recording benchmark or quality test was run on the phone; processing speed,
route recovery and subjective recording quality remain to test. The commands
above remain available for rebuilding/installing future changes yourself.

For conversion work only, `tools/export_mic_nkf_model.py` reproduces the source
package from the pinned official checkpoint using PyTorch/coremltools. It prints
the new package hashes; review and update the NKF manifest after re-exporting.
`tool_tests/mic_nkf_model_test.mm` and `tool_tests/mic_nkf_parity_test.py` reproduce
the native/model checks with local 16 kHz float32 microphone/reference inputs.

## Current installed build (2026-11-05)

The latest signed release was installed over the existing iPhone app and launched
successfully with cell MIC/REC controls, Song section capture and gain/distortion.
The subsequent PITCH label and GAIN → DIST → RVB button order have passed UI
checks but are not installed yet. Diagnostic processing metadata still uses
`mic-neural-11`; it is not a unique UI build identifier.

The focused package contains only the four selected compiled model resources.
Profile/restoration checks pass. Phone listening checks remain deferred; see the
[current status and verification checklist](microphone_recording_status.md).
