# Microphone recording: current status and next experiments

Updated 2026-11-05. This is the current product direction and experiment handoff.
It supersedes conflicting defaults, workflows and proposed designs in the older
[proof-of-concept plan](microphone_sample_poc_plan.md). Detailed implementation,
model provenance, measurements and iteration history remain in the
[neural experiment log](microphone_neural_poc.md).

## End goal: easy vocal sampling

**Current decision (2026-11-04):** focus on speaker bleed with **NKF → Vocals**
as the working candidate. Hold further model/approach exploration unless normal
use exposes a specific unresolved failure. Street/environment noise removal is
a [separate deferred issue](street_noise_removal.md), not part of this phase's
test plan or acceptance gate.

The app should make recording a vocal into a sequencer cell easy. Users should
not need to understand echo cancellers, neural models or signal-processing chains.
Preserve singing, humming, sustained notes, vibrato and quiet tails, as well as
speech. A recorded take becomes an ordinary sample, plays with existing cells,
and survives project/sample-library persistence.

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
are in source and tested, but have not yet been installed.

The focused build bundles and exposes only **DTLN 512** (2) and
**NKF → Vocals** (9). Native diagnostic reports still identify the processing
experiment as **mic-neural-11**; that label does not identify the latest UI
checkpoint. The floating research panel is no longer the active sequencer UI.
All other implementations, model IDs, download pins and cached model resources
remain available for later experiments. Restore the all profile and rebuild as
shown in the [build instructions](microphone_self_build.md). Native and Dart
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

### Cell microphone UI (current source, 2026-11-05)

- The floating research microphone panel is removed from the sequencer screen.
  Select one grid cell to find **MIC** next to **SELECT SAMPLE** (or the current
  sample name). This uses the existing iOS microphone feature gate.
- **MIC** switches the cell panel to **SAMPLE · MIC · REC · VOL · SETTINGS · PITCH · PAN**.
  MIC is highlighted. SAMPLE is an unselected, clickable mode button that returns
  to the ordinary sample controls and disarms recording. The header remains
  horizontally scrollable, as before.
- Entering MIC prepares the input without arming a take. **REC** toggles arming;
  when active, the next main **Play** records once. It stays highlighted during
  capture and becomes inactive after the take. It does not start recording by
  itself. Press REC again to arm another take.
- The controller area shows setup, arming, capture duration, input level,
  processing, completion and errors. **VOL**, **PITCH** and **PAN** keep their
  existing selected-cell sample controls; they do not change microphone gain.
- **SETTINGS** opens a Takes-style overlay with the same 88% width, height range,
  surfaces, border and close button. Voice isolation lists only bundled models.
  Model changes are locked during playback/setup/capture/processing. Input and
  output show the only current choices: **Built-in microphone** and **Phone
  speakers**. There are no earphone or Bluetooth options.
- Stop/save, sample publication and the Microphone library flow are retained.
  Loop/Song capture behavior is described below. Backing stays at the existing 0 dB default; the
  old research attenuation control is no longer exposed in this panel.

The old recording-layer feature remains separate from this microphone-to-cell
experiment.

- While stopped, select one sequencer grid cell, press **MIC**, then **REC**, then
  the main **Play** button. REC arms one take. The selected cell is the
  destination, not a trigger that delays recording until that step.
- Normal models record immediately with playback. **Loop mode** saves one loop
  (or a partial take on Stop), while backing playback can continue.
- **Song mode** records continuously from the selected section through the end
  of the song. Each section produces **one sample covering all its repeats**.
  Sections of different lengths and repeat counts retain their actual audio-clock
  boundaries. Destinations are the **first step of each section in the selected
  grid column**, including the starting section. It does not duplicate takes per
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
  **REC** explicitly arms another recording.
- Takes go into an unused sample-bank slot and the selected cell, then the
  Microphone sample-library folder. Existing shared samples are not overwritten.
- Bottom/Omnidirectional microphone, 48 kHz capture, one AVAudioEngine rendering
  SunVox and capturing input/reference, Apple voice processing off, no monitoring.
  Front-mic selection was rejected and removed from the demo UI.
- Recording backing defaults to **0 dB**. Manual −6/−12/−18 dB choices remain
  internal test controls. Recording/preparation must not leave ordinary playback quieter.
- One voice take is limited to 30 seconds: **per section including repeats** in
  Song mode, per loop in Loop mode. Every destination requires a free, unreferenced
  sample-bank slot; all slots and section durations are checked before playback.
  There is no 30-second total-song limit. Calibration adds one preceding quiet
  loop and remains Loop-mode-only. These are demo limits, not final requirements.

### Song recording verification

The microphone bridge now follows the app's
[native state synchronization pattern](../native_state_sync_pattern.md):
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
effects. See [gain/distortion implementation](sunvox_integration/gain_distortion.md).

## Checkpoint validation and remaining work

- The combined Flutter gain/control and microphone UI/bindings/plan/transport
  suite passes: **22 tests**. The four cell UI tests were rerun after renaming
  PITCH and reordering buttons and still pass.
- Native audio checks verify neutral buses are bit-identical, gain ratios match,
  and saturation remains finite and bounded. Native state checks cover section
  copy/reorder/delete, snapshot restore and FFI offsets. The earlier Song capture
  checks cover frame boundaries, repeats, partial Stop and ring ordering.
- Targeted Flutter analysis reports no errors or warnings; style notices remain.
  iOS native syntax checks, unsigned release build, signed build, installation
  and launch passed before the final button-only changes.
- The latest UI labels/order need the next signed build/install. Phone listening
  checks remain pending for held vocals across section boundaries, repeat-free
  playback, partial Stop, save/reopen, successive overdubs, gain/distortion sound
  and normal handheld movement. Compilation and synthetic checks do not establish
  click-free phone transitions or vocal-isolation quality.
- Headphone/Bluetooth routing and street-noise work remain deferred. Only the
  built-in microphone and phone-speaker routes are offered now.

Regression tests live in `app/tool_tests` so they are included in the checkpoint
(the repository's broad `test` ignore rule otherwise hides newly added tests):

```sh
cd app
flutter test --no-pub tool_tests/bus_drive_test.dart tool_tests/bus_drive_control_test.dart tool_tests/microphone_cell_ui_test.dart tool_tests/mic_recording_bindings_test.dart tool_tests/mic_recording_plan_test.dart tool_tests/mic_recording_transport_test.dart
python3 tool_tests/mic_model_profiles_test.py
```

Build prerequisites, pinned model preparation and the required SunVox device
library rebuild are in [the self-build guide](microphone_self_build.md). Compiled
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
  calibration-only app mode. See the [comparison guide](microphone_calibration_comparison.md).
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
[separate deferred issue](street_noise_removal.md). No outdoor mode comparison
or environmental-noise target is required in this speaker-bleed phase.

Resume new model trials only for a concrete issue, such as accumulating old vocal
tracks, lost musical tails, unacceptable normal-motion behavior or excessive
processing cost. Prefer a targeted fix/comparison to another broad model menu.

## Diagnostic experiments (available, not a gate on further trials)

### 1. Separate subtraction quality from vocal-separator damage

Revision 9 implements local stage exports and a Mac listening-export tool; user
singing comparison is the next gate. Follow the
[comparison guide](microphone_calibration_comparison.md) to compare **the same capture**, using the current workflow:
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
[method, commands and results](microphone_frozen_echo_model.md). It fits/chooses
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
[self-build instructions](microphone_self_build.md). Next is user phone testing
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
