# Build and install the microphone experiments yourself

For a device containing user projects, follow the
[safe update and verification rules](../current_status.md#build-installation-and-data-rules).
Use a signed build and an in-place device update. Do not use `flutter install`,
uninstall the app or enable `CLEAR_STORAGE`; preserve and verify the audio assets
as well as the project index.

Current processing experiment label: **mic-neural-11**. The focused build offers
**DTLN 512**, **NKF → Vocals**, and **No processing** on both platforms. Current source has column **MIC / REC**
controls, a **SETTINGS** overlay, continuous Song recording with section anchors,
and layer/master **GAIN / DIST** playback controls. The latest source also
renames **KEY** to **PITCH** and places **RVB** after **GAIN / DIST**. The app's general
version remains 1.1.7 (35).

There is no fixed 30-second take/section guard in current source. Capture and
long scratch audio use disk-backed storage; free space and engine/RIFF resources
still matter. Long NKF → Vocals takes can be slow to process on Redmi.

For the Loop comparison, choose **MIC → SETTINGS → LOOP RECORDING → Overdub**.
Record a take, stop REC, then record another over the same column. Every pass recorded while REC stays on is retained and added when the take
finishes, including partial passes. Later silent loops do not erase earlier
singing. New passes become audible after Stop and processing. **Overwrite** remains available and is the initial default. While
playing, the prepared overdub switches in at a loop boundary. Undo restores the
previous column. Overdub produces one mixed column sample; individual prior cell
settings become part of its audio, while layer effects remain adjustable.

## Android build

Android offers the same three microphone choices as iPhone. DTLN uses the original
author's two TFLite models. NKF → Vocals runs the pinned NKF gain network and original MDX Vocals
ONNX model through ONNX Runtime; it uses the same algorithm and weights as the
iPhone Core ML path, but the Android audio route and runtime differ. On the
Redmi Note 8, one Vocals model chunk takes about 27 seconds with NNAPI, so a
long take can take several minutes to process. Rebuild the
vendored SunVox hooks and sign with the existing
`android/key.properties` setup before installing:

```sh
cd app/native/sunvox_lib/sunvox_lib/make
make clean
make -j8 TARGET_ARCH=arm64 TARGET_OS=linux_android16 MAKE_DYNAMIC_LIB=true STYPE=PS_STYPE_FLOAT32
make install TARGET_ARCH=arm64 TARGET_OS=linux_android16 MAKE_DYNAMIC_LIB=true STYPE=PS_STYPE_FLOAT32
make clean
make -j8 TARGET_ARCH=x86_64 TARGET_OS=linux_android16 MAKE_DYNAMIC_LIB=true STYPE=PS_STYPE_FLOAT32
make install TARGET_ARCH=x86_64 TARGET_OS=linux_android16 MAKE_DYNAMIC_LIB=true STYPE=PS_STYPE_FLOAT32
cd ../../../../
python3 tools/fetch_android_mic_models.py
flutter build apk --release --flavor prod --target-platform android-arm64 --no-pub
adb install -r build/app/outputs/flutter-apk/app-prod-release.apk
adb shell am start -n com.hypnopitch.app/.MainActivity
```

On a fresh checkout, prepare the local model exports before running the build
commands. See [Android microphone model inputs](../../assets/mic_models/README.md).

The release keeps application ID `com.hypnopitch.app` and uses the configured
release signing key. `adb install -r` preserves app data if the installed
signature matches. On MIUI, enable **Install via USB** in Developer options and
approve the install prompt if ADB reports `INSTALL_FAILED_USER_RESTRICTED`.
The agent can operate that normal installer confirmation when USB input control
is available; an ADB cancellation does not necessarily require user intervention.
On the tested Redmi Note 8 (MIUI 12.5.3), also enable **USB debugging
(Security settings)**. MIUI previously canceled both streamed and pushed ADB
installs despite **Install via USB** being on. After the additional security
setting was enabled and the phone was ready, `adb install -r` succeeded. If
MIUI cancels a future update, copy the signed APK to Downloads and open it in
the phone's File Manager; use **Update**, never uninstall.

For a quick comparison on the phone, use three empty columns. Select a cell in
the first, tap **MIC**, open **SETTINGS**, and choose DTLN 512. Record a short
vocal phrase with normal speaker playback, then repeat in the other two columns
with NKF → Vocals and No processing. Listen to each saved cell for retained instruments,
voice body, held notes, and quiet tails. A failed cleanup reports an error and leaves the previous
cell intact; switching to No processing can help distinguish processing from
capture/route problems. Start with short takes for NKF → Vocals while comparing
voice body, timing, held notes, and quiet tails against the iPhone.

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
app and retain its data. Model preparation downloads and verifies the pinned
models and compiles the local NKF source package. On a fresh checkout, restore
`native/models/NKFGain.mlpackage` from a local copy matching
`ios/NeuralMicModels/manifest.json` before running the fetch script. To regenerate
the package from the pinned checkpoint, use `tools/export_mic_nkf_model.py` with
PyTorch and coremltools and check its output hashes against the manifest.

The SunVox rebuild is required after pulling the Song microphone changes: the
Xcode build phase links the prebuilt `ios/libsunvox.a`. It does not compile the
vendored engine sources. `MAKE_IOS_DEVICE` now copies its rebuilt device archive
to that linked path. The pass-boundary, section-boundary, and cell hooks must be
present in it. For simulator builds, rebuild with `MAKE_IOS` instead; that script
replaces `libsunvox.a` with the simulator archive.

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
python3 tools/export_mic_aec14_frontend.py
python3 tools/fetch_mic_neural_model.py --profile all
flutter run --release -d YOUR_IPHONE_ID
```

To return to the focused three-choice build, prepare with `--profile focused` (also the
script's default) and rebuild. The local selection is kept under `.dart_tool`;
no source edits or clean build are needed. The focused app contains four compiled
model resources: both DTLN parts, NKF gain and MDX VOCALS. It is about **313.7 MB**
uncompressed versus **334.0 MB** previously, excluding user recordings and caches.

## Try the selected modes

1. Open the sequencer, select a cell and press **MIC** next to **SELECT SAMPLE**.
   MIC selects the whole column with a soft borderless highlight. Tap anywhere in
   another column to change the destination. The tapped cell's sample remains
   selected for VOL/PITCH/PAN, with a white outline over the MIC column tint and
   the same row-column indicator as SAMPLE mode. Selecting it does not change the recording start
   away from the playhead. During REC, vertical grid scrolling stays available
   while edits and section/layer changes remain locked.
   After the first setup, SAMPLE and MIC reuse the prepared audio graph while
   this sequencer screen stays foreground; the phone may keep showing its
   microphone privacy indicator in SAMPLE mode. Opening Library/Settings or
   leaving the app releases that graph.
2. Open **SETTINGS** and select **DTLN 512** or **NKF → Vocals**, then close it.
3. While stopped, press **REC** to arm, then main **Play**. If playback is already
   running, press **REC** to start at the current playhead row in that column.
   Stopped recording begins at the section start. The fill follows the current
   step bar around the loop; its microphone marker stays at the punch-in row.
   Neither focused option needs a
   quiet calibration loop.
4. REC stays on across loop boundaries. Press **REC** again to save while
   playback continues, or main Stop to stop both. Loop mode keeps one circular
   tape at the original punch-in row: new audio replaces the positions it reaches
   and preserves the rest. Overwrite joins use a short crossfade. Cleanup runs after REC is off; only
   one sample is assigned directly to the project cell. No take-library entry or
   duplicate audio copy is created. Wait for processing before recording another take. **SAMPLE** returns to
   sample mode.

Existing samples in the destination column stay silent during REC and cleanup.
When the new audio is ready, overlapping placed cells are replaced, including an
older long take whose tail covers the recorded path. Other columns keep playing,
even when they use the same sample. The source audio files remain available to
other cells and undo. Rebuild the vendored SunVox device library before installing
this update; its render hooks now stop/suppress voices by column.

In **Song mode**, capture continues through subsequent sections. One sample is
saved per section including all repeats, in the selected column. The first sample
starts at the live punch-in row (or section start when stopped); later sections
start at their first step.
REC-off or Stop saves finished sections and the current partial section. Cleanup runs after
capture; Song playback triggers each long section sample once. The current
30-second limit applies to each section including its repeats. Keep enough free
sample-bank slots for every remaining section.

NKF alone cancels against the playback reference. NKF → Vocals adds the existing
music vocal separator afterward. DTLN 512 remains the startup default; the older
comparison modes can be restored with the all profile. Recording backing stays at 0 dB by default,
with no microphone monitoring. Test at your normal handheld position and volume;
movement tolerance and musical quality still need your listening verdict.

## What is included

- NKF's 5302-parameter gain network uses a local real-valued float32 Core
  ML source package in `native/models/NKFGain.mlpackage`. The model script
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

## Current implementation handoff

The single [microphone implementation and handoff](microphone_recording_status.md)
records current behavior, installed-build evidence, architecture and verification
limits. It supersedes the old dated deployment summary previously here. Both
known bugs (worker sample-pitch ownership and cancelled Android WAV cleanup) are
documented there and explicitly deferred by the user. This guide contains build
commands; it is not a separate source of current implementation status.
