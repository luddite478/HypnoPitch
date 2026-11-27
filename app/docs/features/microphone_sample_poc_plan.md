# iPhone microphone-to-sample proof of concept

Proposed on 2026-11-03 after reviewing the working tree, the earlier microphone attempts, and the current SunVox/Polyend architecture review.

**Start here for current work:** [Microphone recording: current status and next experiments](microphone_recording_status.md) records the end goal, user feedback, built-in speaker versus future headphone paths, and the next tests. This file retains the original plan and early iterations. Conflicting old controls/defaults and unimplemented proposals below are historical, not current requirements. The product should be easy to use; the large model menu is temporary, and calibration earns an optional place only if its quality improvement justifies the extra step.

**Current architecture:** the Apple voice-processing quality gate failed on dense backing. The implementation now follows the [neural microphone experiment](microphone_neural_poc.md): 48 kHz mic and synchronized speaker-reference capture with Apple voice processing off, then local cleanup after recording. Output rate depends on the path: 16 kHz for DTLN/LocalVQE, 44.1 kHz for VOCALS paths, and 48 kHz for filter-only output. Recording backing defaults to 0 dB. Revision 8 also includes one quiet calibration loop followed by a voice loop in Loop mode; its musical-quality verdict is pending.

**Initial Apple demo implementation (2026-11-03, historical):** `ios_mic_recording.mm` supplied a unified AVAudioEngine with voice processing, mic-only mono WAV capture, a native loop-boundary hook, worker loading into an unused sample slot, and audio-side assignment to the selected cell. `MicRecordingState` and `MicRecordingBar` expose the test in the iPhone sequencer. The original checkpoint is `2597e69`. Later model/capture revisions are described in the linked status and experiment documents.

**Current test flow (revised after device feedback):** while stopped, tap **MIC TEST** and allow access; select one grid cell, then press the main **Play** button. Mic enable arms one take, and Play starts capture together with the pattern. The main **Stop** button ends capture and saves/assigns the take. The next **Play** plays the recorded sample with the existing cells, without recording again. If pressed while saving, Play waits for sample publication. **ARM MIC** explicitly arms another take. Capture also ends automatically at the current loop boundary while normal transport continues. Saved takes appear in the sample browser's **Microphone** folder. Stop playback before tapping **MIC ON** to disable the test. Grid edits are temporarily locked during capture/preparation, while the transport Stop button remains available. The demo accepts one take at a time in a loop up to 30 seconds long. `--dart-define=MIC_SAMPLE_RECORDING=false` hides the experiment.

After changing the vendored loop hook, rebuild the device library with `bash MAKE_IOS_DEVICE` in `native/sunvox_lib/sunvox_lib/make` before `./run-ios.sh stage device`. Rebuild the simulator library separately before using a simulator. This experiment is intended for the physical iPhone speaker and built-in mic.

Validation on 2026-11-03: the new Dart files pass analysis; native Objective-C++ syntax checks and `tool_tests/mic_recording_timing_test.cpp` pass; the device SunVox library and release iOS app build successfully. The final release was installed and launched on the connected iPhone SE while preserving app storage. The linked device library SHA-256 is `8df598de7796be873d641fe69f493027d42f29b63ee31ef8ce10d389620569a6`.

Remaining physical checks: voice/music quality with AEC, speaker leakage, timing at the acoustic loop boundary, and repeated record/playback cycles. Host-timestamp cropping is implemented, but device-specific processing/presentation latency has not been measured or calibrated. The demo uses the existing Sampler module-lock path for fresh unreferenced destinations; iOS global slot locks are enabled and the custom transport setters now acquire them. This is a contained demo, not a complete audit of all pre-existing transport/effect callers.

Device check after the transport revision: the iPhone SE reported a running voice-processing engine, 19,680 warmup output frames, another 29,280 frames during playback, and 48,960 received input frames with valid host timestamps (`flags = 7`). SunVox remained playing and advanced to step 4. This check uses an empty in-memory native test project and does not save microphone audio; normal relaunch clears its engine state. Four transport-cycle tests cover one armed take followed by normal playback, deferred Play during sample preparation, cancellation, and explicit rearming.

### First recording-quality iteration (2026-11-03)

The user confirmed that a voice sample records, saves into the cell, and plays with a quarter-note kick. Voice is mostly clean, with a strong opening click and smaller irregular clicks. Read-only analysis of the two saved 48 kHz mono takes (1.8005 and 7.9898 seconds) found no PCM clipping. Both have a strong transient around 22 ms; the longer take also has brief bursts around 3.966, 4.316, and 4.687 seconds. Those later times do not follow the 120 BPM kick interval. The existing files have no callback timing telemetry, so these findings do not establish whether the cause is mechanical input, residual echo processing, or a scheduling problem. Copies used for analysis remain outside the repository; existing user samples are unchanged.

This iteration suppresses the transport's explicit haptic impact and default tap feedback while Mic test is enabled, and explicitly requests no system sounds/haptics during input. The audio-session property already defaults to false, so this is a possible noise-source removal, not proof that vibration caused the recorded click. The previous property value is restored when leaving the mic session.

The preferred I/O duration increases from 10 to 20 ms because this demo has no live monitoring. Actual hardware duration is recorded rather than assumed. Saved sample edges use a five-millisecond raised-cosine fade (previously a two-millisecond linear fade); this treats the file boundaries and does not remove or shift the transient at 22 ms. No added speech gate, normalization, or broad filtering is applied.

Input sample timestamps now detect missing or duplicate frames independently of callback arrival jitter. A discontinuity or missing host timestamp rejects the take and leaves the destination intact instead of splicing nonadjacent audio into a sample. `Documents/mic_recording_last_take.json` holds only diagnostics for the latest completed take or timing fault: actual rate/buffer/latencies, captured peak/clipping, discontinuity counts, and measured SunVox callback duration/deadline overruns. It contains no audio. Callback work remains bounded; the worker writes the report.

The newer [Apple echo-cancelled input preference](https://developer.apple.com/documentation/avfaudio/avaudiosession/setprefersechocancelledinput(_:)) is described in the current SDK as limited to certain 2024-or-later iPhones. It is not a replacement for the working VoiceProcessingIO path on this iPhone SE. The old `kAUVoiceIOProperty_VoiceProcessingQuality` knob has been deprecated since iOS 7; this iteration does not use it.

Listening acceptance: repeat the same voice/kick take, preferably with the phone stationary and the same speaker volume. Compare the opening click and later clicks separately. If they persist, retrieve the latest WAV and diagnostics before changing processing; zero continuity errors and comfortable callback times would favor acoustic/processing causes. These changes need a new listening test and do not claim the clicks are eliminated.

Validation of this build: timing/continuity/fade tests and four Dart transport tests pass; Objective-C++ syntax and the release build pass. Analyzer output has only existing screen style/deprecation notices. After installation, the physical iPhone reported 48 kHz input, an actual 20 ms I/O buffer, haptics disabled, 50,880 received input frames, zero input discontinuities, and continuing playback at step 4. This short check used an empty in-memory project; voice-quality comparison with the kick remains the next listening check.

### Dense-backing feedback and recording level (2026-11-03)

The next listening test exposed severe voice suppression on each backing note, worsening when a second column adds alternating hits. The latest affected take (`Mic_1793731034846.wav`, 7.83325 seconds) reported zero input discontinuities, zero missing host timestamps, zero captured-input clipping, zero render deadline overruns, and a maximum SunVox callback time of 4.025 ms with a 20 ms I/O buffer. Speaker volume at preparation was 90%. The user confirmed a substantial improvement at lower iPhone speaker volume. This points toward level-sensitive acoustic/voice-processing behavior; the telemetry does not measure speaker distortion or prove exactly which stage suppresses the voice.

The user **deletes the previous voice cell before each new recording**. Earlier discussion of an old take playing during their tests was a misunderstanding. No destination-cell muting or replacement behavior was changed in this iteration.

`REC BACKING` now selects 0, −6, −12, or −18 dB of speaker attenuation **only during capture**, defaulting to −12 dB. Gain is applied to the actual source PCM before it enters the shared voice-processing output, so the AEC receives the same attenuated reference that feeds output. It is in place from the first backing frame. On capture completion, failure or cancellation, normal speaker gain returns over 50 ms; loop continuation and the next normal Play retain their original project/sample levels. The microphone PCM is not attenuated, amplified, normalized, or gated by this control. Changes to the recording level are allowed only while stopped and outside an active take.

Diagnostics now include hardware volume at the actual recording start, the chosen recording gain, the system microphone mode, pre/post-attenuation output peaks, and output samples exceeding full scale. These PCM peaks cannot establish acoustic loudspeaker clipping. Reports are preserved per take in `Documents/mic_recording_diagnostics/` as small JSON files with no audio, as well as the latest-report convenience path.

This is a mitigation based on the user's successful lower-volume comparison, not a claim that Apple's speech-oriented processing meets the high-volume music-overdub quality target. Test the dense pattern at the default −12 dB recording level and compare −18/−6/0 dB if useful. The full-volume clean-voice requirement remains open if acceptable results require an excessively quiet backing. A separate raw-input/software-AEC experiment would then require its own design and validation.

Validation: native tests cover immediate recording gain and monotonic, exact 50 ms restoration across callback sizes from 32 to 4096 frames, alongside timing/continuity/fade tests. Changed Dart state/UI files pass analysis; Objective-C++ and the release build pass. The build was installed on the iPhone and the new FFI export verified. Its short empty-project device check reported the −12 dB setting, 49,920 contiguous input frames, a 20 ms buffer and running playback at step 4; this is an I/O regression check, not the pending dense-pattern voice-quality test. The app was then relaunched normally.

## 1. Agreed behavior

- iPhone first, using its built-in microphone and speaker. Voice now includes singing, humming, sustained notes and quiet tails; speech-only success is insufficient. Headphone/earphone recording with lighter ambience cleanup is later work.
- Enable the mic while stopped, select **one sequencer grid cell**, then press the main **Play** button. **Stop** saves the take; the next Play runs normal sample playback.
- Recording starts with playback once the prepared audio system accepts the request. It does not wait for the selected cell's step or the next loop. Earlier REC MIC descriptions below are superseded by this transport flow.
- Exception for the optional calibration experiment: in Loop mode, first stay quiet for one backing loop, then sing during the next. Save only the voice interval. This extra step is not a settled requirement for the normal product flow.
- Stop **capture** at the end of the current loop iteration, after the final step's duration. Do not stop normal transport: remaining repeats/sections continue; the normal end-of-song behavior still applies.
- Save only processed microphone audio. The backing track must not be digitally mixed into the take.
- Make the take a normal sample and assign it to the selected cell. It plays when the sequencer next reaches that cell after the take is ready.
- No live microphone monitoring, overdubbing across multiple loops, or recording-layer/waveform-row system.

Two explicit simplifications:

1. The selected cell is the **destination**, not the record-start clock. The first captured sample is played at that cell's position, even if REC was pressed elsewhere in the loop. Exact overdub placement, quantization and time stretching are separate work.
2. Finalization and sample preparation may take longer than the time before the cell's next occurrence. Show **Preparing** and let the backing continue; use a later occurrence rather than blocking playback or promising the very next pass.

The saved take ends at the recording boundary. Once installed, it follows ordinary sample sustain, retrigger and column behavior; this plan does not introduce a special playback cut at every loop boundary.

## 2. What the previous attempts teach us

| Evidence | Consequence for this attempt |
| --- | --- |
| [Archived dual-output design](microphone_dual_output_architecture.md#known-issues) reports order-dependent attenuation: samples placed before recording became nearly silent in the recording. Its phase-cancellation explanation was a hypothesis, not a confirmed diagnosis. | Keep live mic audio outside the SunVox Input module. Do not restore dual-pass rendering, monitoring subtraction or dual-output mixing. |
| [Current callback](../../native/playback_sunvox.mm) writes `pattern + mic` into the recording. | Add a separate mic-sample recorder. Reusing master-output recording would bake the backing into a sample and play it twice. |
| [Current mic code](../../native/microphone_input.mm) has an echo-cancellation stub. [Older backup](../../native/microphone_input_old.mm.backup) changes only the session mode to `voiceChat`. | Neither is evidence of working acoustic echo cancellation. Enabling the actual voice-processing I/O is a new requirement. |
| Playback initialization already contains a workaround for session-category changes silencing output; mic startup has repeated session and engine recovery attempts. | Use one session owner and configure the capture-capable graph before the test playback starts. REC must not rebuild or reroute the engine. |
| [SunVox review F1/F4/F7](sunvox_integration/SUNVOX_VS_POLYEND_ARCHITECTURE.md#4-concrete-findings-in-the-current-integration) identifies the `ONE_THREAD` mismatch, delayed polling and audio-side allocation/logging risks. | Native audio timing owns start/end/publication. Flutter only displays state. Explicitly audit all callers reachable during the experiment. |
| [Recorder](../../native/recording.mm) takes a mutex and writes WAV data from the playback callback. | Copy into preallocated capture storage; perform file work on a worker. |
| Older docs describe slot 25 and `widgets/sequencer/v2`. Current [sample bank](../../lib/state/sequencer/sample_bank.dart) has 100 user slots plus preview slot 100; relevant widgets are under `v1`. | Use current constants and code paths. Reserve a fresh user slot; never use the preview slot as the recorded asset. |

The [Polyend review](sunvox_integration/POLYEND_BACKEND_ASSESSMENT.md) supplies useful design principles: prepare expensive work away from rendering, publish small changes at audio boundaries, and reject obsolete work using generations. Keep SunVox for sequencing and samples. A backend replacement and the broader per-cell effects project are unnecessary for this experiment.

## 3. Audio design to test first

The requested cancellation is **acoustic echo cancellation (AEC)**: suppress the phone speaker's contribution to its microphone while retaining the user's voice. General background-noise reduction alone does not establish that behavior.

Apple explicitly says `voiceChat` mode without VoiceProcessingIO or voice-enabled AVAudioEngine does not provide echo cancellation and can lower playback level. This is a plausible explanation for part of the old experience, not a reproduced diagnosis. [Apple: voiceChat](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/voicechat).

Use one experimental `AVAudioEngine` for both directions:

```mermaid
flowchart LR
    SV[SunVox render callback] --> Source[AVAudioSourceNode]
    Source --> Output[Voice-processing output]
    Output --> Speaker[iPhone speaker]
    Mic[iPhone microphone] --> Input[Voice-processed input]
    Input --> Capture[Timestamped capture buffer]
    Capture --> Worker[Worker: crop, WAV, prepare sample]
    Worker --> Commit[Audio owner: publish sample and cell]
    Commit --> SV
```

There is **no input-to-output monitoring connection**. Playback supplies the output side of the same voice-processing I/O used for capture. Disable the miniaudio playback device while this experimental backend owns output; SunVox must be rendered by exactly one callback. Miniaudio can remain available for file utilities and the normal backend.

This unified graph is the proposed experiment, not an assertion that AEC cannot work with any separate output stream. It gives us a controlled output path and avoids depending on undocumented cross-engine behavior.

Configure and verify the following before starting the backing:

- `PlayAndRecord`, an appropriate supported chat mode, built-in input, speaker output, and actual route/rate/channel counts. Centralize session writes from the sequencer, recorder and media-player paths during the test.
- Enable `setVoiceProcessingEnabled(true)` while the engine is stopped. Apple states that enabling this mode affects both I/O nodes and requires a stopped engine. Use an `AVAudioSourceNode` for SunVox output and an input sink/tap feeding preallocated capture memory. [Apple: AVAudioEngine voice processing and source/sink nodes](https://developer.apple.com/videos/play/wwdc2019/510/).
- Start with microphone AGC disabled to make level changes easier to diagnose; compare enabled only if voice level is inadequate. It is normally enabled by default. [Apple: AGC property](https://developer.apple.com/documentation/avfaudio/avaudioinputnode/isvoiceprocessingagcenabled).
- On iOS 17+, disable advanced speech-dependent ducking and choose the minimum other-audio ducking level. Minimum is not documented as zero ducking. This setting governs other audio; it is not proof that our music output remains transparent. [Apple: ducking API](https://developer.apple.com/documentation/avfaudio/avaudioinputnode/voiceprocessingotheraudioduckingconfiguration), [Apple: ducking behavior](https://developer.apple.com/videos/play/wwdc2023/10235/).
- Keep the engine and AEC warm during the explicit mic-test session. REC changes capture state only. Discard input outside an active take; show that the mic is enabled even when no take is being saved. Permission prompts and initial graph preparation happen before recording is offered as ready.
- Keep the SunVox client render format at 48 kHz. Validate AVAudioEngine conversion and actual input format rather than assuming hardware is also 48 kHz. Use mono for the saved voice sample; do any needed conversion with state preserved across buffers.

For the first listening test, prefer an iPhone on iOS 17+ so ducking is configurable. The app currently targets iOS 14; use availability checks and an experimental feature gate rather than raising the entire app's minimum version as part of this plan.

**Quality gate:** Apple tunes these APIs for speech, and its chat session can alter output equalization. Stable music playback and intelligible voice with low backing leakage must be demonstrated on the phone. AEC is not a guarantee of completely isolated, studio-quality audio. If the music becomes quiet, narrow, distorted or pumps with speech, stop UI expansion and diagnose the audio configuration. A separate software-AEC evaluation using a synchronized playback reference is a fallback investigation, not part of this first implementation.

## 4. Small UI

Add a dedicated experimental flag, separate from the old `enableMicrophoneIntegration` flag. Expose a small **Mic test** preparation control and a **REC MIC** action beside the selected cell's controls.

| State | UI / behavior |
| --- | --- |
| Off / preparing audio | Request permission, prepare engine and show readiness. No take is silently started after a permission delay. |
| Ready | Exactly one cell in the currently playing section is selected; REC MIC is enabled while playback runs. |
| Recording | Selected cell has a red outline; show a processed-input level meter and time remaining to loop end. A second tap stops the take early. |
| Preparing take | Capture has ended; transport continues; show progress without allowing another take into the reserved destination. |
| Ready to play | Sample name appears in the selected cell and its new sample-bank slot. Normal sequencing and sample audition work. |
| Error / cancel | Release the reserved slot, retain the old cell, and display the concrete failure. |

If selecting an empty cell currently requires a sample, add target selection in Mic test mode without placing a placeholder note. Support either an empty or populated single cell; no multi-cell recording. On success, change only that cell's sample reference. An existing shared sample is not overwritten, so other cells using it remain intact.

Latch the target's project/section/cell identity and revision at REC. Changing visual selection must not redirect an in-progress take. Disable conflicting edits to that cell and tempo/loop-length changes during capture; cancel safely on project replacement, deletion, manual seek or route/interruption changes. Automatic loop repeats and normal section advancement continue.

## 5. Native timing and capture

Proposed state flow: `Ready → Capturing → Finalizing → PendingPublication → Ready`, with explicit cancel/error exits. All events include a take ID and project generation.

1. Reserve an unused user sample slot and bounded capture capacity before declaring REC ready. Start with one take at a time and a 30-second maximum remaining capture interval; if the interval exceeds capacity, explain the limit before starting rather than silently truncating early.
2. Accept REC on the native audio timeline and record the actual accepted start frame. UI tap time and callback arrival time are not assumed to be identical.
3. Add a narrow native loop-boundary observation at the actual SunVox line-wrap point, with the frame offset inside the render call and a monotonically increasing iteration ID. Cover both infinite loops and counted repeats/section transitions. The displayed loop counter is insufficient because it resets in some paths.
4. Record the end marker after the last step completes, even if the loop will repeat. Continue rendering the backing. Do not call transport stop just to end a take.
5. Associate processed input buffers and output boundaries through their audio/host timestamps and measured latency. Do not compare unrelated input and output sample counters or simply stop when a delayed Flutter poll notices wrap. `AVAudioTime` supports both host and sample time; the mapping and processing delay must be validated. [Apple: AVAudioTime](https://developer.apple.com/documentation/avfaudio/avaudiotime).
6. Allow already captured pre-boundary input to finish processing, then crop by the mapped interval. Exclude post-boundary audio even if it arrives in the same input buffer. Verify residual timing error acoustically; do not claim sample-accurate physical capture solely from engine frame math.
7. Finalize a mono PCM WAV on a worker, with at most a short edge fade to avoid clicks. Preserve duration and level; no automatic normalization, silence trimming or MP3 conversion in this quality test.

Callbacks do bounded memory copies, timestamp publication and lightweight metering. No file writes, large allocation, blocking mutex acquisition, Flutter calls or per-buffer logging. Preallocate scratch buffers for supported callback sizes and handle oversized buffers safely. Overflow or discontinuity invalidates the take visibly instead of publishing corrupted audio.

The loop-boundary hook requires rebuilding the linked iOS SunVox library. Record source revision and actual binary identity. The current source also has the end-of-sequence negative-index path identified as F2; correct and test that path while touching boundary code.

## 6. Publish a normal sample without interrupting playback

This is a necessary part of the agreed proof of concept, not a later optional enhancement: playback must keep running while the take becomes usable.

The current `sunvox_wrapper_load_sample()` replaces each layer's sampler and the dry-preview sampler synchronously. Its slot-level lock is ineffective under the current `ONE_THREAD` setup. There is a separate Sampler module mutex: rendering uses a try-lock and silences that module when it is busy. That protects some module-local operations, but it does not establish safety for every shared-state mutation in the wrapper or loader. [Wrapper](../../native/sunvox_wrapper.mm), [Sampler loader](../../native/sunvox_lib/lib_sunvox/psynth/psynths_sampler.cpp), [render locking](../../native/sunvox_lib/lib_sunvox/psynth/psynth_net.cpp).

Use the smallest safe path supported by that audit:

- Reserve a fresh slot whose sampler modules have no live voices and no pattern references. Prepare its fixed module topology before playback; do not create/reconnect the audio graph during capture.
- Prepare PCM, sample metadata, WAV asset and destination configuration on a worker. Audit the loader's global/network writes and allocator behavior before reusing it. The module-lock route may be reused for these unreferenced modules only if its shared-state access is made safe; skip/silence of an unpublished empty module must not affect backing voices.
- If that cannot be isolated cleanly, add a narrow prepare/install PCM API: worker-owned allocation and preparation, then a bounded audio-owner installation into the reserved Samplers. Installation must not decode, copy a whole take, allocate or free large buffers on the audio callback. This is the contained fallback within SunVox, not a second audio sample player.
- Serialize all new transport/cell publication commands through one control producer and a bounded audio command queue. Audit existing FFI, polling, fade, autosave and effect paths reachable during the experiment; unrelated live edits can be temporarily disabled. Do not assume that merely removing `ONE_THREAD` fixes the custom setters.
- Publish the sample-ready state and selected cell update as one audio-owned operation before that cell is scheduled. Send an acknowledgement to Flutter and then update persistence/undo state; do not let a stale full-table sync overwrite the committed cell.
- Choose the next occurrence that is still schedulable. If the target step was already rendered or preparation was late, wait for a later pass. Do not trigger immediately in the middle of a step or interrupt playback to catch up.
- Keep the old cell active until success. Reject stale project/cell generations and release abandoned work on the worker. Never reclaim PCM still used by an active voice.

Store the resulting WAV in durable app storage and register it through the existing custom-sample identity/resolution path (`custom:<sha256>`). Reuse normal sample-bank display and one-shot sampler behavior. The older `recording_<timestamp>` temporary-file path alone is insufficient evidence that the take survives reopening a project. [Current identity guide](sequencer/sample_identity_and_missing_recovery.md).

## 7. Implementation order and decision gates

| Stage | Deliverable | Gate before continuing |
| --- | --- | --- |
| 1. Audio feasibility | Experimental unified iOS backend, actual voice processing, debug capture of mic-only PCM, route/rate/level diagnostics. Keep the UI to test controls. | Physical iPhone: backing stays clear; silent-user recording has substantially less backing leakage; simultaneous speech remains intelligible. |
| 2. Cut at loop end | Native start/end timestamps, boundary hook, bounded capture and worker WAV finalization. | Capture ends after the last step; repeated loops and backing playback continue; no capture from a second loop. |
| 3. Record into a cell | Minimal selected-cell controls, reserved fresh slot, safe preparation/publication, ordinary sample playback. | Newly recorded voice plays at the target cell on a later eligible pass with no backing dropout, and no shared sample is overwritten. |
| 4. Repeatability | Durable identity, reopen/undo checks, interruption handling and measured timing/CPU results. | Repeated takes and project reload are reliable on the test phone. Record remaining quality limits rather than declaring all-device support. |

Stages 1–2 deliberately test the hard audio assumptions before expanding the sample UI. The complete requested proof of concept includes stage 3; a diagnostic recorder alone does not complete it.

Suggested touch points:

- New `native/ios_voice_audio.{h,mm}`: session and engine ownership, source/sink callbacks.
- New `native/mic_sample_capture.{h,mm}`: take state, frame markers, capture storage, worker completion and publication commands.
- `native/playback_sunvox.mm`: factor reusable SunVox rendering from device ownership; route the experiment through the unified engine.
- `native/sunvox_wrapper.*` and a narrow vendored SunVox change: boundary observation, safe sample preparation/commit and targeted thread ownership fixes.
- New Dart mic-sample state/FFI plus `sequencer_screen_v2.dart`, `widgets/sequencer/v1/sound_settings.dart` and target-selection handling in `sound_grid_widget.dart`.
- Sample-bank/custom-library integration, experimental flag and iOS build source registration.

These are proposed file boundaries, not created implementation files. Reuse the existing permissions and sample UI where suitable, but keep the old recording-layer feature disabled.

## 8. Acceptance tests

Use a physical iPhone, fixed phone position, a repeatable drum/music loop and repeatable speaker-volume settings. Record model, iOS version, actual route, mic mode, sample rates, buffer durations, AEC/AGC settings and SunVox build ID. An internal digital render cannot reveal the phone speaker's acoustic coloration or leakage by itself.

| Test | Expected result |
| --- | --- |
| Ordinary playback vs prepared AEC playback | No objectionable reduction in music level, bass, clarity or stability. Evaluate the prepared mode as well as the REC transition. |
| Press REC repeatedly during playback | No music dip, engine restart, rate change, click or speech-dependent pumping. No live voice through speakers. |
| Play backing, remain silent | Saved mic-only take contains strongly reduced backing compared with a matched AEC-disabled baseline. Use the same output level and AGC setting; do not normalize before comparison. |
| Speak with backing playing | Words and consonants remain clear during double-talk; no severe chopping, distortion or backing bleed that makes the sample unusable. |
| Speak without backing | Establish voice-level/timbre reference so improved leakage is not confused with simply attenuating the entire microphone. |
| Voice near loop boundary | Last-step voice is retained up to the intended cut; next-loop voice is excluded. Measure input/output alignment error with a separate calibration test. |
| Start early, late, and immediately before wrap | Native start/end markers produce a valid bounded take or a clear too-short result. Never an accidental full extra loop. |
| Repeated section and final repeat | Only capture stops at the boundary; normal repeats/section advancement/end behavior remains correct. |
| Preparation misses the next target step | Backing continues; take starts on a subsequent eligible occurrence, never halfway through a step. |
| Existing sample shared by several cells | Only selected cell changes reference; other cells and active backing voices retain their original sample. |
| Record → publish → play, repeated 20 times | No audio underruns, growing memory, stale commits, slot leaks or lost references. Measure worst-case callback time, including publication. |
| Cancel, deny permission, interrupt, change route/project | No stale take is installed; reserved resources are released; recovery is explicit. |
| Save and reopen, then undo the cell replacement | Recorded sample resolves and plays; undo restores the previous cell without destroying assets still referenced elsewhere. |

Provisional engineering target for the silent-user comparison: at least 15 dB less backing energy with AEC at moderate speaker volume, alongside an intelligible speech test. This is a proposed test threshold, not an Apple guarantee; quiet-input noise floor and output-level differences must be reported. Test louder playback separately to establish the usable range.

Automated tests should cover boundary cropping across varied callback sizes, queue/overflow handling, stale-generation rejection, and publication timing. Device listening tests decide the acoustic quality gate. If stage 1 fails, report the recording and playback evidence before broadening the implementation.
