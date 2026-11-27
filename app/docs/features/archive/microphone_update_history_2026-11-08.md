# Archived microphone update notes — 2026-11-08

Historical snapshots retained during documentation consolidation. These sections
contain superseded plans, old installation checkpoints and repeated test counts.
They are not current instructions or additional acceptance requirements.

Use [Microphone recording — current implementation and handoff](../microphone_recording_status.md)
for the current behavior, architecture, validation limits and two known bugs.
The user explicitly deferred those bug fixes; no runtime code was changed by
this consolidation. Build commands remain in the self-build guide; model research
remains in the neural experiment log. Relative file links below were rebased.


---

Snapshot of `app/docs/features/microphone_recording_status.md`:

# Microphone recording: current status and next experiments

Updated 2026-11-08. This is the current product direction and experiment handoff.
It supersedes conflicting defaults, workflows and proposed designs in the older
[proof-of-concept plan](../microphone_sample_poc_plan.md). Detailed implementation,
model provenance, measurements and iteration history remain in the
[neural experiment log](../microphone_neural_poc.md).

## Current architecture review (2026-11-08)

The [architecture and scope review](../microphone_recording_status.md) assesses
the complete branch plus working tree against `master`, including the previous
commit's layer/master gain and distortion. The native state/FFI design is retained;
seamless cold/structural undo and Overdub account for much of the added complexity.
That review supersedes older progress claims about ownership being complete.
Two gaps remain before merge: the processing worker reads borrowed sample pitch
without native ownership on both platforms, and Android cancellation can leave
an unpublished output WAV. The Android paths were reproduced with targeted host
harnesses. Fix these locally; no new global owner or command framework is needed.
The fresh focused Flutter suite passes 59 tests. No commit or merge was performed.

## Loop Overdub listening option (2026-11-08)

MIC settings now offer **Overwrite** (the existing default) and **Overdub** in
Loop mode, identically on both platforms. Song recording keeps its current
behavior and does not show this choice. Overdub retains **every pass** while REC
stays on and mixes them when REC stops. Existing column audio stays audible
during capture and is part of the echo reference. The chosen model processes the
complete new REC interval continuously; the worker folds all cleaned passes onto
one loop and adds the existing destination column once. Overwrite still retains
only the latest pass. There is no live feedback of newly recorded passes before
Stop.

The first implementation misread “mix when finished” as “keep the latest pass,”
so singing one loop and leaving REC on for two silent loops saved silence. This
is corrected in both platform loaders and the common mixer. Regressions cover
that exact sequence, multiple voiced passes and a partial final pass with an
offset punch. All passes keep model state continuous; models are not reset for
each loop. Longer REC sessions consequently require processing all captured audio. The exact
“one voiced loop, two silent loops” saved-WAV regression passes with ASan/UBSan;
Overwrite/cancellation and long Loop/Song checks still pass. Both corrected
packages built successfully; the iPhone correction is update-installed and its
launch was verified. The matching Android correction was also update-installed
and launched with existing app data retained. After an update/restart, select
Overdub again because the native session choice initially defaults to Overwrite.

Overdub combines the column into one full-length 48 kHz stereo project sample at
the section's first row. Existing cell gain, pan, sample offset and semitone pitch
are baked into it; pitch/rate conversion uses the shared offline band-limited
resampler. This is a prepared mix, not an offline SunVox engine: interpolation and
short note-release behavior can differ slightly from live Sampler playback.
Layer FX remain live and are not baked twice. Every new pass keeps its punch-in position; a partial final pass adds only its
covered interval. Other columns are not included.
Processed output-level adjustment applies to the new voice before mixing. The
sum is uniformly attenuated only if needed to avoid clipping, preserving balance.
Both modes retain the short playback edge fades.

The native mode choice is exposed through the versioned FFI prefix (appended
`loop_mode`, offset 88; Dart prefix size 96 on arm64). Flutter sends a mode command
and projects native acknowledgement. Independent worker decoders and file-backed
scratch audio avoid seeking live decoders. Source sample identities/settings and
the original cells are revalidated before the prepared publication; stale/missing
sources or cancellation leave the column intact. Playback continues with the old
column until the prepared mix is committed at an exact Loop boundary. When
stopped, it can commit on the next callback. The whole replacement is one undo
step, restoring the old cells/assets on Undo; the original files are not rewritten.

Checks: native mix tests cover stereo baseline, partial punch, repeated REC
addition, gain/pan, cancellation and missing input; cancellation/publication tests
cover boundary deferral, audible existing cells and stale source rejection. The
long Loop/Song regressions still pass. The 37 focused Flutter checks cover the
shared UI, mode locking, Song hiding and updated FFI layout. Pitch/offset mix
checks and neural resampling regressions also pass. Both signed releases were
update-installed with existing data retained. Redmi launch, default Overwrite,
a real DTLN baseline take, mode acknowledgement, a subsequent DTLN Overdub and
Undo/Redo were verified in a separate new test project while playback continued.
The first iPhone Overdub update installed but its launch was blocked by the lock
screen; the subsequent all-passes correction above installed and launched.
Listening quality, longer sessions and iPhone capture still need device checks;
these checks do not claim identical rendered waveforms for arbitrary pre-existing
pitched columns.

## Recorded-sample wrap click fix (2026-11-08)

Reproduced the reported click with real SunVox one-shot playback. A full Loop's
context splice could make its WAV endpoints smooth, but playback at 16/44.1 kHz
still produced a large discontinuity at sample end/retrigger. The full-Loop path
had disabled the normal short edge fade. Both platforms now retain the existing
5 ms raised-cosine edges for every newly saved mic WAV, including full Loops and
No processing. Duration, anchor, note 61 and exact-rate playback stay unchanged.
No processing still skips models and output-level normalization; it receives only
these playback safety edges. Previously saved WAVs are unchanged; re-record a
take to exercise the fix. No SunVox library source changes are involved.

`mic_loop_wrap_audio_test.cpp` renders the actual engine for 16/44.1/48 kHz, with
boundary and mid-loop punch anchors. It reproduces jumps around 0.14 full scale
at the processed rates; faded playback stays below 0.003. It also checks exact
frame count and unchanged audio outside the 5 ms edges. The long Loop/Song and
cancellation ASan/UBSan checks still pass with the new WAV edges. The real-engine
wrap regression also passes on Redmi. The click-fix releases were
update-installed on iPhone 14 and Redmi Note 8 with existing data retained.
iPhone launch was verified; Android launch was also checked. No existing recordings or project files are rewritten.

## Latest implementation and build handoff (2026-11-08)

The [pre-merge review](../microphone_recording_status.md) and
[safety plan](../microphone_recording_status.md) track the native ownership fixes. Source
now has guarded table/bank read buffers, prepared microphone publication and
resident/cold undo preparation. Publication and restoration commit without file
loads or allocation in the audio-boundary edit. Undo preserves a surviving step's
clock; deleting the playing section restarts the previous surviving section.
Background/navigation cancels unfinished takes and retains resources until native
acknowledgement. Nothing has been committed or merged for the requested checkpoint.

**Recording duration:** the former 30-second per-section/per-loop guard is
removed, including the hidden 31-second NKF input rejection. All takes now use the
existing bounded audio-to-worker spools and temporary files, in Loop as well as
Song. After capture, Loop Overwrite selects the newest full/partial pass and keeps
its punch anchor; Overdub processes and folds all passes. Song reads each section
including repeats. Duration-sized processing audio
and reconstruction arrays use unlinked, file-backed scratch mappings. DTLN/NKF
state continues through the entire take; Vocals retains its existing overlap.
NKF alignment analyzes the initial 31 seconds of a longer take, using the same
policy on both platforms. No model/weights are substituted. This removes the
arbitrary timer, not real storage/memory, RIFF-size or sample-engine constraints.
A storage/allocation failure reports an error and leaves that destination intact.

Native ASan/UBSan and TSAN checks pass for 100-second capture with an 80-second
Loop WAV and 110-second Song capture split into 70- and 40-second WAVs. They check
latest-pass rotation, section lengths, cancellation and reference downmix.
Disk-backed resampling matches the prior heap output bit for bit; cleanup and
storage-allocation failure are checked. The 49 focused microphone Flutter tests
pass; the broader preceding safety suite passed 57 tests.

**Android route regression:** requesting AAudio device IDs while the build still
had `MA_NO_AAUDIO` caused the reported microphone/speaker opening error. AAudio is
now enabled for explicit built-in MIC routing; ordinary playback keeps OpenSL ES.
The corrected build reached MIC Ready on the Redmi Note 8, and Android audio
policy confirmed built-in speaker and microphone. Processed takes use the same
output-level adjustment as iPhone; No processing remains unscaled. Model copying
and SHA verification run on the Android worker. Android-only model assets are no
longer duplicated in Flutter assets or included unnecessarily in the iPhone app.

All mobile SunVox libraries were rebuilt with the current render hooks and five
new exports; changes are recorded in its dedicated
[MODIFICATIONS.md](../../../native/sunvox_lib/MODIFICATIONS.md). The latest duration-removal updates are installed on Redmi Note 8 and iPhone 14,
with the same app IDs/signing and existing data retained. MIUI canceled streamed
ADB installation; opening the latest Downloads APK through File Manager and
confirming its normal update dialog completed installation without user help.
Android launch, built-in MIC Ready and a real DTLN 512 take succeeded: the cell
received its sample and playback continued. A separate new test pattern was used;
the user's original pattern was preserved. The initial iPhone launch attempts were blocked by its lock screen. The subsequent
click-fix release installed and launched successfully on iPhone 14.

The isolated real-engine suite also passed on Redmi: prepared resident commits
measured 0.44–0.51 ms (16/2,048 rows); microphone publication measured 0.019 ms
with a maximum of 0.469 ms. It verified resize/deletion transport behavior and
cold restoration with continuously rendered backing. These are isolated commit
measurements, excluding the complete hardware/FX workload. Sustained playback,
long processed listening and interruption checks remain open.

MIC preparation now stays alive when switching between MIC and SAMPLE while the
sequencer remains in the foreground. Returning to MIC reuses the prepared audio
graph, avoiding repeated setup delay. This begins after the first successful MIC
preparation; it does not prewarm the microphone at app startup. SAMPLE disarms
REC, while the microphone privacy indicator and some audio power use continue
until the graph is released. Opening Library or Settings, leaving the sequencer,
backgrounding the app, or starting the full-mix recorder releases it. Returning
may then require preparation again.

## Android implementation checkpoint (2026-11-07)

Android now builds a native microphone-to-cell path with the same FFI prefix and
MIC/REC UI. A miniaudio duplex device renders SunVox and captures mono microphone
input on one 48 kHz callback clock. Native code handles live punch-in, latched
Loop overwrite, Song section boundaries, WAV writing, destination-column
suppression, table replacement, sample-bank publication and project-only audio.
The Android SunVox arm64 and x86_64 binaries were rebuilt with the section,
loop, cell-trigger and playing-voice hooks. All sample loads use note 61 for
neutral pitch and sampler controller 121 for exact WAV-rate playback.
During capture, Android and iPhone send the same mono waveform to both speakers
and to the model reference. Ordinary idle playback retains stereo output.

**Android listening prototype:** Android exposes the same **DTLN 512**,
**NKF → Vocals**, and **No processing** choices as iPhone. DTLN 512 uses the original author's two TFLite
models through the native TensorFlow Lite C API, with the same 512-sample frame
and 128-sample hop as the source implementation. It pairs captured microphone
audio with the rendered SunVox speaker reference and aligns them before
processing. No processing retains the captured microphone audio without app
cleanup. Processing runs after capture and publishes a normal
project WAV, including the existing Loop and Song behavior.

Android NKF → Vocals uses the pinned NKF checkpoint exported to an explicit-state
ONNX graph and the original MDX Vocals ONNX weights. Its C++ capture and audio
transforms mirror the iPhone path; Core ML on iPhone and ONNX Runtime on Android
may still produce different audio. Synthetic paired-input NKF output matched
the iPhone implementation to 3.73e-8 maximum absolute difference. Android's
Vocals stage produced finite audio in a device smoke test, but equivalent
listening quality remains unverified. On the Redmi Note 8 the model stage takes
about 27 seconds per chunk with NNAPI. Cancellation may wait for the current
inference call before finishing. The settings panel shows system
input/output routes because device routing is not controlled here. Duplex
routing/latency, model quality, and real-device Loop/Song recording need
listening tests on the phone.

The MIC tile shows an input-level meter while recording. After REC-off it shows
"Processing mic sample..." on both platforms, with a cleanup bar but no percentage
text. Sample publication keeps the bar visible until
the new WAV is assigned to the cell. This fixes the missing DTLN loading bar
reported after a successful phone take.

The progress-fix signed `prodRelease` APK was installed as an update through
the Redmi Note 8's package installer after MIUI rejected ADB installation.
Version 1.1.7 (35) kept its original first-install time; the installed APK
checksum matched the new build, MainActivity was foreground, and the app had a
live process without a startup loader error. DTLN completed one second of
synthetic inference on that phone, including live progress callbacks; the
adaptive filter completed a host smoke test. The user confirmed a real DTLN
take appeared in the cell and played before the progress fix. The updated
progress display still needs one short phone take to confirm it is visible.

The 2026-11-07 experimental NKF → Vocals `prodRelease` APK was subsequently
installed through `adb install -r` after enabling **USB debugging (Security
settings)** alongside **Install via USB**. The installed `base.apk` SHA-256 is
`12a2de7417eb5a579c243cea02b78efd295de8ada245ea72dc6e90de728683a8`,
matching the signed build. Its first-install time remained 2026-11-06 19:22:58;
the latest update time is 2026-11-07 13:17:27. This update unifies the Android
and iPhone microphone menu and processing message, and adds No processing to
iPhone. MainActivity is foreground with a live process and no immediate startup
loader error. Real vocal listening, Loop and
Song checks for the new Android chain remain to be done on the phone.

## End goal: easy vocal sampling

**Current decision (2026-11-04):** focus on speaker bleed with **NKF → Vocals**
as the working candidate. Hold further model/approach exploration unless normal
use exposes a specific unresolved failure. Street/environment noise removal is
a [separate deferred issue](../street_noise_removal.md), not part of this phase's
test plan or acceptance gate.

The app should make recording a vocal into a sequencer cell easy. Users should
not need to understand echo cancellers, neural models or signal-processing chains.
Preserve singing, humming, sustained notes, vibrato and quiet tails, as well as
speech. A recorded take becomes an ordinary sample, plays with existing cells,
and survives project persistence. It is not automatically added to a take library.

There are two different recording situations:

| Situation | Product intent | Work status |
| --- | --- | --- |
| Phone's built-in speaker plays the backing while its built-in mic records | Remove speaker bleed, including earlier vocal samples from the same singer, while preserving the new performance. Heavier processing is acceptable here. | Current experiment, iPhone first. |
| Headphones/earphones play the backing | Focus on the recording environment's ambience/noise, with lighter or optional cleanup as appropriate. Heavy speaker-echo removal should not be imposed on this path. | Later work; route/microphone selection and wired/Bluetooth behavior are not implemented or validated by this demo. |

Processing should follow the actual playback/capture route. A built-in microphone
used with earphone playback is not automatically the same acoustic problem as
built-in speaker playback. The future headphone path must preserve musical voice
quality too; lower expected speaker bleed is not a reason to apply an aggressive
speech suppressor by default.

For the current speaker experiment, prefer normal playback volume. Lowering it
helps, but automatic attenuation is undesirable and is not the default. The user
accepts several seconds of local processing after recording, and heavier models
if they produce a worthwhile improvement. No cloud processing or live microphone
monitoring is part of the present proof of concept.

## Processing options (not final product tiers)

The microphone model menu is a research interface. Do not turn every
experiment into a permanent product mode. A possible simple built-in-speaker
offering is:

| Candidate option | Current example | Decision condition |
| --- | --- | --- |
| Simple recording cleanup | DTLN 512 | Useful quality with immediate recording and little setup. |
| Stronger cleanup | NKF → VOCALS is the current working candidate; FILTER → VOCALS remains a comparison baseline | A worthwhile reduction in backing bleed while retaining singing and tails during normal handheld use. |
| Optional calibrated recording | Quiet-loop calibration, possibly followed by vocal separation | Keep as a third option only if it gives a noticeable, repeatable improvement that justifies the extra quiet loop and stationary-phone requirement. Otherwise simplify or omit it. |

These are candidate processing tiers, not final labels, fixed model choices, or
a commitment to ship three modes. Prefer the smallest useful set. Calibration
must earn its place through listening and usability evidence; it should not
become a mandatory step for ordinary recording. Keep diagnostic files, model
names, filter settings and comparison tools out of the eventual normal flow.

Latest usability constraint (2026-11-04): the user reports a somewhat better
result with unchanged volume and a completely stationary phone, but explicitly
finds that requirement unrealistic for everyday use. Treat static quiet-loop
calibration as an optional/diagnostic candidate. The everyday speaker path must
be tested with normal handheld movement; a stationary-only improvement does not
meet that requirement.

## Current source and installed build

**Checkpoint (2026-11-05):** cell-based MIC/REC recording, continuous Song
capture split into one sample per section, native-state/FFI integration, and
layer/master gain and distortion are implemented. A signed release containing
these features was installed and launched on the iPhone SE 2020 / A13.
The later **KEY → PITCH** label change and **GAIN → DIST → RVB** button order
are also installed on the new iPhone 14 after the clean release rebuild below.

The focused build bundles **DTLN 512** (2) and **NKF → Vocals** (9), and exposes
these alongside **No processing** (10) on both platforms. Native diagnostic reports still identify the processing
experiment as **mic-neural-11**; that label does not identify the latest UI
checkpoint. The floating research panel is no longer the active sequencer UI.
All other implementations, model IDs, download pins and cached model resources
remain available for later experiments. Restore the all profile and rebuild as
shown in the [build instructions](../microphone_self_build.md). Native and Dart
defaults remain **DTLN 512**; a default is not a claim of best quality.

Initial r10 phone listening feedback: NKF alone is bad, while NKF → Vocals is
pretty decent. After three vocal samples, the user did not notice earlier vocals
accumulating in newer takes; VOCALS alone retained noticeable instruments even
in the first recording. Keep NKF → Vocals as the working candidate. Speed, route
recovery, longer overdub sequences and normal-motion robustness remain to test.

The focused-profile signed release build passes. Packaging checks verify only the four
required compiled resources, preservation of the full source cache and restoration
of the all profile. Flutter analysis and four transport tests pass. The app is
about 313 MB uncompressed (75.2 MB model resources), down from 334.0 MB. User data and
recordings are separate from these sizes.

The latest installation updated the existing app and launched it normally;
no uninstall was performed. The earlier r11 installation verified existing
project files remained present. No new listening or recording-quality verdict
was established by the subsequent UI/gain installation.

**UI handoff (2026-11-05):** the user will test later and explicitly wants to move
to UI now. Listening checks are deferred, not an acceptance gate for UI work:
normal handheld movement, held notes/vibrato/quiet tails, five successive vocal
overdubs with the newest sample auditioned alone, and stop/save/reopen behavior.
Reopen model exploration only for a concrete failure. Street noise stays deferred.
The user has now specified the cell-based controls below. Candidate processing
tier labels above are not a final product decision.

### Column microphone UI (current source, 2026-11-07)

- The floating research microphone panel is removed from the sequencer screen.
  Opening a pattern selects its first cell and shows cell controls. **MIC** sits
  next to **SELECT SAMPLE** (or the current sample name) on iOS and Android.
- **MIC** switches the cell panel to **SAMPLE · MIC · REC · VOL · SETTINGS · PITCH · PAN**.
  MIC is highlighted, and the input-level/status tile opens with **VOL** unselected;
  VOL/PITCH/PAN become selected only when tapped. SAMPLE returns to ordinary
  sample controls and disarms recording. REC is light when idle, dark red when
  armed and red during capture. The header remains horizontally scrollable.
- After the first successful MIC preparation, switching to SAMPLE disarms REC
  but keeps the input/output graph ready while the sequencer stays in the
  foreground. Switching back to MIC reuses it without the setup wait. The
  microphone remains active in SAMPLE mode, so the system privacy indicator and
  its power use continue; no microphone take is written until REC starts.
  Opening Library/Settings, leaving the sequencer, or backgrounding the app
  shuts the graph down. The
  separate full-mix recorder releases it before starting, and an audio-route
  interruption may require preparation again.
- In MIC mode, tapping anywhere in a column selects that entire column. A very
  light blue-purple tint, without column borders or shadows, identifies it. The
  panel label uses the sample-mode **color swatch + row-column** format (for
  example, **10-4**). Tapping a cell selects its sample for VOL/PITCH/PAN; its white
  outline sits over the column tint without a gray fill or selection shadow.
  The outline has a thin top/right and thick bottom/left. Tapping a layer tab
  (A–E) moves the same outline to that tab and clears the selected cell and MIC
  destination column while layer controls are shown. Horizontal gestures change
  columns, and vertical gestures still scroll. Cell dragging and rectangular
  selection are bypassed in MIC mode. SAMPLE restores ordinary cell selection.
  The tapped cell drives
  sample controls while its column determines the recording destination; all
  rows are never treated as a bulk edit selection. REC starts at the playhead,
  independently of the selected sample's row.
  Focused grid and microphone panel widget tests cover these interactions.
- Entering MIC prepares the input without arming. While stopped, **REC** arms
  recording for the next main **Play**. During playback, **REC** starts capturing
  immediately without restarting or seeking the pattern. REC stays latched and
  highlighted through capture; press **REC** again to finish while playback
  continues. Main Stop ends playback and capture together. Processing must finish
  before another take can start. MIC can also be prepared during playback; the
  first setup transfers hardware rendering to AVAudioEngine while preserving
  SunVox's transport position. Preparing MIC before playback avoids that setup
  handoff during the pattern.
- The controller area shows setup, arming, capture duration, input level,
  processing, completion and errors. **VOL**, **PITCH** and **PAN** keep their
  existing selected-cell sample controls; they do not change microphone gain.
- **SETTINGS** opens a Takes-style overlay with the same 88% width, height range,
  surfaces, border and close button. Voice isolation lists only bundled models.
  Model changes are locked during playback/setup/capture/processing. Input and
  output show the only current choices: **Built-in microphone** and **Phone
  speakers**. There are no earphone or Bluetooth options.
- Stop, project sample publication and save/reopen are retained; automatic take-library saving is removed.
  Loop/Song capture behavior is described below. Backing stays at the existing 0 dB default; the
  old research attenuation control is no longer exposed in this panel.

The old recording-layer feature remains separate from this microphone-to-cell
experiment.

- Select a grid column in **MIC** mode, then press **REC**. During playback,
  recording begins at the currently played row in that column, regardless of the
  tapped row or browsed section. While stopped, REC arms main **Play** and capture
  begins at the selected section's first step.
- Normal models can start during playback. In **Loop → Overwrite**, REC acts as a
  cassette-style overwrite switch: capture keeps running across loop boundaries.
  New audio overwrites the tape positions it reaches, preserving other recorded
  positions. Turning REC off (or stopping transport) retains the **latest audio
  at each position**, including a newer partial overwrite. Before the first full
  circuit, the sample contains just the recorded path. This supersedes the older
  latest-complete-pass rule. Only one sample is published, after cleanup;
  passes do not accumulate sample-bank slots or layer onto the original audio.
  Input/reference are spooled through bounded queues to disk. REC can stay on
  for many loops; Overwrite selects the newest loop without a fixed duration guard.
- In **Loop → Overdub**, all passes are retained and processed continuously after
  Stop. The cleaned passes are folded onto one loop and mixed with the existing
  column once. Later silence never replaces earlier singing. One combined sample
  is published at the section's first row; its audio preserves the punch position.
- The Overwrite Loop sample stays at its **original punch-in step**, including after wraps.
  Cleanup processes the latest chronological tape window, then rotates it back
  to that anchor. A duration-preserving 5 ms raised-cosine crossfade, using actual
  captured model context, smooths the overwrite join and circular file seam.
  Partial takes retain their existing edge fades. Native publishes the fixed
  `take_start_step` through the existing seqlock prefix.
- During capture, the grid remains vertically scrollable. Cell selection/editing,
  drag/drop, layer changes, step controls, section swipes and side/edit buttons are
  locked; the recording controller stays reachable. The second REC tap reaches Stop while transport
  continues; SAMPLE/MIC/parameter/settings changes remain disabled while busy.
- REC suppresses playback in its destination column, including voices already
  sounding at punch-in. Voice-specific velocity smoothing and note-off preserve
  shared samples in other columns; upcoming triggers are suppressed through
  cleanup/publication. Calibration's quiet loop retains its backing.
- Recording replacement clears overlapping placed sample cells in that column
  when the cleaned take commits. Coverage follows native rendered rows, wraps
  with Loop mode, and includes older samples whose duration/tail overlaps the
  recorded path. Other columns, untouched cells and shared audio files remain.
  Original cell snapshots are validated before the entire replacement; the
  clears and new sample placement form one table transaction and undo checkpoint.
  Cancellation or processing failure before publication leaves the cells intact.
- **Song mode** records continuously from the playing/selected section through the end
  of the song, or until REC is turned off. Each section produces **one sample covering all its repeats**.
  Sections of different lengths and repeat counts retain their actual audio-clock
  boundaries. Live punch-in places the first sample at the **currently played
  step**; stopped capture and all subsequent sections use the **section's first
  step**, always in the selected column. It does not duplicate takes per
  repeat. Stop saves completed sections plus the current partial section; an
  interval shorter than the existing 50 ms minimum is omitted.
- Song input and speaker reference are continuously spooled to temporary files
  by a worker using bounded rings. The audio engine stays running across section
  changes; no model, file, allocation, or mic restart occurs in a handoff callback.
  Cleanup and publication run sequentially after capture. Each saved sample has
  the existing 5 ms fades, and carries a persisted `play_once` cell flag so Song
  playback sustains it through repeats instead of restarting it each loop.
  Ordinary samples and Loop-mode triggers retain their existing behavior.
- In the restored all-experiments profile, **Calibrate → Vocals** requires **Loop mode**. The first loop shows **STAY
  QUIET**; the second shows **SING NOW** and records the voice. Only the voice
  loop becomes the sample. Stop during calibration cancels; Stop during singing
  saves a partial voice take. Keep the phone still and volume unchanged.
- Processing/sample publication may take a few seconds. The next Play plays
  the new voice and existing samples; it can queue while the take is preparing.
  **REC** explicitly starts or arms another recording when processing is complete.
- Final audio is assigned to an available sample-bank slot and its capture-start
  row in the selected column as a private project asset. No duplicate
  Microphone-library entry is created.
  Existing shared samples are not overwritten.
- Bottom/Omnidirectional microphone, 48 kHz capture, one AVAudioEngine rendering
  SunVox and capturing input/reference, Apple voice processing off, no monitoring.
  Front-mic selection was rejected and removed from the demo UI.
- Recording backing defaults to **0 dB**. Manual −6/−12/−18 dB choices remain
  internal test controls. Recording/preparation must not leave ordinary playback quieter.
- No arbitrary per-section/per-loop recording timer is imposed. Capture uses
  bounded spools and disk files; processing uses disk-backed scratch audio.
  Each destination still needs a free, unreferenced bank slot. Real storage,
  RIFF and engine resource limits remain; failures preserve the destination.
  Calibration remains an internal Loop-only experiment.

### Recording progress in the grid

While REC is on and playback runs, the actual capture-start row keeps its full
sample color and shows a microphone marker. Cells below it in the
same column fill one step at a time through the current playhead row at **10%
opacity**.
Starting REC halfway through playback does not instantly fill earlier steps. Existing
playhead borders remain visible. The trail wraps to the top while the microphone
marker stays at its original punch-in row. Recorded rows remain filled; after one
full circuit the whole column's path remains recorded as new audio overwrites it.
Song transitions begin filling at the next section's first row; the initial live
section begins at the punch-in row. REC-off/Stop
clears the temporary preview. It does not create sample references in trailing
cells; the final take is still assigned once to its actual saved-interval start.

The preview uses the existing `currentStepNotifier` and a narrow microphone
state selection. No extra timer or native polling path is introduced.

**Column update verification (2026-11-06):** 37 targeted Flutter regressions pass, including
actual grid taps, borderless full-column selection, exact 50% trail color through
the current playhead, SAMPLE mode restoration, stopped/live destinations and
native-selected placement and live REC through the scoped editor lock. Targeted
analysis has no errors or warnings; existing style notices remain. Native
cassette tests pass under AddressSanitizer/UndefinedBehaviorSanitizer, covering
partial/full windows, progressive overwrite, duration preservation and smooth
joins. The cassette update passed the signed iOS release build and was installed
and launched on the iPhone 14. Phone listening checks remain pending.

### Project-only audio and bank reuse (2026-11-05)

The user does not want microphone takes saved as a separate collection. Normal
recording now publishes the recorder's final WAV directly as project audio,
without copying it into the Microphone library or registering a custom-library
entry. Final audio is retained as project data for playback, reopening and undo.
Raw microphone/reference archives, intermediate model exports and take-diagnostic
JSON are off by default; explicit developer runs can enable
`HP_MIC_TAKE_DIAGNOSTICS=1` (or the existing `HP_MIC_NEURAL_CHECK=1`). Historical
experiment notes below describe older diagnostic behavior.

The reported bank-full error was reproduced from an approved local copy of the
phone project snapshot: all 100 user slots were occupied, but only eight slots
were referenced by cells. Older unreferenced Mic recordings remained in the
runtime cache. Recording and ordinary cell-sample selection can now release such
unused Mic cache entries when they need space. Native validation protects every
cell reference, processing samples, the preview slot and unrelated samples.
Library/project audio files are retained, so earlier project/undo references can
still resolve. There is no bulk deletion of existing recordings.

The project-only publication, slot-reuse and REC-paced fill fixes pass 36 Flutter
regressions, native cache validation/file-retention tests and the signed iOS build.
This version is installed and its running process verified on the new iPhone 14;
recording/listening confirmation remains with the user.

### Live and latched REC verification

The current source adds direct REC during playback, continuous Loop overwrite,
and REC-off without stopping transport. Portable native checks cover cassette
rotation, partial overwrites, exact-boundary Stop and circular-buffer
windows across wraparound. Dart tests cover live start without transport restart,
REC latch/off, stopped arming, Song section changes during async setup, Stop during
setup, rapid REC taps, and the REC button remaining clickable during capture. Grid checks cover the
selected column, circular playhead range, stable anchor, reserved color slot and delayed
native prefix publication without changing cell contents.
The cassette update is installed and launched on the iPhone 14. It passes
**37 targeted Flutter tests**, targeted analysis (no errors/warnings, existing
style notices), native cassette sanitizers, the iOS native syntax check and the
signed release build.

The subsequent overlap/playback fix passes 25 targeted Flutter regressions,
native coverage/publication sanitizer checks, duration/cache retention checks,
and a real SunVox render: the recorded column's old tail and retriggers disappear,
while another column playing the same Sampler remains sample-identical. Both
the host test engine and iPhone static engine were rebuilt for the new hook.
The signed phone build was installed and launched on the iPhone 14. Physical
recording checks remain pending.

Deleting a sounding cell now stops its native voice on the next render block,
using Sampler velocity smoothing before note-off. Native track state remembers
the trigger's pattern/row, so another cell using the same sample keeps playing;
deleting an inactive row does not silence the current voice. A matching cell
preview also stops on deletion. Unloading a bank sample stops its voices and
preview and suppresses stale pattern triggers for that unloaded slot. Real
SunVox renders cover live deletion, shared samples, inactive deletion and bank
unload; the microphone suppression audio regression and native table tests pass.

These new recording behaviors need phone listening checks: run several loops,
turn REC off halfway through the next pass, and verify that its newest audio
replaced only the touched tape positions, with no sample movement or seam click.
Then try stopping before any full circuit completes, live MIC
preparation, Song REC/off, and saving/reopening the resulting sample.

### Recorded-sample playback drift (2026-11-06, source fix)

The iPhone 14 report prompted a capture-to-playback trace. A deterministic host
render reproduces **accumulating playback drift**, without microphone hardware or
voice-isolation inference: `sunvox_wrapper.mm` used event note **60** for pitch
ratio 1. WAV import sets the Sampler root to zero-based note 60, but SunVox's
public pattern/event notes are **one-based** (`0` means no note). Neutral playback
therefore played one semitone low, at approximately `2^(-1/12)` speed. A fixed
capture-latency adjustment cannot repair this time-dependent error.

Measured with known markers in a 30-second WAV, rendered by the current native
SunVox engine at 48 kHz (positive offsets mean late):

| WAV rate | Before: marker at 0.25 s | Before: marker at 25 s | After: maximum absolute marker offset |
| --- | --- | --- | --- |
| 16 kHz (DTLN rate) | +14.833 ms | +1485.583 ms | 0.354 ms |
| 44.1 kHz (NKF → Vocals rate) | +14.896 ms | +1492.062 ms | 0.062 ms |
| 48 kHz (wideband) | +14.875 ms | +1489.042 ms | 0.021 ms |

After-fix maxima include preview, two Loop passes and two Song sections. The
fixture uses the production downsampler/resampler but bypasses neural inference;
it isolates playback rate from model quality and acoustic latency. With the note
alone corrected, the default Sampler pitch table still leaves approximately
3–5 ms error at 25 seconds. Sampler's exact-frequency controller 121 removes
that residual apart from fixed-point frame stepping and sample-rate conversion
rounding. This is not a claim of sub-millisecond acoustic alignment on the phone.

Trace and scope:

- `ios_mic_recording.mm` uses one AVAudioEngine with 48 kHz input and SunVox
  output. Host timestamps crop capture/reference and mark Loop/Song boundaries;
  sample timestamps detect discontinuities. Mach timebase conversion is
  `1e9 * denom / numer` ticks/second. Missing buffers fail capture rather than
  silently shortening a take.
- `process_take()` places the continuous streams in host-time coordinates,
  downsamples to 16 kHz and optionally resamples to 44.1 kHz for VOCALS. DTLN
  removes its fixed overlap delay, NKF returns the original frame interval, and
  VOCALS writes overlapping chunks into their original output coordinates.
  Cleanup crops the interval at the actual output rate. Loop cassette rotation
  changes the start position without changing frame count; Song crops each
  section including repeats. WAV headers use the matching cleaned sample rate.
- The worker loads the saved WAV into unused layer/preview Samplers before
  native publication. Sample-bank neutral pitch is 1; table placement and the
  existing versioned native state/FFI path remain authoritative. The defect was
  the subsequent ratio-to-event-note conversion, shared by pattern generation,
  live cell updates, direct triggers and previews.
- `native/sunvox_sample_timing.h` now owns that conversion and enables exact
  sample-rate playback after loading. Both worker publication and ordinary
  sample/project loading use it. No Dart timing compensation, FFI layout change,
  audio-file rewrite, capture-clock adjustment or model change is needed.
- This also fixes ordinary imported samples, since they used the same mapping.
  Neutral samples now sound one semitone higher than the incorrect old playback.
  Existing manually compensated pitch settings are retained, not migrated.

`tool_tests/mic_sample_playback_timing_test.cpp` renders real SunVox audio with
markers at 0.25, 2, 10 and 25 seconds, reproduces the old error, and checks the
shared production load/note policy at all three rates. It covers preview, Loop
retrigger, Song section transition, variable render blocks, and intentional
half/double-speed pitch. It links against a freshly built host SunVox static
library; it does not mock the sampler's playback clock. Existing sanitized
native timing, cassette overwrite, Song spooling/repeats, replacement and
resampling tests also pass, as do real-engine column suppression/deletion tests.
The 38 targeted Flutter microphone tests pass; targeted analysis has no errors
or warnings (62 existing style infos remain). The unsigned iOS release build
also passes. At the user’s subsequent installation request, the signed release
was built, installed over the existing app on the iPhone 14 and launched on
2026-11-06. The running app process was verified; no uninstall was performed.

Phone listening verification remains: record
spoken beat counts near the beginning and at 10–25 seconds using both bundled
models at neutral PITCH. Check Loop before/after a wrap and a partial overwrite,
then Song with unequal section lengths and repeats, including live punch-in and
REC-off. Replay after save/reopen and compare the early/late counts. Any remaining
constant offset must be measured separately from a growing offset. Acoustic
input/output latency, model-specific transient shifts, seam quality and handheld
speaker bleed have not been established by the synthetic regression. The timing fix is now installed on the iPhone 14; no commit was made.

### Song recording verification

The microphone bridge now follows the app's
[native state synchronization pattern](../../native_state_sync_pattern.md):
`MicRecordingNativeState` → `MicRecordingBindings` → `MicRecordingState.syncFromNative()` via
`TimerState`/`SyncFrequencyPolicy`. Meter/time changes use dedicated ValueNotifiers;
the experimental inline lookups and independent Dart polling timer are removed.
The native worker publishes a coherent seqlock prefix; audio-clock boundaries and
disk/model work stay native. A cancellation generation prevents project switches
from reusing recording buffers before the worker acknowledges cancellation.

Portable native checks cover continuous frame partitioning across unequal
sections, repeated loops, partial Stop, zero-valued faded edges, ring wraparound,
backpressure and concurrent producer/worker ordering. Dart checks cover distinct
destination reservations and the duration check including repeats, alongside the
MIC UI/transport regressions. Compilation and these checks do not establish a
listening verdict for actual phone transitions.

On the phone, record a held vocal through three sections with different lengths
and repeat counts, then replay in Song mode. Check that each section has one
sample, the voice does not restart at its internal repeats, and neither capture
nor replay clicks at the handoffs. Repeat with Stop midway through a later section
and exactly at a handoff, then save/reopen and verify the same playback behavior.

### New iPhone 14 deployment (2026-11-05)

The existing release initially stayed on a white screen on the new phone while
working on the older phone. Rebuilt with `flutter clean` followed by
`flutter run --release -d NEW_IPHONE_ID --no-resident`, preserving the installed
app's data. Stale diagnostic launch requests and Xcode's lingering LLDB session
were stopped during diagnosis. The rebuilt app reports completed initialization,
the native playback engine initializes, and the user confirms it now opens.
No application-code change was needed; these steps do not isolate a single
proven cause. The latest PITCH label and GAIN → DIST → RVB header order are
included. Microphone quality and section-handoff listening checks remain pending.

## Layer/master gain and distortion

Imported samples and recorded voice samples share the same playback buses.
Layer GAIN/DIST settings are per section; master settings are project-wide.
Gain is -12 to +12 dB (0.5 dB steps), and distortion is 0–100% SunVox saturation4
Power. Defaults are 0 dB and distortion off. The insert order is gain → distortion
→ existing output volume; the UI order is **GAIN → DIST → RVB**. Gain at 0 dB
preserves the input level, so distortion still works without a gain boost.

Settings persist in projects/autosave and native undo snapshots, follow section
copy/reorder/delete, and use the existing native-owned state and central FFI
sync. Source files and live microphone cleanup are unchanged by these playback
effects. See [gain/distortion implementation](../sunvox_integration/gain_distortion.md).

## Checkpoint validation and remaining work

- The combined Flutter gain/control and microphone UI/bindings/plan/transport
  suite passed at the earlier checkpoint: **22 tests**. The four cell UI tests were rerun after renaming
  PITCH and reordering buttons and still pass.
- Native audio checks verify neutral buses are bit-identical, gain ratios match,
  and saturation remains finite and bounded. Native state checks cover section
  copy/reorder/delete, snapshot restore and FFI offsets. The earlier Song capture
  checks cover frame boundaries, repeats, partial Stop and ring ordering.
- Targeted Flutter analysis reports no errors or warnings; style notices remain.
  iOS native syntax checks, unsigned release build, signed build, installation
  and launch passed before the final button-only changes.
- The latest UI labels/order are installed on the new iPhone 14. Phone listening
  checks remain pending for held vocals across section boundaries, repeat-free
  playback, partial Stop, save/reopen, successive overdubs, gain/distortion sound
  and normal handheld movement. Compilation and synthetic checks do not establish
  click-free phone transitions or vocal-isolation quality.
- Headphone/Bluetooth routing and street-noise work remain deferred. Only the
  built-in microphone and phone-speaker routes are offered now.

### Native architecture to-do (deferred)

The [native state synchronization pattern](../../native_state_sync_pattern.md)
is in place at the Flutter boundary: a native-owned microphone prefix, bounded
FFI reads, and the central `TimerState` poll. A code review found these remaining
thread-ownership and maintenance tasks. They are not yet implemented:

1. **Keep publication work off the audio callback.**
   `publish_on_audio_thread()` in `native/ios_mic_recording.mm` runs the table
   edit transaction, whose completion synchronizes a whole SunVox section,
   takes locks and can log. Prepare the replacement outside the callback and
   make its audio-boundary commit bounded. Check for playback gaps when a take
   finishes, including long sections.
2. **Give live table edits and render hooks one synchronization contract.**
   `hypnopitch_cell_should_sustain()` and `hypnopitch_cell_should_trigger()`
   read table/sample state during rendering, while commands such as
   `table_clear_cell()` mutate cells without a matching table seqlock write or
   shared native owner. A batched edit transaction only defers pattern sync; it
   is not a concurrency guard. Route live edits through an explicit native
   owner or synchronized snapshot, and protect Flutter-visible table changes.
   Add a concurrent edit/render test; the current single-threaded audio tests
   cannot establish this safety.
3. **Make microphone take configuration ownership explicit.**
   The worker publishes the FFI prefix while the command thread initializes
   ordinary globals such as `s_take_model`. Move per-take inputs into an
   immutable configuration handed to the worker at a defined boundary, and
   audit remaining worker/callback globals. The prefix seqlock protects a Dart
   snapshot; it does not make its source variables safe to access concurrently.
4. **Simplify the native module after the thread boundaries are fixed.**
   Replace numeric capture phases with a named enum and group capture, worker,
   publication and diagnostics state now spread across
   `native/ios_mic_recording.mm`. Keep the existing FFI layout and user behavior.
   Clarify in the synchronization document that a seqlock does not serialize
   writers or replace ownership rules for other native state.

The cassette/overwrite sanitizer checks and real SunVox deletion render passed
at review time. They do not cover concurrent production edits or callback
latency, so this list remains open.

Regression tests live in `app/tool_tests` so they are included in the checkpoint
(the repository's broad `test` ignore rule otherwise hides newly added tests):

```sh
cd app
flutter test --no-pub tool_tests/mic_recording_grid_fill_test.dart tool_tests/mic_recording_live_test.dart tool_tests/bus_drive_test.dart tool_tests/bus_drive_control_test.dart tool_tests/microphone_cell_ui_test.dart tool_tests/mic_recording_bindings_test.dart tool_tests/mic_recording_plan_test.dart tool_tests/mic_recording_transport_test.dart
python3 tool_tests/mic_model_profiles_test.py
```

Build prerequisites, pinned model preparation and the required SunVox device
library rebuild are in [the self-build guide](../microphone_self_build.md). Compiled
model caches and generated libraries are excluded from Git; the model manifest,
licenses, scripts and small NKF source package are included.

## What we tried and what the evidence says

User listening is the quality evidence below. Device integration checks and
synthetic measurements establish different things and must not be substituted
for a successful musical-vocal recording.

| Approach | Result / limitation | Current position |
| --- | --- | --- |
| Earlier dual-output/monitoring approaches and Apple voice-processing AEC | Earlier playback/session problems; dense/loud backing caused disrupted or robotic vocals and leakage. Low speaker volume helped. | Historical approaches; not the active neural capture path. |
| LocalVQE v1.3, **Enhanced** | Decent results mainly with backing reduced to −18 dB; poor full-volume results. | Available comparison. |
| LocalVQE v1.4 adaptive frontend + residual mask, **Echo only** | Did not resolve the preservation/leakage tradeoff. | Available comparison. |
| **DTLN 512** | One of the stronger candidates; processing speed acceptable. Singing preservation needs testing beyond speech. | Simple-path candidate and current demo default. |
| UVR MDX-Net Voc FT, **VOCALS** | Preserves musical vocal sounds well, but also retains vocal samples coming from the speaker. | Useful separation stage; alone cannot distinguish live from backing vocals. |
| **DTLN → VOCALS** | Quieter and trims some sustained-note tails. The stage responsible has not yet been isolated by intermediate listening. | Comparison; gain loss and missing tails must be evaluated separately. |
| Adaptive frontend without its suppression mask, **FILTER ONLY** | Too much playback captured at backing 0 dB. | Not suitable alone in the tested configuration; retained for diagnosis. |
| **FILTER → VOCALS** | Best subjective compromise so far. By the third vocal overdub, earlier vocal tracks were still faintly audible. | Current stronger-cleanup baseline, not a solved result. |
| Public **Deep Echo Path Modeling** checkpoint, Interspeech 2024 | Local PyTorch evaluation underperformed DTLN on our controlled fixtures. | Not ported or bundled. This does not invalidate its paper's different benchmarks. |
| **CALIBRATE → VOCALS** | Initially decent with tolerable lo-fi bleed; a subsequent loud-singing → speech overdub test produced strong singing leakage in the speech sample. Integration/timing/Stop checks pass. | Not reliable for this overdub case; use exported stages and a quiet-to-quiet capture to diagnose it. |
| **NKF / NKF → VOCALS** | User says NKF alone is bad; NKF → Vocals is decent, with no earlier vocals noticed after three vocal samples. VOCALS alone still retains instruments. | Explicitly retained as a final-solution candidate. Validate consistency, musical tails, normal handheld use and longer overdub chains. |

Latest user listening feedback (2026-11-04): an initial **Calibrate → Vocals**
result was decent with some acceptable lo-fi leakage, but a later loud singing
sample leaked strongly into the following speech sample, both recorded in that
mode. Do not treat the earlier tolerance of small leaks as acceptance of this
strong-overdub failure. The user stayed quiet during calibration but may have
changed volume. Saved start volumes were 75% for singing and 90% for speech;
this proves a between-take difference, not a within-take volume change. Changing
volume between takes is compatible with a fresh calibration at the new level.
Both revision-9 stage exports are available locally. The second take's final
gain was −1.68 dB, so output gain boosting does not explain this failure.
Preserve musical voice while investigating the larger residual.

The later intended quiet-to-quiet capture has an **unverified quiet annotation**.
After reviewing file provenance, the user cannot remember the exact performance
and asks to move on to different solutions. Its earlier −0.08 dB template,
roughly 1.7 dB DTLN/FILTER → VOCALS and 0.044 dB frozen-FIR figures are total-signal
energy changes; do not use them as established echo-rejection scores or proof of
cancellation failure. Wanted live voice could contribute to that energy. Keep
the files for diagnostics, but do not gate further comparisons on this case.

The user deleted the previous take from the destination cell before earlier
tests. Accidental reuse of that take was not the explanation. Later experiments
intentionally contain earlier vocals elsewhere in the backing; those are the
real interference that successive overdubs must reject.

**Reference provenance audit (2026-11-04):** the user hears only one voice in
the exported digital reference. The current project snapshot's two voice cells
are newer takes: slot 75 `Mic_1793793666224` and slot 76 `Mic_1793793701886`.
The latter is the output created by the very capture being analysed. Both copied
library files match their project hashes and reconstruct sample-exactly from
their archived final stages. Slot 75 is identified in both digital reference
loops after accounting for playback pitch. The new slot-76 file could not itself
have played as backing before it was produced. Thus the current project's two
voices do **not** establish two playback voices during that capture. There is
not yet proof of a missing-reference bug. The user cannot remember whether they
performed during SING NOW and explicitly wants faster trials of alternatives.
Treat the earlier backing-only interpretation and echo scores as unverified,
without asking more historical questions as a gate. No app code or installed
build changed during the audit.

Capture without backing sounds reasonably good. Higher speaker volume and denser
backing worsen quality. Continuity/clipping checks on affected captures did not
establish a digital dropout explanation. Speaker distortion, acoustic changes
and microphone dynamics remain hypotheses to investigate, not a complete proven
diagnosis.

## Important implementation limits

- DTLN and LocalVQE processing runs at 16 kHz. Upsampling does not restore detail
  removed by that bandwidth or by suppression.
- FILTER → VOCALS subtracts the 16 kHz frontend's estimated echo from the
  original 48 kHz mic, then runs MDX at 44.1 kHz. It preserves upper mic
  frequencies but **does not cancel upper-band echo**.
- Calibration performs acoustic-template subtraction at 48 kHz before MDX.
  Its template comes from the quiet loop. Alignment and constant gain are
  derived from digital playback, never fitted to the live singing.
- Current calibration alignment uses whole-sample shifts. Matching digital
  backing proves neither acoustic repeatability nor cancellation quality. Phone
  movement, hand/posture changes, speaker/mic gain dynamics, first-loop startup
  and reverb carried across loops can all cause residual bleed.
- The existing calibration option always runs VOCALS for the published sample.
  Revision 9 additionally exports the **calibration-only** interval, exact MDX
  input and unscaled vocal output for developer comparison. There is no separate
  calibration-only app mode. See the [comparison guide](../microphone_calibration_comparison.md).
- Current calibration needs the matching complete backing loop. Adding a new
  vocal track changes that backing, so a previous acoustic template cannot be
  assumed valid for the next overdub.

Physical checks passed for calibration followed by one full voice loop, quiet-loop
Stop/cancel with no take created, and early Stop during the voice loop. The saved
WAV excluded the calibration interval; capture/reference had no reported gaps;
automatic completion kept playback running. Short phone checks took about four
seconds to process. They do not establish full-volume singing quality or speed
for every take length.

## Next practical tests

The user wants to keep NKF → Vocals as a final-solution candidate without needing
to establish exactly why it sounds better first. Prioritize short practical tests:

1. **Normal handheld use and musical preservation:** usual speaker volume, ordinary
   hand/posture changes; include an onset, held note, vibrato and a quiet tail.
2. **Longer overdub chain:** extend the encouraging three-vocal result to at least
   five additions. Audition each new sample alone after saving, so the full backing
   does not mask residual earlier voices. Some lo-fi bleed is acceptable; strong
   accumulating old vocals or damaged new voice are failures.
3. **Practical limits and usability:** try sparse/dense backing at normal volume,
   then a somewhat louder physical speaker setting. Check save/reopen persistence,
   repeated Play/Stop, interruptions and processing delay after audio quality is
   consistent. Retain ordinary playback level after recording.

Street ambience and future route-aware headphone cleanup are tracked in the
[separate deferred issue](../street_noise_removal.md). No outdoor mode comparison
or environmental-noise target is required in this speaker-bleed phase.

Resume new model trials only for a concrete issue, such as accumulating old vocal
tracks, lost musical tails, unacceptable normal-motion behavior or excessive
processing cost. Prefer a targeted fix/comparison to another broad model menu.

## Diagnostic experiments (available, not a gate on further trials)

### 1. Separate subtraction quality from vocal-separator damage

Revision 9 implements local stage exports and a Mac listening-export tool; user
singing comparison is the next gate. Follow the
[comparison guide](../microphone_calibration_comparison.md) to compare **the same capture**, using the current workflow:
one quiet loop followed by one singing loop. No second singing performance is
needed. Compare:

1. The voice interval after calibration subtraction, with MDX bypassed.
2. That same interval after VOCALS.
3. Optionally, their delay-aligned difference: what VOCALS removed. Listen for
   wanted sustained notes and tails in that removed signal.

Preserve the raw 48 kHz mic/reference and unscaled intermediate results. Use
matched loudness for quality listening and separately report actual gain changes.
Do not mistake a quiet output for good echo cancellation, or compensate for
missing tails by simply increasing gain. Make these developer comparison tools;
do not add several normal recording steps or cells to the product workflow.

### 2. Measure acoustic repeatability with a quiet-to-quiet test

As a separate optional diagnostic, stay quiet during **both** loops and subtract the first
acoustic pass from the second, without fitting the canceller to the second mic
pass. Export the result before MDX. This measures remaining backing without any
singer to accidentally suppress. Account for cold-start/reverb differences; a
warmup pass or averaged quiet passes can be explored as diagnostic variations.
Those extra passes are not yet approved as the normal recording workflow.
The comparison tool's `--quiet-only` flag reports unscaled pre-MDX residual
energy, including separate startup/remainder regions, without matching loudness.

If cancellation is poor before any singing, first investigate fractional-delay
alignment, acoustic gain stability and template repeatability. If cancellation
is strong and wanted notes disappear only after MDX, focus on the separator or
its strength instead. With real singing, also check non-additive microphone
processing; a clean additive synthetic test does not cover that case.
The intended quiet test's annotation remains unverified. An integer-lag
diagnostic over ±100 ms found its best whole-pass acoustic correlation at zero
additional lag, so a simple large fixed timing offset is not established as the
explanation. Fractional timing, response/gain dynamics and other acoustic changes
remain open. Additional stationary tests must have a specific diagnostic purpose;
stationarity is not an accepted everyday recording requirement.

Latest direction: park this historical case and use rapid same-performance
listening comparisons to assess different approaches. Do not turn its uncertain
annotation into a blocker for new trials or a model ranking.

### 3. Frozen 48 kHz echo-model diagnostic

The first offline FIR experiment is implemented; see the
[method, commands and results](../microphone_frozen_echo_model.md). It fits/chooses
the model solely within the first quiet loop. The selected model achieved
16.39 dB training and 11.34 dB separate quiet validation reduction, but only
0.044 dB on the following user-designated quiet loop. A known synthetic echo
using the same playback reference gave 42.26 dB second-loop reduction. This is
not a useful new recording option. Raw-loop audition revealed an additional voice
line in the second mic pass; the user clarifies that both voices are saved project
playback, supporting the backing-only annotation. The raw clips were unprocessed
diagnostic input, so their audible instruments do not assess isolation quality.
The first-versus-second audible voice count does not by itself prove the digital
backing changed. The installed app is unchanged.

Fit a regularized full-band linear filter from quiet playback/reference data,
then freeze it during singing. Compare it with the acoustic template and current
16 kHz frontend, both with and without the same VOCALS stage. If held-out quiet
captures improve, test nonlinear reference branches to model speaker distortion.
Keep all fitting outside the live voice interval and validate on audio not used
for fitting. The linear offline tool now exists; nonlinear branches and app
integration remain proposals, with no proven gain on the real second quiet pass.

A frozen filter, like a frozen acoustic template, does not by itself satisfy the
handheld-use gate. Use it to diagnose full-band modelling/held-out quiet
performance, not as a promise of motion tolerance. A practical speaker solution
must demonstrate reference-specific rejection while the acoustic path changes,
without erasing the new musical voice.

Unlike matching a whole acoustic waveform, a fitted echo model might learn from
a shorter representative excerpt and apply to other backing material. That could
reduce calibration friction, but depends on sufficient excitation and a stable
signal path; short or reusable calibration is not currently supported or promised.

### 4. Expand models only when the comparisons identify a need

Other vocal-stem separators remain candidates if they preserve musical voice
better. Larger speech enhancers, NKF comparisons, custom nonlinear neural echo
prediction and singing-trained reference-conditioned separation remain research
options, not the immediate implementation plan. The reviewed research did not
identify a verified turnkey model for our exact full-volume, same-singer overdub
scenario. Training a custom model is not yet a product commitment.

Running VOCALS independently on the mic and acoustic backing and then subtracting
the stems is a lower-priority experiment: separation is nonlinear, so the backing
estimates can change when live singing is present. Cancellation before separation
remains the primary baseline. Removing backing vocals from audible playback is
a distinct UX tradeoff and would require an explicit user choice.

## Gates for keeping a processing option

- New vocals retain pitch, vibrato, onsets and quiet tails at usable level.
- Existing vocals, including the same singer, do not accumulate noticeably across
  successive overdubs. Test at least the observed third-overdub failure and use
  longer repeated-overdub tests before claiming reliability.
- Backing playback remains clear and returns to normal level after recording.
  Compare physical speaker volumes with fresh captures; scaling a saved file is
  not a simulation of changing speaker distortion.
- Silent-user recordings reveal leakage; singing captures reveal preservation.
  Use both, plus controlled additive mixtures with an isolated singing target.
- Compare identical captures across pipelines. Keep synthetic scores, physical
  integration, actual simultaneous-recording quality and user preference distinct.
- Processing time, memory and route/interrupt recovery stay acceptable on the
  target phone. Save/publication must not disrupt SunVox playback.
- A calibrated option must noticeably outperform the simpler paths often enough
  to justify its extra step. If its improvement is marginal or fragile, favor the
  simpler user flow and continue investigating internally.
- The everyday built-in-speaker path must tolerate normal handheld movement.
  Requiring a completely still phone is acceptable for a controlled diagnostic,
  not evidence that the everyday usability gate has passed.

## Handoff boundaries

Diagnostic exports, singing/speech capture comparisons and the first quiet-to-quiet
measurement are complete. The quiet result exposes poor subtraction before MDX;
the user additionally rejects a stationary-phone requirement for everyday use.
The first full-band frozen FIR learns the first quiet pass but fails to improve
the second in total-energy terms; a matching synthetic check succeeds. A later
project/file audit shows the second current voice file was created by that capture,
so its presence in today's project does not establish playback during recording.
The user cannot remember that performance and requests moving on. Do not treat
its energy as echo rejection, and do not block further trials on reconstructing it.
NKF and NKF → VOCALS comparisons are exported alongside the current calibrated
result; the user then requested building/installing the solutions themselves.
Both are now integrated in source revision 10, with
[self-build instructions](../microphone_self_build.md). Next is user phone testing
of the two new immediate-recording modes, without a quiet calibration loop.
Latest user decision narrows this to **NKF → Vocals** as the working candidate:
validate consistency before exploring further approaches. Street noise is a
separate deferred issue and should not expand the current speaker-bleed work.
Keep the handheld-use gate; do not add normal calibration steps. Musical preservation still needs
listening to the exported stages; quiet energy scores cannot establish it.
Preserve DTLN 512 and
FILTER → VOCALS as comparison baselines, bottom input, normal-volume defaults,
no monitoring, and the ordinary selected-cell/sample-library flow. Keep later
headphone work separate from the hard built-in-speaker isolation experiment.

The experiment log contains model pins/licenses, native/Dart file locations,
device checks and raw-cache formats. Calibration archives additionally contain
48 kHz playback references and quiet-loop markers for reprocessing. Audio stays
local; transient recordings/comparison artifacts are not committed to the repo.

---

Snapshot of `app/docs/features/microphone_architecture_review.md`:

# Microphone architecture and scope review

Reviewed 2026-11-08 on `microphone`, including the uncommitted working tree.
Compared with local `master` (`2597e693bc5df`) and the previous branch commit
`141e306` (`Implement microphone sampling and layer/master drive`). No runtime
code, staging, commit, merge or device installation was changed by this review.

## Assessment

The core design fits the [native state/FFI architecture](../../native_state_sync_pattern.md).
Native table, sample bank, transport and microphone state remain authoritative.
Flutter sends commands and displays accepted native results. Capture, model
inference, WAV creation and playback publication stay native. Prepared events,
read buffers and retained sampler resources have specific lifetimes; they do not
become independently editable project state.

The scope has grown beyond an initial microphone implementation. Most safety
mechanisms are justified by uninterrupted playback and safe resource ownership.
The largest extra mechanisms are cold/structural undo during playback and the
offline Overdub mixer. They support requested behavior, but should be reviewed
separately from capture/model integration. Some diagnostic and duplicate helper
code can be simplified without changing the architecture.

**Do not call the safety work complete yet:** this review reproduced an unguarded
worker metadata read and an Android cancelled-output cleanup gap. Both have
small fixes within the current design; neither requires a new edit owner thread
or command framework.

## What makes the change large

Approximate source inventory before this documentation update, against `master`,
including intended untracked files and excluding unrelated `wav_sample_picker/`:

| Area | Files | Added text lines | Removed text lines |
| --- | ---: | ---: | ---: |
| Flutter | 33 | 2,936 | 458 |
| Application native code | 47 | 6,619 | 250 |
| SunVox source/API | 6 | 182 | 8 |
| Platform/build configuration | 9 | 194 | 1 |
| Vendored libraries/headers | 38 | 26,627 | 0 |
| Tests | 42 | 5,101 | 0 |
| Documentation | 18 | 3,851 | 49 |
| Model/build tools | 11 | 1,140 | 0 |
| Model inputs/licences | 12 | 526 | 0 |

This is about 216 files and 47,000 added text lines; over half are vendored code.
Application code plus the SunVox changes account for about 9,700 added lines.
Binary model/runtime sizes are additional; ignored downloaded artifacts are not
part of this source inventory. Android model payloads alone are about 103 MiB.

The previous branch commit already contains microphone work **and layer/master
gain and distortion**: 117 files, about 11,400 additions against `master`.
Reviewing only `git diff HEAD` misses that scope and all untracked additions.
An eventual merge therefore includes more than “initial microphone setup.” Keep
the unrelated sample-picker directory out of the microphone staging set.

## Ownership and playback boundary

| Stage | Owner and constraint |
| --- | --- |
| Flutter commands/read results | Existing FFI entry points and timer; table/bank results are guarded copies with rebased pointers. Dart never edits the canonical buffers. |
| Native project edits | Existing table/bank/undo entry points share `native_state_mutex()`. Short mutations also exclude the SunVox renderer. |
| Capture | Platform audio callback appends to bounded spools; no model inference or file writes on that callback. |
| Processing | Existing native worker drains files, runs the selected model and prepares a WAV plus section events. It must copy shared metadata under native ownership. |
| Mic publication | `NativeAudioEditLock` tries ownership without waiting; busy work remains pending. Commit validates generation/destination/dependencies and copies prepared data. Overdub waits for the exact Loop boundary. |
| Undo/redo | Native command prepares resources/events away from the audible arrangement, then applies one coherent restore. The Flutter isolate transports the command; it owns no history copy. |

The two locks serve different readers: the native control mutex serializes
commands/workers; the SunVox sound mutex excludes rendering during canonical
edits. Version counters and `table_mark_content_changed()` detect/invalidate
changes, but cannot replace either lock or extend a borrowed pointer's lifetime.
The audio boundary may **try** native ownership; it must never wait for a worker.

## Complexity worth keeping

- **Generation checks and callback-drain cancellation:** background/navigation
  cancels unfinished takes; project resources stay alive until native
  acknowledgement. A stale model/load completion cannot publish into a new job.
  Retaining the prepared foreground microphone graph avoids repeated mode-switch
  initialization while shutdown still releases input safely.
- **Prepared publication and protected reads:** worker preparation, short render
  exclusion, table/bank read buffers and snapshot version checks address actual
  cross-thread ownership. Android must keep SunVox slot locking enabled rather
  than use `SV_INIT_FLAG_ONE_THREAD`.
- **Separate platform adapters:** iPhone uses AVAudioEngine/Core ML; Android uses
  native capture and TFLite/ONNX. Both expose DTLN, NKF → Vocals and No processing.
  Shared pure timing/DSP/publication helpers are useful; forcing the capture or
  runtime implementations into one class would add abstraction without removing
  their different platform contracts.
- **Timing and reference correctness:** neutral event note 61, exact-rate sample
  loading, mono speaker/reference agreement, strict built-in routing and 5 ms
  WAV edge fades prevent previously observed timing, echo and wrap problems.
- **Spools and scratch files:** removing the artificial take-duration cap requires
  duration-sized work off the callback. Unlinked, disk-backed buffers are a small
  allocator/helper rather than another audio engine. Disk space, processing time,
  page residency and RIFF/engine bounds still scale with the take.

The six-file SunVox fork change supplies render hooks, nonblocking exclusion,
transport/pattern queries and sampler voice ownership. Capture and models remain
outside the fork. Its contracts, rebuild requirements and checks are recorded
in the dedicated [MODIFICATIONS.md](../../../native/sunvox_lib/MODIFICATIONS.md),
which remains mandatory for future library source changes.

## Largest additions and simplification opportunities

| Addition | Why it exists | Recommendation |
| --- | --- | --- |
| Resident and cold undo, section identities, prepared structural restore | Keep backing audible even when undo needs an evicted sample or changes section layout. Staging into a live sampler would interrupt that module. | Keep for the agreed smooth-playback behavior, but review as its own change. A smaller “stop/defer cold undo” design would change that behavior. |
| Offline Overdub mixer | Fold every newly recorded pass onto one Loop and mix the previous column once after processing. | Keep isolated and optional; Overwrite remains the default. Avoid growing it into a general software playback engine. |
| Model experiments, calibration and self-check paths in the iOS recorder | Earlier model research and developer diagnostics. | These are not needed for the three current user choices. A later focused cleanup can isolate diagnostics behind a build boundary while preserving research tools/provenance. |
| Android filter-only path and LocalVQE frontend | Earlier Android listening option, no longer accepted by the current model setter/UI. | Candidate removal from the focused shipping path after verifying callers and build dependencies. |
| Similar PCM16 WAV writers | Mono takes on each platform and stereo Overdub. | Share a small writer with identical failure cleanup. The older `wav_writer.mm` writes float32; replacing calls blindly changes the format. |
| Undo event storage uses `MicPreparedPublication`; cold restore calls `sample_bank_prepare_mic_decoder()` | Reuses the existing event encoder and decoder preparation. | Keep the reuse; separate/rename the small generic event/resource pieces when touching this code. Undo should not need microphone-specific publication metadata. |
| Numeric capture phases and model profile duplication | Existing controller progression and build/asset tooling. | Named phases and one model manifest would improve readability. Neither needs a generic state-machine or processor registry. |

Overdub produces **one stereo WAV** at the section's first row. It bakes source
gain, pan, offset and pitch, leaving layer FX live. Its resampler and short release
approximate SunVox behavior; they are not an offline render of the actual Sampler.
Passing the saved-WAV tests does not prove identical output for every existing
pitched/offset column. This is the main feature-specific parity limitation.

## Remaining findings from this review

### 1. Worker reads canonical sample pitch without ownership — high

Android `load_recording_section()` obtains a borrowed `Sample*` and then reads
`sample->settings.pitch` while calculating overwrite coverage
(`android_mic_recording.cpp`, around lines 348–350). The iOS worker has the same
pattern (`ios_mic_recording.mm`, around lines 768–772):

```cpp
const Sample* sample = sample_bank_get_sample(old.sample_slot);
// Getter returns a canonical pointer; it does not acquire/retain ownership.
const double pitch = old.settings.pitch > 0 ? old.settings.pitch
    : sample && sample->settings.pitch > 0 ? sample->settings.pitch : 1;
```

`sample_bank_set_sample_pitch()` holds `NativeStateLock` when writing this field.
The reader does not. Locking a later duration getter does not protect the earlier
dereference. UI edit gating reduces opportunities but is not native ownership.

A temporary host harness called the actual Android processing/coverage path
while a controlled writer changed the sample pitch under the real native mutex.
ThreadSanitizer reported the read/write race; `atos` resolved the read to
`android_mic_recording.cpp:349`. Engine/model dependencies were controlled; this
is a production-path contention reproduction, not a device UI reproduction.
The iOS analogue was inspected in source, not tested with device TSAN.

**Small fix:** copy section geometry and required sample metadata/durations under
one short native ownership scope, then compute from those private values. Hold
no render lock across file reads, model inference or the whole processing pass.
Extend the ownership regression to this path before closing the finding.

### 2. Android cancellation can retain an unpublished output WAV — medium

In worker phase 3, `load_recording_section()` can finish writing `published_path`
after cancellation changes the generation. Android skips the phase transition
but does not remove that successful output. Phase 9 removes raw mic/reference
spools only. iOS explicitly unlinks its successful output on this mismatch.

A temporary harness injected cancellation immediately after the production WAV
writer closed its output. Native acknowledged Ready with no publication, but the
unreferenced WAV remained. Repeated cancelled takes can accumulate disk usage.
The mono WAV writers also lack the Overdub writer's unlink-on-write-failure
behavior; that partial-output case was source-inspected, not disk-fault tested.

**Small fix:** make the job own unpublished outputs and clean them after work
drains on cancellation/failure. Transfer ownership only on successful publication.
Never delete an asset referenced by committed state or undo history. Include a
deterministic cancelled-output test and write-failure cleanup check.

## Verification and practical limits

Fresh review checks: **59 focused Flutter tests pass** across mic controls,
transport/planning, grid selection/fill, FFI layout, pending undo and bus drive.
Native Overdub/cancellation/long-take/scratch checks pass; the real-engine
publication and wrap regressions also pass. The Overdub regression preserves the
first voiced pass through two silent later loops in the saved WAV. Scratch DSP
matches heap output. Wrap checks cover 16/44.1/48 kHz.

The two targeted audit harnesses above expose gaps outside those passing checks.
They were kept under `/tmp`; they do not modify phone data or repository tests.
Existing host sanitizer runs do not instrument the prebuilt SunVox archive.
No new device tests or build/install were performed for this documentation review.

Prepared commits do no file loads or C++ allocation, but their bounded work can
cover up to 2,048 rows × 20 columns. Existing isolated Redmi timings are useful,
not worst-case guarantees under UI, FX, capture and storage pressure. Pattern
creation/capacity growth still takes render exclusion during preparation; cold
undo can hold native control ownership long enough to delay FFI/UI reads even
while audio continues. Long scratch-file preparation and some processing loops
also have coarse cancellation points. Lifecycle interruptions, long listening
and maximum-layout load remain device-validation work.

## Recommended next step

Fix the two reproduced gaps with local ownership/cleanup changes first. Keep the
current architecture and the requested playback behavior. Avoid a broad cleanup
refactor in the same change.

For review, separate the existing work into: (1) native ownership and seamless
restore, (2) capture/models/build packaging and basic MIC/REC persistence,
(3) playback timing/reference/edge corrections and SunVox hooks, and (4) Overdub
plus UI refinements. These are review boundaries, not an instruction to cherry-pick
dependent code blindly. Account explicitly for the gain/distortion work already
in `141e306`, intended model/runtime source inputs and fork rebuilds. Preserve
all unrelated work. Commit/merge remains pending.

---

Snapshot of `app/docs/features/microphone_premerge_review.md`:

# Microphone pre-merge review

Reviewed 2026-11-07 on `microphone`, including its uncommitted implementation.
Requested future commit message: `initial microphone setup (only built-in)`.
No commit or merge was performed during this review. Fix the concrete regressions
below before merging into `master`.

## Current review checkpoint (2026-11-08)

The [architecture and scope review](../microphone_recording_status.md) is the
current assessment of the whole branch and working tree. It supersedes the old
progress summary here. The numbered findings below preserve the original
problems and rationale; they do not all describe the current implementation.

| Original finding | Current source status |
| --- | --- |
| 1. Android cancelled publication | Conditional phase/generation transitions and callback draining protect publication. A separate cancelled-output WAV cleanup gap was reproduced in the new review. |
| 2. Shutdown lifetime | Background/navigation cancels, releases input and awaits native acknowledgement before project resources are freed. |
| 3. Full-mix REC with retained mic graph | Gating checks MIC mode/busy work, allowing an idle prepared graph in SAMPLE mode. |
| 4. Android reference downmix | MIC capture routes the same mono downmix to the speaker and model reference; ordinary playback stays stereo. |
| 5. Native ownership and reads | Canonical edit guards, render exclusion and guarded table/bank UI buffers are implemented. A worker's borrowed sample-pitch read still bypasses ownership on both platforms. |
| 6. Audio-boundary editing and restore | Workers prepare microphone events; publication tries ownership without waiting. Undo prepares resident/cold audio and structural events before coherent commit, preserving playback. Preparation lock duration under full device load remains a validation limit. |
| 7. Stopped Loop destination | Destination/period resolve at playback start; live punch-in keeps its anchor. |

Android no longer enables `SV_INIT_FLAG_ONE_THREAD`, so SunVox slot locking is
active. Sample residency is bounded by existing slots. Cold undo stages only in
idle, logically empty slots; failed preparation leaves state/history unchanged.
Shortening a section preserves a valid step/clock; removing the playing section
restarts the previous surviving section at step one, or the first if none precedes
it. No new global owner thread or generic command framework was introduced.

Fresh review checks pass 59 focused Flutter tests and the native
Overdub/cancellation/long-take/scratch/publication/wrap regressions. The new
review's targeted harnesses reproduce the remaining ownership and cleanup gaps;
passing earlier sanitizer checks did not cover them. Prior signed packages were
update-installed and launched on both phones; no build/install was performed by
this review. Full-load device timing and lifecycle interruptions remain open.
See the [safety plan](../microphone_recording_status.md) for implementation history and
the new review for the two narrow fixes required before merge.

## Scope and architecture assessment

Compared the working tree with `141e306` (`Implement microphone sampling and
layer/master drive`) and the branch base, local `master` at `2597e69`
(`Checkpoint current work before microphone demo`). The microphone branch already
contains layer/master gain and distortion in that earlier commit; merging it
will include those changes too. The unrelated untracked `wav_sample_picker/`
directory should remain outside the microphone commit.

The Flutter boundary follows `../native_state_sync_pattern.md`: a native-owned
microphone prefix, matching FFI offsets, bounded three-attempt reads, a projection
in `MicRecordingState`, and polling through the existing `TimerState`. Capture
boundaries, overwrite decisions and processing run natively. Final WAVs use the
normal sample bank and project snapshot path. No separate microphone take library
is added by the current publication workflow.

The implementation now distinguishes version notification, native ownership,
render exclusion and resource lifetime. Publication uses prepared events instead
of the former general editing transaction. The remaining unguarded worker read
shows why that ownership contract must cover actual pointer dereferences as well
as writers. The [new review](../microphone_recording_status.md) documents that
reproduction and the scope/simplification assessment.

## Original findings and rationale

These are the initial review findings, retained for context. Consult the current
checkpoint above and the new review before treating an individual description
as current code behavior.

### 1. Android cancellation can still publish a cancelled take — high

**Fixed in source 2026-11-08; original finding follows for context.**

In `native/android_mic_recording.cpp:345`, phase 5 loads the sample, then stores
phase 6 unconditionally. `mic_recording_cancel()` changes the generation and
phase, but neither that transition nor `commit()` verifies the job generation.
The cancellation can therefore be overwritten and the audio callback can publish
the cancelled take. `MicRecordingState.cancelAndWait()` accepts any non-cancelling
phase with the new generation, so this also undermines the project-switch guard.

Reproduced with the actual Android recorder source and a controlled sample-loader
stub: cancel during loading produced phase 6, then one sample publication and a
changed cell. Expected: no publication. iOS already checks the generation and uses
compare/exchange for this loading transition. Android needs the same ownership
contract, including waiting for an in-flight capture callback before reusing
buffers after cancellation.

### 2. Android shutdown blocks the caller through processing — high

**Fixed in source 2026-11-08; original finding follows for context.**

`native/android_mic_recording.cpp:400` sets phase 0 and joins the worker without
incrementing its cancellation generation. The processing functions check that
generation, so an in-progress multi-chunk take continues processing until it
returns. `MicRecordingState.suspend()` and `dispose()` call shutdown synchronously
from Dart, including when the app backgrounds. This can hold the UI for the
remaining processing duration. Even with a cancellation token, a running ONNX
inference is not currently interrupted between the model's internal operations.

Cancel the job before teardown, make the wait asynchronous to the UI, and prevent
stale work from publishing during shutdown. iOS increments its generation but
also joins synchronously; its teardown should be included in that lifecycle audit.

### 3. Full-mix REC is blocked after MIC → SAMPLE — medium

**Fixed in source 2026-11-08; original finding follows for context.**

`lib/screens/sequencer_screen_v2.dart:2384` still rejects full-mix recording when
`mic.enabled` is true. With the new retained graph, SAMPLE leaves phase 1 active,
so `enabled` stays true. The message asks the user to select SAMPLE even when it
is already selected, and the new `RecordingState` release callback is never
reached. Gate this action by the selected mode/busy state, then release the idle
graph before starting full-mix capture. This is a regression from retaining the
graph across stopped mode changes.

### 4. Android's echo reference omits the right playback channel — high

**Fixed in source 2026-11-08; original finding follows for context.**

`native/android_mic_recording.cpp:560` and `:568` capture only the left channel of
the stereo SunVox output. `native/playback_sunvox.mm` still sends the original
stereo buffer to the device. A right-panned sound can therefore be audible from
the phone but absent from the model's reference.

Reproduced with left = 0 and right = 0.5: the captured reference is all zero.
iOS deliberately sends the same mono waveform to both speakers during capture
and uses that waveform as reference (`native/ios_mic_recording.mm:1044`). Match
that output/reference policy on Android or implement a genuinely multichannel
reference path. Merely averaging the reference after stereo output is insufficient
to reproduce the existing iOS acoustic contract.

### 5. Sample publication performs section synchronization on the audio callback — high

Both iOS `publish_on_audio_thread()` and Android `commit()` end a table edit
transaction. `table_end_edit_transaction()` calls `sunvox_wrapper_sync_section()`,
which traverses every row/column and locks the SunVox slot for each cell. The
table commands can also log and stop a preview. This is not a bounded audio-thread
commit and risks a playback gap when cleanup completes.

The previous commit already published through a general cell-edit command on the
audio callback; the current overwrite path expands that work to a whole section.
Prepare the replacement and pattern changes off the callback, then publish through
an explicit native handoff with bounded work. Ordinary functional render tests
do not measure the production callback's worst-case duration.

### 6. Native table readers/writers still lack a shared ownership contract — high

The new `hypnopitch_cell_should_sustain()` hook and the trigger hook read live
table/sample metadata during rendering. Commands including `table_set_cell_ex()`
and `table_clear_cell()` mutate cell fields before taking any SunVox lock and
without wrapping those mutations in the table seqlock. A table edit transaction
only batches synchronization; it is not a concurrency guard. The sample-bank
version similarly does not serialize writes from different native threads.

This is partly inherited from `master`, and `141e306` already introduced render
reads for one-shot cells. The current sustain hook and audio-thread overwrite
make the ownership problem more extensive. Give the affected writers and readers
one explicit synchronization contract; the existing SunVox exclusion mechanism
is the first option to validate, not an assumed need for a new owner thread or
full render snapshot. Cover Flutter-visible edits with the matching read/write
protocol. The mic prefix also reads ordinary take/timeline fields
while command/callback code can initialize them. Protecting the prefix alone
does not make those source reads safe.

### 7. Android stopped Loop capture can retain the previous section — medium

**Fixed in source 2026-11-08; original finding follows for context.**

Android freezes `first_section` and the loop period in `start_take()` before
Flutter's `PlaybackState.start()` switches to the UI-selected section. On the
first callback, it derives `saved_step` from that old section. This matters when
native transport and UI selection differ, such as restoration/navigation timing;
it does not affect every normal section tap, which normally updates both.

A host reproduction with native section 0 at arm time and section 1 at Play
produced saved row 0 instead of 16, and a 96,000-frame period instead of 192,000.
The wrong anchor can make Dart reject publication as a changed destination.
iOS resolves the stopped destination and period when playback actually begins.
Apply the same rule on Android or pass a fully specified native take plan.

## Additional differences and cleanup

The original routing, level, UI hashing and packaging findings are fixed in
source (2026-11-08):

- Android MIC requests and validates the built-in microphone/speaker through
  AAudio, reports route loss, and requires preparation again. Ordinary playback
  remains OpenSL ES. An initially missed `MA_NO_AAUDIO` build define caused the
  reported opening regression; it is removed. Redmi now reaches MIC Ready and
  audio policy confirms built-in devices.
- Processed Android WAVs use the same `mic_neural_voice_level()` adjustment as
  iPhone. No processing stays unscaled on both.
- Android model integrity/copy work runs on a native platform executor with
  per-artifact verification caching, outside Dart's UI isolate.
- Gradle packages Android model assets directly; the iPhone no longer carries
  unused Android model files. Package contents and source hashes were checked.

The recording-duration follow-up removes the old 30-second guard and hidden
31-second NKF rejection. All capture uses the existing audio-to-worker spools;
long processing audio uses disk-backed mappings while model state stays
continuous. Long Loop/Song WAV and storage-failure regressions pass; long
processed listening and device interruption checks remain.

- **Commit all required source assets deliberately.** Android model files and
  runtime headers are currently untracked. The fetch script can restore most
  artifacts but requires the exported NKF ONNX file to exist already. Include
  that small export or document a reproducible preparation step. Avoid a blanket
  `git add .`, which would also include the unrelated sample-picker directory.
- **Keep the SunVox rebuild prerequisite explicit.** The current local iPhone
  library and Android arm64 library contain all five required render hooks. The
  standard macOS dylib is stale and lacks `sv_set_pattern_loop`; render checks
  below used the existing custom host archive instead. Normal builds consume
  prebuilt libraries, so source changes alone do not rebuild the engine.

## Checks run for this review

- 50 focused Flutter tests passed across MIC state/UI, grid selection, bindings,
  transport, planning and bus-drive controls.
- Targeted Flutter analysis completed with no errors or warnings and 200
  informational lints. `git diff --check` passed before adding this report.
- Five native suites passed with AddressSanitizer and UndefinedBehaviorSanitizer:
  recording timing, loop passes, overwrite, Song capture/spooling and neural audio
  helpers. Four model-profile tests also passed.
- Three real SunVox host render checks passed using the existing custom host
  archive: sample timing, recording-column suppression and playing-cell deletion.
  Note 61 plus exact-rate sample loading kept worst marker offsets below 0.4 ms
  at 16, 44.1 and 48 kHz, including Loop and Song cases.
- A temporary harness compiled the production Android recorder with controlled
  external dependencies. It reproduced the cancelled publication, left-only
  reference, and stale stopped-section anchor described above. It does not test
  the hardware route or model inference. Harness location for this session:
  `/tmp/hypnopitch_android_mic_review.cpp`.

These checks do not establish concurrent table/render safety, bounded shutdown,
or phone listening quality. No app was rebuilt, installed or changed on a phone
during this review.

---

Snapshot of `app/docs/features/microphone_safety_plan.md`:

# Microphone pre-merge safety plan

Proposed 2026-11-08. Findings 1–7 in the
[original review](../microphone_recording_status.md) have source mitigations, but the
new [architecture review](../microphone_recording_status.md) reproduced a worker
metadata read outside ownership and an Android unpublished-output cleanup gap.
Those small follow-ups remain before merge. The progress below records the
implementation and historical checks; it is not a blanket thread-safety claim.
Device timing under full load and interruption validation remain open.

## Governing priority (2026-11-08)

The user prioritizes smooth playback first, then architectural simplicity. The
recommendation is therefore to keep playback running during undo/redo. A rare
restore that needs audio preparation may complete later while the current
committed arrangement continues playing. Do not stop playback or hold the render
lock through loading to make restoration easier.

The implemented residency path uses the existing behavior of
`sunvox_wrapper_unload_sample()`: sampler audio stays resident until replacement.
The former bank path destroyed its decoder and made redo reload the same file.
Logical removal now retains matching decoder/sampler resources. Physical
residency is tracked separately from logical project membership, as resource
bookkeeping inside the native sample bank. Retention stays bounded by the
existing slot capacity; replacement/project teardown releases it.

Implement restoration in two paths:

- **Resident match:** verify sample identity and residency generation, reuse its
  audio/required decoder resources, and restore logical state through a short
  prepared commit. Occupied slot number alone is insufficient: the slot may
  contain a different take after reuse. Restore all saved sample metadata/settings.
- **Actual cache miss:** prepare the missing audio in a native background job
  without modifying any sampler still used by current playback or active voices.
  Keep the old arrangement valid until all required resources and pattern changes
  are ready. Apply the restore coherently, then retire old resources off the audio
  callback after acknowledgement. Failure retains the current committed state.

The current unused-slot microphone loader is a useful starting point for the
second path, not proof that arbitrary live-slot replacement is safe. SunVox's
sampler renderer skips a module whose loading mutex is held: moving a load to a
worker while reusing an active module can still produce an audible dropout.
If staging capacity is unavailable, defer/reject the edit without interrupting
playback or overwriting a live resource. Measure memory and commit time on the
slower phone before choosing any additional staging capacity.

Ordinary edits keep their existing entry points. Only operations requiring
preparation become pending native operations. Both paths use the same commit
rules; Flutter continues to send commands and display acknowledged native state.
The detailed resource handoff is implemented; mobile timing/lifecycle checks remain. Avoid a
general command framework or a new global owner thread merely to support this.

## Duration/route follow-up (2026-11-08)

All captures now spool off the audio callback, including Loop. Duration-sized
scratch arrays use unlinked file-backed mappings with real space reserved before
mapping; write/allocation failures are recoverable, rather than sparse-file
SIGBUS on first access. Models keep their existing continuous state and overlap;
NKF analyzes at most the initial 31 seconds for alignment, rather than rejecting
longer input. There is no arbitrary recording timer. RIFF/engine/resource bounds
still apply. See the status document for the actual long-capture tests and device
installation checkpoint. Android's strict route failed because `MA_NO_AAUDIO`
contradicted its backend request; that define is removed, and MIC Ready plus
built-in input/output were verified on Redmi. Ordinary playback stays OpenSL ES.

Redmi validation: the isolated current-engine suite passes structural/cold restore
and measured resident commits at 0.44–0.51 ms and maximum microphone publication
at 0.469 ms. This excludes the complete live-device workload. The latest Android
package launched, prepared the built-in route, and saved/published a real DTLN
take in a separate new pattern while playback continued. Both latest packages
are update-installed; a subsequent iPhone update was also launched, as recorded
in the status document. Long processed listening and lifecycle/interruption
checks remain open.

## Implementation progress (2026-11-08)

- Current checkpoint: shared control/worker state access is implemented in
  `native_state_guard.h`; table/sample mutations use short render exclusion,
  and Flutter reads reusable caller-owned buffers with rebased pointer views.
  Exports freeze accepted buffers and verify native versions before accepting
  the complete snapshot. The state buffers are UI read results, never edit owners.
- Native sample residency is implemented and sanitizer-tested: logical unload
  retains the existing decoder/sampler cache; redo reuses matching identity;
  engine reset, partial replacement and slot reuse invalidate it. Loading with
  an ID records that ID in undo, and restore preserves name/offset/settings.
  Genuine cache misses now prepare in idle, logically empty existing slots,
  without loading any module used by current playback. Commit moves decoder
  ownership and sampler mappings through a full slot permutation; displaced audio
  stays available in the bounded slot cache. No decoder structure is copied.
  No spare capacity or a file failure rejects the restore without changing the
  current arrangement or advancing the undo cursor.
- Undo/redo now prepares all event arrays
  before render exclusion and applies bank metadata, table and pattern events
  together. There is no file/decoder load or C++ allocation in that commit.
  The shared pattern encoder uses the target snapshot's layers and bank defaults;
  microphone publication continues to use the same encoding. Native session-only
  section IDs distinguish reordered, removed and identical sections. Existing
  pattern capacity is reused; missing patterns are prepared away from the audible
  timeline, and retired patterns are freed after commit. Engine pattern creation
  or capacity growth still needs short render exclusion during preparation and
  must be measured on phones. The actual commit performs no file loads, decoding
  or C++ allocation. Do not mistake host checks for complete device validation.
- Snapshot restoration no longer calls `sunvox_wrapper_set_region()`, whose
  actual effect is global note-off; ordinary undo must not kill held notes.
  Unchanged BPM is not resent. Undo initialization now releases old snapshots on
  screen reentry, and allocation failure preserves existing history/redo entries.
  New production-code regressions cover these behaviors and pass ASan/UBSan.
  The extended real-engine integration also verifies resident project commits,
  bank identity checks, event contents, unchanged topology and no decoder reload.
  ASan/UBSan and TSAN pass (engine archive uninstrumented). An optimized Mac
  build measured about 0.08–0.09 ms for the table/bank/event commit; ASan measured
  about 0.5 ms and TSAN 1.8–2.0 ms. These exclude playback FX command timing and
  are not phone measurements. Android arm64 and iPhone C++11 syntax checks pass.
  Cancellation, cassette, reclaim, deletion-audio and overwrite-audio sanitizer
  regressions pass against the current host engine. The deletion test mock now
  bounds-checks non-grid tracks. The real sample-timing regression also passes at
  16/44.1/48 kHz for preview, two Loop passes and two Song sections; legacy drift
  is reproduced and exact-rate playback remains within 0.36 ms at the markers.
- The user resolved structural playback behavior: shorten immediately, retaining
  the current valid step and its clock (step 15 of a newly 15-step section wraps
  directly to step 1). If the whole playing section disappears, restart its
  nearest surviving predecessor at step 1. With no predecessor, use the first
  remaining section. A surviving section keeps its local step/repeat when its
  index or timeline position changes. These paths pass real-engine checks.
- Flutter invokes the native undo command on an isolate worker. Native retains
  authoritative history/resources and serializes preparation; the UI shows a
  pending state and reads atomic availability flags through the existing timer.
  Background/navigation/import cancel and asynchronously await the pending FFI
  action before releasing project resources. A cancelled or failed restore leaves
  history unchanged; an already-entered commit finishes before acknowledgement.
  The old partial/synchronous fallback was removed. Four new Flutter lifecycle
  tests pass, bringing the focused suite to **57 passing tests**. Native tests
  cover failed allocation, cancellation, mic-busy gating and unchanged undo cursor.
  The real-engine cold-restore test delays decoder preparation while backing audio
  continues, verifies the resource swap and cache-only inverse restore, and checks
  capacity/file failures. Extended TSAN/mobile verification is still in progress.
- Microphone publication now uses `MicPreparedPublication` on both platforms.
  The existing worker validates/copies the section and encodes events before
  phase 6. Audio uses nonblocking state/render acquisition, validates the
  unchanged section and generation, and copies cells/metadata/events without a
  general transaction, whole-section synchronization or C++ allocations.
  Final acknowledgement waits for callback release before returning Ready;
  Flutter consumes queued Play once that Ready arrives. Recording callbacks use
  a coherent atomic transport view, and the prefix no longer reads a growing
  Song timeline during capture.
- The real table/bank/wrapper + current SunVox host integration passes with
  ASan/UBSan and ThreadSanitizer (the engine archive itself is not instrumented).
  It checks concurrent edit/render/read-buffer access, contention, stale edits,
  event encoding, unchanged neighboring cells and allocation-free publication.
  Mac commits measured about 0.003 ms for 16 rows and 0.091 ms for 2,048 rows
  in an ordinary build; these are host measurements, not phone guarantees.
  The rebuilt host slot-lock/try-lock test passes. The recorder cancellation
  harness and resident/reclaim sanitizer tests pass. The broader focused Flutter
  suite passed **57 tests**; the duration follow-up passed **49 microphone tests**.
  Targeted analysis has informational notices only; Android arm64 and iPhone
  C++11 syntax checks pass (existing permission deprecation warnings).
  Mobile SunVox libraries and safety packages were rebuilt and update-installed
  on both phones. No staging, commit or merge has been done.
- Step 1 traced both platform renderers through `sv_audio_callback()` to the
  Sundog sound mutex. Android's `ONE_THREAD` flag bypassed `sv_lock_slot()`;
  removed that flag for Android and verified normal recursive lock/render
  exclusion. The current changes add writer/read protection and a real-engine
  concurrent edit/render/read regression, as described above.
- Step 2 is implemented and checked with the actual Android recorder: a stopped
  take armed in section 0 starts in section 1 with its 32-step/192,000-frame
  period at 120 BPM. Live punch-in and the fixed anchor survive subsequent
  transport changes. ASan/UBSan checks and Android arm64 syntax checks pass.
- Before step 3, identified that undo/redo can synchronously reload
  sample files after applying table/playback state, without stopping playback.
  A single render guard would cover decoding; separate guards expose an
  intermediate restore. The user's subsequent priority resolves the direction:
  preserve playback, reuse resident samples and prepare genuine cache misses
  before committing, as described above. Edit/read guards, resident reuse and
  microphone publication and cold/structural restoration now have source
  implementations and host checks; remaining ownership audit, mobile builds and device timing
  are still outstanding.

The ownership trace is recorded below so implementation can resume without
assuming that the FFI prefix protects all its sources:

| Data | Writers | Readers / current gap |
| --- | --- | --- |
| Table cells, sections, layers | FFI commands; audio microphone publication; undo/import | Render hooks run inside SunVox rendering, but ordinary table writes happen before the slot lock. Flutter checks pointers before later dereferencing cells. |
| Sample metadata and decoder ownership | FFI load/unload/settings; mic worker prepares an unpublished decoder; audio publishes it; undo restores files | Render hooks read `loaded`; table sync reads sample settings. The version counter does not serialize these writers or protect decoder lifetime. |
| Mic command inputs | Command caller before capture | Callback/worker and prefix publisher need a stable handoff; some ordinary globals remain shared. |
| Capture coverage / timeline | Audio callback and exact engine markers | Worker consumes after capture; prefix publication also reads timeline fields while capture may extend them. |
| Project reset / teardown | Screen commands and native cleanup | Existing cancellation acknowledgement retains resources until old mic work drains. Import stops transport but the hardware callback can still run. |
| Undo capture / restore | Synchronous native command | Snapshot capture copies module storage directly. Restore applies table, playback, then file-backed sample changes, followed by section sync. |

## Architecture to preserve

Keep the [native state/FFI pattern](../../native_state_sync_pattern.md): native owns
the table, sample bank and microphone state; Flutter sends commands and projects
native results through the existing timer and notifiers. SunVox patterns remain
the derived playback representation described in the
[sequencer overview](../sunvox_integration/data_architecture_overview.md).

Keep the current command APIs, project format, undo behavior, MIC/SAMPLE graph
reuse, Loop overwrite, Song publication and cancellation policy. Native audio
timing must continue to determine recording boundaries. Preserve note 61 and
exact-rate sample loading. No model, gain, routing or UI changes are part of the
synchronization fix.

The design uses existing SunVox synchronization for short, prepared changes,
native read/write protection, and one prepared microphone publication at a time. It does not
require a new global edit thread, a general command queue, or another persistent
copy of the complete table. A separate render cache is a fallback only if the
existing synchronization cannot safely cover the actual readers without an
unacceptable audio cost; stop and explain that evidence before expanding scope.

## 1. Record and verify the actual protection boundaries

Make a short ownership map for the affected table/sample data and microphone
take fields: command caller, worker, render callback and Flutter reader. Include
cell edits, clear/replace, undo/redo, import, section changes and sample unload.

Trace the existing SunVox slot lock through both platform render entry points.
Verify which reads it covers, including trigger/sustain hooks, and which capture
reads happen outside it. Explicitly cover startup before the slot exists and
teardown after rendering stops. A function named `sync` or `transaction` is not
evidence of mutual exclusion.

Add focused reproductions for an edit overlapping a render read and publication
overlapping cancellation/reset. These should exercise production helpers with
controlled scheduling. Establish the failure before selecting the guard's exact
placement. This step is a small audit, not permission for an app-wide rewrite.

## 2. Fix the independent Android stopped-start bug

Resolve the stopped take's destination section, first row and Loop period when
playback actually begins, matching iOS. Freeze those values together for the
take. Preserve the separate live punch-in behavior.

Check the reproduced case where native section 0 at arm time becomes section 1
at Play, with different section lengths. Verify both the saved row and frame
period. This fix can be reviewed independently of the synchronization changes.

## 3. Make existing native edits and reads consistent

Use one scoped edit boundary for the affected table/sample mutations. The existing
SunVox exclusion mechanism is suitable only for short, already-prepared changes,
acquired **before** mutation and held through the corresponding playback update.
Do not extend its scope around an entire existing edit/restore function that
allocates, loads files or rebuilds sections. Verify step 1's coverage; locking
only inside `sunvox_wrapper_sync_cell()` is too late. If render hooks cannot
safely read the authoritative table within that bounded commit design, give them
only the required derived playback metadata rather than making audio wait for
UI reads or preparation. Native state remains authoritative in either case.

- Serialize competing writers. Wrap visible mutations in the module's version
  protocol, with native ordering appropriate to the supported platforms.
- Make nesting explicit: only the outer edit opens/closes the version interval.
  Keep transaction batching separate from concurrency protection.
- Cover undo/restore/import and sample unload through their existing native
  entry points. Check snapshot capture as well as restore. Split genuine sample
  reloads into preparation and commit as specified above; preserve the project
  representation and keep ordinary edits immediate.
- Keep file I/O, decoding, allocations and expensive preparation outside the
  shared render guard wherever possible. Do not solve the problem by holding
  the render lock through a whole import/load operation.

For Flutter, read the actual cell/section values before accepting a result, then
notify listeners after acceptance. An accepted pointer value does not protect
later dereferences. Audit immediate getters and serialization as well as the
timer path.

For the concurrently mutable table arrays, prefer a small native `try-read`
helper that copies the requested values into a reusable caller-owned buffer
under the same guard. If busy, the UI retains its previous values for this tick.
This is a transient read result, not a second authoritative table. Keep existing
version/dirty-epoch notifications and compatible FFI layouts where possible.
Do not assume adding atomic version increments makes concurrent plain C/C++
payload reads safe. Any retained direct concurrent read needs its own proven
ordering and lifetime contract.

**Acceptance:** readers see a complete old or new edit; nested transactions do
not expose a stable version halfway through; undo/import and sample unload use
the same protection. Existing playback behavior remains intact. Measure added
lock hold time, especially for bulk operations, before treating this as solved.

## 4. Freeze microphone inputs at their existing handoff

Group command-supplied inputs that are currently shared ordinary globals into a
native take configuration: model, requested destination, mode and generation.
Initialize it before handing the take to the callback; keep it unchanged until
the existing cancellation/completion acknowledgement permits reuse. Actual start
position and Loop period are resolved once by capture at playback start, as in
step 2, and frozen before the worker consumes the completed capture.

Capture owns coverage and frame counters; the worker consumes completed capture
data. The worker must not construct its FFI prefix from configuration that a
command is rewriting. Use the existing phase/generation handoff and atomics for
truly concurrent scalar status. Apply that same rule to the capture-resolved
timing fields while the callback initializes them. Add no second polling loop
or new worker.

## 5. Give microphone publication a small prepared-update path

Use the existing processing worker to prepare a single publication containing:

- The take/project identity, destination and expected affected cell values.
- The loaded sample in a reserved slot, with prebuilt sample-bank metadata.
- The exact cells to clear/place and their already-encoded SunVox events.

Read preparation inputs under the native read contract, then do expensive work
outside the guard. The pending result owns its buffers and reservation until
publication or cancellation acknowledgement. Revalidate identity and affected
cells at commit; a conflict must leave the original cells intact.

At the native audio boundary, attempt the same edit protection without waiting
or spinning. If another edit holds it, leave the publication pending for the
next callback. Once acquired, apply only the prepared, capacity-limited changes
to the canonical table/sample bank and existing SunVox pattern, then acknowledge
completion. The callback must not invoke general table transactions, full-section
sync, decoding, allocation, logging or file operations. Internal event writes
must use the already-held protection rather than acquire another blocking lock.
This makes the new commit non-waiting; it does not claim that SunVox's existing
render path is lock-free. Step 6 measures the complete path, including contention.

Keep the publication unit consistent with current behavior: one Loop replacement
or one completed Song-section result. Use one pending item and the existing phase
protocol, not a queue framework. Free retired/prepared resources off the callback
after acknowledgement. Preserve the rule that cancellation waits for an edit
already entered; it does not promise to roll that edit back.

**Acceptance:** contention defers publication without partial edits; stale jobs
cannot publish; deletion/voice stopping and overwrite still behave correctly.
Maximum-size supported updates must fit the device callback budget with margin.
A finite array bound alone does not prove acceptable audio latency. If this
requires a different publication mechanism, explain the measured limit before
introducing a larger design.

## 6. Validate, document and close the remaining merge decisions

Run targeted native concurrency checks (ThreadSanitizer where supported), existing
ASan/UBSan lifecycle/overwrite tests, and real SunVox render tests for deletion,
Loop/Song and exact-rate timing. Add Flutter checks for coherent reads and the
busy-read fallback, then run the existing focused state/UI suite and analysis.
Exercise cancellation/reset during preparation, pending commit and entered commit.
Measure publication and bulk-edit timing; functional tests alone are insufficient.
Check resident redo performs no file load, evicted/reused slots restore the correct
sample identity, and deliberately delayed loads leave current audio continuous.
Include held notes/tails so loading into a still-active module cannot pass merely
because the transport itself kept running. The final commit must also be measured;
background preparation alone does not establish smooth playback.

Rebuild affected SunVox libraries if its boundary/API changes; verify exported
hooks and mobile packages use the rebuilt binaries. Build both platforms and
use a short phone smoke check: record, overwrite, stop/cancel, switch modes and
save/reopen. Report hardware behavior separately from host-test evidence.

Update the synchronization documentation to distinguish authoritative state,
writer serialization, reader consistency and object lifetime. Correct the
unqualified thread-safety/lock-free claims and document only guarantees actually
implemented. Update the review and microphone status after each completed fix.

Then resolve the review's separate packaging/preparation items (Android model
hashing on the UI isolate, unused Android assets in iOS, reproducible model/runtime
inputs). Android routing and cross-platform output-level policy remain explicit
decisions: ask before changing audible behavior or route policy. Do not silently
omit these findings from the merge report.

Work in small reviewable patches, retaining all existing uncommitted work. If a
fix needs a new product behavior or a broader ownership model, stop and explain
the concrete choice, as requested. Only after the remaining issues are resolved
or explicitly accepted, report the final diff/checks before the requested commit
and merge. Keep unrelated `wav_sample_picker/` outside that commit.

---

Snapshot of `app/docs/features/microphone_self_build.md`:

## Current build handoff (2026-11-07)

Source follow-up (2026-11-08, not installed): lifecycle exit/background cancels
an unfinished take, stops input, and waits asynchronously for native cancellation
before releasing project buffers. Full-mix REC works again after switching to
SAMPLE with an idle prepared graph. Android capture now uses identical mono
speaker output and echo reference, including right-panned backing. The wider
native ownership/publication review is still open; see the
[pre-merge review](../microphone_recording_status.md).

The latest signed iPhone release was installed as an update over the existing app
and launched on the connected iPhone 14. It includes retaining the prepared
microphone graph across foreground MIC/SAMPLE mode switches, then releasing it
when leaving the sequencer, backgrounding, opening Library or Settings, or
starting the full-mix recorder. This does not prewarm the microphone at app
startup; the first MIC use still prepares it. While SAMPLE is selected after
preparation, the mic privacy indicator remains on and the graph uses some power.

The Android `prodRelease` APK built successfully at
`app/build/app/outputs/flutter-apk/app-prod-release.apk` (about 408 MB). It was
not installed because no Android device was connected during this build. Its
arm64 package includes the native audio and inference libraries and model assets.
Install it as an update over the existing app; do not uninstall or clear app
data. The prior Android NKF → Vocals build was installed earlier, but is not this
new build.

Flutter focused checks passed (31 tests); analysis completed without errors or
warnings, with informational lints remaining. `git diff --check` passed. Phone
listening and MIC/SAMPLE lifecycle checks still need to be done. After installing
on Android, prepare MIC once, switch to SAMPLE and back while stopped, and check
that MIC returns without a preparation delay. Verify the mic privacy indicator
stays visible in SAMPLE mode. See the [current status and verification
checklist](../microphone_recording_status.md).

Normal takes no longer write a microphone take library or raw/stage archives.
The final WAV remains a private project asset for playback/save/reopen/undo.
Unused Mic cache slots are reused automatically; existing audio files are retained.
Developer comparison exports require `HP_MIC_TAKE_DIAGNOSTICS=1` or the existing
`HP_MIC_NEURAL_CHECK=1` opt-in.
