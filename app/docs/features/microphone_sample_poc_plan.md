# iPhone microphone-to-sample proof of concept

Proposed on 2026-11-03 after reviewing the working tree, the earlier microphone attempts, and the current SunVox/Polyend architecture review. **Planning only: no audio implementation or device validation has been performed.**

## 1. Agreed behavior

- iPhone first, using its built-in microphone and speaker. Voice is the first test signal.
- While a pattern is playing, select **one sequencer grid cell**, then press **REC MIC**.
- Recording starts immediately once the prepared audio system accepts the request. It does not wait for the selected cell or the next loop.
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
