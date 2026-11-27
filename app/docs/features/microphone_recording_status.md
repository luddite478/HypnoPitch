# Microphone recording — current implementation and handoff

Updated 2026-11-15. This is the single current microphone update document,
consolidating the former status, architecture review, pre-merge review and safety
plan. The [archived notes](archive/microphone_update_history_2026-11-08.md) preserve
the old implementation history; conflicting old plans/checkpoints are superseded.

The earlier consolidation retained two known microphone bugs for later work.
Sub-tracks is implemented in this working tree with validation still outstanding;
the earlier proposed commit title `initial microphone setup (only built-in)`
predates this added scope.

For app-wide orientation, read the [architecture/feature map](../README.md) and
[current working-tree status](../current_status.md).

## Wired audio routes — November 15

Lightning second follow-up: after a failed prepare, phase Error was treated as
not enabled, so later settings taps changed only Dart flags without retrying the
native graph. Route edits in MIC mode now retry even after failure; errors are
visible inside settings. iOS permits explicit wired-input attempts too, since
speaker routing can hide input ports. Wired preparation removes DefaultToSpeaker,
clears prior route preferences, deactivates/reactivates the suspended session and
validates the resulting ports. The opt-in existing output check accepts
HP_MIC_ROUTE_CHECK=wired (headset mic) or builtin (phone mic + wired output),
and reports ports before input selection/fallback. It uses only an empty in-memory
arrangement on the projects screen and never records or edits project files.
34 focused UI/capture tests pass. The user clarified that the Lightning port is
shared between Mac cable and headphones: the earlier Mac-connected diagnostic had
no headphones attached and is not evidence of accessory incompatibility.

November 17 continuation: first MIC entry preserves an already-connected wired
output unless the user explicitly chose a route; Bluetooth remains excluded.
Preparation now writes Documents/mic_recording_route_check.json on success/failure
before fallback, so an unplug-Mac → connect-headphones → test → reconnect-Mac
workflow retains actual route evidence. Failed wired setup stops transport before
restoring the ordinary output, preventing spill to the phone speaker. The revised
session-policy build still needs physical headphone confirmation. No project or
recording cleanup/changes are involved.

November 17 input-default follow-up: automatic first-entry routing now selects
both detected wired mic and wired output, with built-in input retained for
output-only headphones. A saved failure report exposed only built-in mic/receiver
after MIC configuration. This does not establish that the accessory was absent
before the switch: reports now include the pre-session port types/category/options
as well. The user then confirmed these Lightning earphones also connect through Bluetooth.
Their missing route in MIC mode is explained by the requested Bluetooth exclusion;
this is not a physical wired-headset compatibility result. No further diagnostic
installation is needed for this accessory. Actual wired headset validation remains
pending. Automatic wired-mic preference is resolved after session activation,
when the input list is available; output-only headphones retain built-in input.

Lightning follow-up: iOS's speaker override hides connected outputs from
`currentRoute`; availability discovery must not disable wired output selection.
iOS now always permits an explicit wired-output attempt while stopped/idle.
Preparation clears the preferred input and speaker override, then validates the
actual wired output. Missing headphones still fail explicitly without Bluetooth
fallback. Physical Lightning confirmation remains pending.

Microphone settings now select built-in/wired input and speaker/wired output.
The default remains built-in mic/speaker, even with Bluetooth connected.
Bluetooth routes are excluded and the settings explain that they are unsupported.
An ordinary headphone cable without a microphone offers output only. Route changes
require stopped transport and no active take/preparation/publication. Reopen
microphone settings after connecting or disconnecting a device to refresh the
available routes.

On iOS, input choice 2 selects an available wired headset/USB/line input, while
output choice 1 clears the speaker override and requires an actual wired output.
Speaker selects built-in input too (an AVAudioSession restriction); choosing a
wired mic therefore selects wired output. Explicit route verification prevents
silent Bluetooth or built-in fallback. Capture keeps the existing 48 kHz hardware
input contract (AVAudioSinkNode requires the hardware input format). Accessories
that cannot supply 48 kHz receive a clear error; no unvalidated input conversion
is introduced. Headphone playback retains stereo during capture and the output
mixer uses the hardware output format. The renderer remains the sole hardware
owner. A route notification faults capture only when the selected route is lost;
connecting Bluetooth alone does not fault a still-valid built-in route.

Android discovers whitelisted wired AudioDeviceInfo inputs/outputs and sends
explicit IDs to the existing duplex device owner (legacy ABI name
`playback_set_builtin_mic_devices`). Its actual device-ID validation remains in
place. Selected routes live for the current sequencer state; no project JSON or
FFI prefix changes. Processing choices remain explicit, unchanged by routing.

37 focused Flutter routing/control/capture/FFI tests pass, including 230/430/768
pixel layouts, disabled controls and absent-device rejection. Android arm64
native and Kotlin release compilation pass. Signed iOS release builds. Physical
wired-device recording and plug/unplug listening still require device validation;
44.1 kHz-only microphones are currently unsupported; compiling does not establish their audio quality.

The installed NKF is an echo canceller, and DTLN is the AEC model (not the
separate DTLN noise-suppression model). DTLN-AEC can suppress additional noise,
but headphone ambience cleanup is not validated. MDX Vocals is a music/voice
separator, not target-speaker isolation. With headphones, No processing is the
clean baseline; a dedicated noise suppressor should be evaluated separately for
voice/tail damage. See [environmental noise](street_noise_removal.md).

## Recording displayed as an ordinary sample — November 14

The reported voice at section 2 / loop 2 came from a 96-second output-mix MP3
automatically inserted at section 1 / E1 in preview slot 100. Isolated production
rendering of the backed-up file confirmed playback there and silence after its
origin trigger was cleared. It was a rendered song containing earlier voices,
not an undeleted mic anchor in section 2. Output-mix Stop no longer automatically
loads/places that mix or clears the last layer. Its saved recording/checkpoint
workflow is retained.

A separate reload path reset mic metadata to ordinary-sample defaults. Same
file/ID reloads now retain mode, parts and source metadata; different assets do
not inherit it. UI recording provenance additionally follows recording IDs/paths,
independent of playback mode, and displays REC even when an old save lacks mode
metadata. This does not infer or change an unknown recording's playback policy.
64 focused Flutter checks and native residency/reload regressions pass. The
corrected release is installed on iPhone 14 (PID 3887).

The requested latest-pattern cleanup encountered a manual transfer error; all
data was restored from the complete backup and the user confirms patterns are
back. All 12 pattern entries, 24 indexed checkpoints and 742 original audio files
were verified. Newer user takes/checkpoints were retained. See the
[incident, evidence and mandatory transfer safeguards](iphone_data_recovery_2026-11-14.md).

## Recording selection and section footer (November 13 follow-up)

November 14 deletion follow-up: overlapping wrapped recordings could redirect
both selected anchors to the top waveform, leaving the underlying take behind.
A real ordinary sample under a waveform could be skipped too. Both cases were
reproduced in widget tests; populated cells now retain their own targets while
empty continuation cells redirect to the waveform anchor. Native reconciliation
also clears deleted Sub-tracks trigger state. A render regression reproduced a
second issue: deleting A while its connected B piece played cut B because the
voice still depended on A's anchor. Voice ownership now follows B, while deleting
B itself retires its audio. Other section pieces and independent column copies
remain outside the selection. Re-adding a deleted loop can trigger again.
54 focused Flutter checks, real-engine Song/Loop deletion and live repeat edits
at 64/257/480/1024-frame blocks, AddressSanitizer, and navigation stress pass.
Host evidence: `/private/tmp/hp-live-repeat-delete-regression/` and
`/private/tmp/hp-live-repeat-delete-asan/`.
The signed iPhone update is installed and launched (PID 3407). All 785 Documents
files remain, all 736 audio hashes match and all 542 saved audio references
resolve; only startup timestamps/container paths changed. Both Android native
release ABIs rebuilt. Device interaction/listening has not been exercised here.
Deployment evidence:
`/private/tmp/hp-live-loops-delete-iphone.ghs9fP/verification-reviewed.json`.

Latest header refinement: the compact selector/mode background is lighter and
borderless. Responsive padding keeps it within 90% of header height. SELECT SAMPLE
and the selected sample name stay white; inactive mode switches use regular
button colors and active MIC is light orange. Mic display names strip `.wav`
through the shared sample metadata reader, including existing takes and saved
display metadata; file paths, regular sample names and FFI layouts are unchanged.
The signed iPhone 14 release is installed and launched (PID 3182), with all 731
files retained, all 690 audio hashes matching and 513 audio references resolving.
Only display names/timestamps/container paths changed; arrangement data matches.
Evidence: `/private/tmp/hp-header-micnames-iphone.4notCE/verification-reviewed.json`.

The compact sample/MIC header and recording-name follow-up is installed and
running on iPhone 14 (PID 3160). The release compile errors in the last-placement
cleanup helper are fixed by reading through `CellData`, without importing the
conflicting FFI `Size` name. All 725 Documents files remain, all 684 audio hashes
match, and 514 saved audio references resolve. Startup changed only timestamps
and relocated container paths. Build/install/data evidence:
`/private/tmp/hp-mic-controls-iphone.zC5roN/verification-reviewed.json`.
Latest interaction/listening checks have not been performed on the phone.

SELECT owns grid taps/drags even while MIC remains prepared. Finger gestures keep
their original touch-down anchor when crossing from regular cells into recordings
or back; they never switch to column-only MIC selection mid-gesture. Drawing,
hit-testing and edit targets resolve the same recording geometry. One section
piece counts once regardless of covered rows or Sub-tracks parts. The rectangle
keeps empty placement cells outlined when it reaches a populated sample; settings
and counts resolve sound targets separately. Only recording-covered cells replace
their individual outlines with the complete recording boundary. Copy retains
its mic metadata; delete touches its real anchor once. Selection stays in the
current section/layer, and established linked-take pitch gestures remain intact.

Custom Select chips show a recording's color plus **REC**, or **REC 2** etc. for
matching copies in that section's visible grid. They count placed recording
anchors, never continuation cells or the sample-bank slot number. Tapping a chip
selects all matching copies. Ordinary sample chips retain their existing labels.
Chips follow table changes and fit their text to the available width.

Continuous Song pieces show chevrons at connected section edges. Selection has
no top/bottom cap at those edges; actual endpoints remain closed. Disconnected
source ranges or changed repeat counts do not acquire false continuation marks.
Per-strip playback cursors are removed; the general blue playhead, active-part
shading, paging and counters remain. Waveform bounds follow the source clock.

The footer has centered circular **−**, **+**, **/2**, **2×** controls, 48 points
on phones and 56 on wider layouts. Icons center **−**/**+**; multiplier text fits
inside centered content bounds. Gaps are 16 points within pairs and 40 between
them. On narrow layouts the two pairs wrap into centered rows with full-size tap
targets. Tutorial anchors, disabled limits and success haptics remain.
Holding **+**/**−** repeats after a 350 ms hold, with 75 ms between completed
edits. The repeat loop awaits native completion instead of queueing work; release,
cancel, moving the finger away, limits, section changes, errors and disposal stop
it. A stable grid pointer listener survives footer rebuilds and scrolling; added
rows keep the footer visible. Releasing does not also trigger a final tap.
**/2**/**2×** remain single actions per tap, including after a long press.

Sub-tracks (`mic_mode == 2`) now has one automatic rule for **+**, **−**,
**2×** and **/2**: repartition the chronological source into the new section
length without changing audio order, speed or pitch. Four 16-step parts become
two 32-step parts, then one 64-step part. Growing further leaves one recording
with empty rows after it. The final part retains its logical length separately
from playback padding; padding is silent and never becomes new recorded audio.
Shrinking splits the same tape into more parts, including an incomplete last part.
Legacy trimmed maps recover their retained source tails before repartitioning.

There is no rearrangement confirmation or policy choice. The Dart API exposes
only a typed resize action; the old native policy argument stays reserved for ABI
compatibility and has the same automatic semantics. Overwrite/Overdub recordings
and ordinary samples keep their existing behavior. Empty rows after a short final
part accept ordinary samples; genuine overlapping recording footprints reject
the whole edit. Recording colors follow the existing take-lineage identity.

For connected cross-section takes, the section cuts move through the same source:
shrinking carries audio forward, growing consumes later audio. Song repeat counts
stay unchanged, disconnected columns/takes remain independent, and source beyond
Song end remains in the saved map. Expansion can consume all later anchors;
shrinking afterward recreates available continuations without losing the source.

Row edits show no progress surface. Multipliers show progress only after 350 ms.
Competing edits stay blocked through the atomic publication. Preparation does not
hold render exclusion. Ordinary edits preserve transport; replacing mic playback
assets retains the safe stopped commit because seamless live replacement has not
been verified. The user's preference is to continue playback only without a gap.

The recording header now places **MODE** after **REC** and before **VOL**. MODE
opens three inline buttons below the header: **Sub-tracks**, **Overwrite** and
**Overdub**, using the existing control-panel styling. These choices are compact:
32 points high, at most 100 points wide, left-aligned with 8-point gaps; widths
and labels shrink to fit narrow panels instead of stretching across wide ones. The selector has moved out
of Microphone Settings, which retains voice processing and device routes.
Sub-tracks is the initial choice in Dart and the shared iOS/Android native state;
existing recorded sample modes are unchanged. Choices are locked while armed,
recording, processing or playing; Song shows Sub-tracks selected and disables
Loop-only choices. Returning to Loop retains the previous Loop choice.

Ordinary **2×** appends a copy of the section's sample cells; **/2** keeps the
first half, rounding upward for odd lengths. The four-row minimum and full-song
capacity checks remain. Reflow may create/remove continuation anchors, but never
automatically creates sections. Source past Song end stays in the WAV's HPST v2
map as extra final-section parts, excluded from Song playback and available to
later expansion. A destination occupied by another sound rejects the whole edit.
Pasted pieces resolve through live anchor offsets rather than stale map sections.

Import now clears old history **and records the loaded arrangement as the Undo
baseline**. Previously the first rearrangement after opening a project could
become history entry zero, leaving nothing to undo. Resize completion also refreshes
Undo availability immediately. Undo/Redo restores rows, recording maps, anchors,
settings and resident/cold audio resources together; history is session-local.

The footer invokes `table_resize_section` on a Dart worker. Native control
ownership pins the source identities throughout preparation; WAV IO/decoding
never holds render exclusion. Prepared assets, row movement, anchors and events
publish together under render exclusion with one Undo edit. Failed/cancelled
preparation preserves the arrangement/history. Mic structural edits still stop
transport on successful publication. Competing edits are blocked while preparing;
project teardown cancels/drains pending work. FFI prefixes/project JSON are unchanged.

Recording colors follow a stable take lineage across replacement WAV slots,
repeated resizing and Undo/Redo. Derived resource IDs stay unique and carry a
visual lineage key; existing per-slot project color JSON remains unchanged. Color
reconciliation uses accepted native bank snapshots and preserves saved colors on
reopen, without tying unrelated recordings to a recycled slot.

Verification for automatic repartitioning/MODE: **106 focused Flutter tests**
pass for recording UI, selection, layout, color, Undo, source maps/paths, live mic
and FFI layout. Hold-to-repeat tests cover footer movement, release while pending,
sliding away, the minimum row limit and single-action multipliers. MODE fits 230/320/430/768-pixel panels, appears in
the requested order, and opens below the header without a dialog. Production
resize ASan verifies repeated row taps, join/split, a single part plus silent
padding, source identity/order, trailing ordinary samples, other mic modes,
first/middle/last Song edits, unchanged repeats, collapsed-take recovery,
conflicts/failures/cancellation and real Undo/Redo. Pure-map ASan/UBSan covers
retained legacy tails and map reopen. Existing production Song handoff/seek tests
pass. Scoped production analysis has no errors/warnings; informational lints
remain. Logs use `/private/tmp/hp-auto-parts-` and `/private/tmp/hp-mode-panel-`.

The automatic Sub-tracks/MODE revision was installed in place and launched on
iPhone 14 (PID 3108), with all 535 original files present and all 494 audio hashes
unchanged. One startup working-state save only refreshed timestamps, container
paths and two display labels; arrangement settings/audio identities are unchanged.
All project-index entries remain, with one timestamp updated, and all 508 audio
references resolve. Backup/evidence:
`/private/tmp/hp-auto-parts-iphone.g8ONMC/verification-reviewed.json`.

The compact MODE/hold-to-repeat follow-up was subsequently signed, installed
in place and launched on iPhone 14 (PID 3126). All 600 Documents files, including
559 audio files, project index and working states, are checksum-identical before
and after; all 511 audio references resolve. Evidence:
`/private/tmp/hp-hold-compact-iphone.eijxus/verification.json`.

The following deployment records describe earlier revisions and are retained as
backup history; they do not override the automatic rules above.

The earlier November 13 revision was installed on iPhone 14 with all 485 files /
445 audio files preserved; its backup remains
`/private/tmp/hp-ui-resize-iphone-install.P94i0a/`. This follow-up was subsequently
installed in place and launched on iPhone 14. All 489 pre-update files remain;
all 449 original audio files are checksum-identical. The post-copy contains
16 newer recording/resize assets and one newer structurally valid working state;
these were preserved. All ten project-index entries remain (only one timestamp
changed), twelve checkpoints only rebase container paths, and all 506 saved
audio/source references resolve. Evidence:
`/private/tmp/hp-select-followup-iphone.ErfY5i/verification-reviewed.json`.
The final selection-area/color correction was installed in place afterward.
Its backup `/private/tmp/hp-selection-color-iphone.xSdEWe/` verifies all 507 files
and 467 audio files byte-for-byte, unchanged project index/working states and
505 resolved audio references. After the phone was unlocked, the updated app launched successfully and remained
running (PID 2440); launch/process evidence is stored alongside that backup.
Audible phone checks remain separate from host testing and startup validation.

Run the production resize harness with:

```sh
python3 app/tool_tests/run_mic_song_playback_test.py --test section_resize_native_test
python3 app/tool_tests/run_mic_song_playback_test.py --test section_resize_native_test --sanitize address
```

## Latest verified checkpoint (November 12)

- Latest signed source, including the section navigation hardening, is now
  installed in place and running on iPhone 14. All 438 Documents files remain;
  all 398 audio files and project index/latest states match the pre-update
  checksums. Twelve checkpoint metadata files only rebase their audio path's
  container prefix; their other fields and relative targets are unchanged.
  All 124 saved audio references resolve. Backup and verification evidence:
  `/private/tmp/hp-latest-iphone-install.OK18KV/`. No uninstall/storage clearing.
- Song mic playback handoff: a replacement take clears the previous voice's
  retirement flag when its anchor starts. Previously, a different take in the
  same column could start and then be stopped by the next render observer.
  Manual section seeks in both modes evaluate the destination's first row using
  `sv_set_position_and_start`. Native ownership and one recursive
  render exclusion cover the retirement request, target/mic state, effects and that seek.
  Song-to-Song seeks reuse the existing sequence/prepared audio. Old mic voices
  are retired by their pattern-owned IDs through the render observer, rather
  than a live-event NOTE_OFF that can leave a shared take overlapping the new one.
  The original first-repeat gate remains; the earlier removal was reverted.
  The device-free production regression reproduces the silent first repeat and
  old-voice overlap with their fixes removed, then checks separate/shared/discontinuous takes, ordinary
  samples, missing parts, changed repeats, source offsets and stopped navigation
  at 64/257/480/1024-frame callback sizes. A separate concurrent render check
  performs 20 forward/back seeks. The
  existing native publication/restore/live voice suite also passes. The broader
  [section navigation review](section_navigation_stability.md) covers rapid
  switching, pending transport requests, effects, coherent polling and fade
  cancellation; it supersedes the earlier Song-only manual seek implementation.
  Normal and sanitizer runs pass, as do iOS/Android engine/app builds. The broader
  Android update was installed in place after phone approval at 14:39 on
  2026-11-12, launched and stayed resumed. Its installed APK matches the tested
  release by checksum; the earlier narrower deployment below is retained as history.
  These are
  playback fixes; audio assets are loaded before the reproduced failure.
  Run `python3 app/tool_tests/run_mic_song_playback_test.py` on macOS. This builds
  a temporary host engine with the production mobile boundary hooks enabled.
  The signed Android `prod` release was installed in place on Redmi Note 8 and
  launched. APK certificates match and the original install time/data directory
  remain. Private assets could not be checksum-read through ADB; audible device
  confirmation is pending. The previous APK and regression logs are retained at
  `/private/tmp/hp-song-playback-review/`.
- Live recording VOL updates the held voice without restart or an overlapping
  preview. Native rendering checks smooth changes, silence/recovery, shared-slot
  isolation, inherited/restored levels, Loop wrap and current Song anchors.
- Live PITCH also updates held voices in place. Preview is used only when the
  selected sound is inactive, including while transport is playing. Sub-tracks
  waveform lengths follow pitch and part/cursor displays follow actual source
  frames rather than transport repeats.
- All 67 focused pitch/volume/waveform/microphone Flutter checks pass. Complete iOS
  device and Android arm64-v8a/x86_64 engine libraries were rebuilt, and the signed
  iOS release build passed. Android app/device validation remains separate.
- Installed the whole-take Song pitch layout update in place on iPhone 14.
  Launch was blocked because the phone was locked. All 436 Documents files match
  the pre-update checksums, including
  all 396 audio files, the project index and latest states; all 124 saved audio
  references resolve. Backup/manifests:
  `/private/tmp/hp-whole-take-install.CXyZvs/`. A network interruption during the
  post-update copy was resolved by copying its remaining files and re-copying
  the interrupted file; the complete comparison has no missing/changed/added
  files. User listening remains pending.

## Earlier verified checkpoint (November 10)

- Sub-tracks, waveform/bounded selection, Overwrite wrap display, 5 ms mute/solo
  gating, visible mode settings, foreground-output recovery and local path
  relocation are implemented in the working tree and installed on iPhone 14.
- Latest focused suites passed: 16 mic-grid tests, 10 settings tests and six
  local-audio-path tests. Native checks cover cassette rotation/coverage,
  real-engine wrap/mute behavior, prepared publication/restore and hardware-output
  recovery. These were separate targeted runs, not a new full-app regression run.
- After the path-repair update, all 169 root mic WAV/source files matched the
  pre-update checksums. The seven original projects were retained; a separate
  **Recovered mic recordings** project preserves the earlier mic arrangement.
- **User confirmed:** the recovered project opens and plays, and its recordings
  survive closing/reopening the app without a missing-samples notification.
  The earlier apparent loss came from stale iOS Data-container paths.
- Foreground-output recovery has build/native-test evidence, but a direct
  background → foreground → Play confirmation is still not recorded. The full
  Android/cross-section listening matrix and deferred MIC-1/MIC-2 bugs remain open.

## Scope and product behavior

Record a vocal into the sequencer using the phone's built-in microphone and
speakers. Cleanup must preserve singing, humming, held notes, vibrato and quiet
tails. Audio stays local. No live microphone monitoring or cloud processing is
used. Wired routing is implemented as described above; Bluetooth routing and
[street-noise removal](street_noise_removal.md) remain deferred. Normal handheld use is the quality target; stationary-phone
calibration is not part of the normal workflow.

### Controls and selection

- Opening a pattern selects its first cell. MIC appears next to SELECT SAMPLE
  or the current sample name, using the same UI on Android and iPhone.
- MIC opens SAMPLE · MIC · REC · VOL · SETTINGS · PITCH · PAN. MIC is selected;
  VOL is initially unselected. VOL/PITCH/PAN edit the selected cell/sample,
  rather than microphone input gain. SAMPLE disarms REC and restores sample controls.
- Tapping a mic recording in MIC or SAMPLE selects its bounded column piece.
  One outline surrounds the piece; its underlying cells have no individual
  selection outlines. Empty MIC columns select the current section's full height.
  Selecting a layer tab A–E clears the lane selection and shows layer controls.
- REC is light when idle, dark red when armed and red during capture. While
  stopped, REC arms the next main Play. During playback, REC punches in immediately
  at the playhead without restarting transport. The tapped cell's row does not
  determine a live take's start. A second REC tap finishes capture while playback
  continues; main Stop finishes both.
- Capture locks competing grid/section edits while retaining vertical scrolling
  and access to REC/Stop. The recording lane uses uniform, subdued mic styling
  without a bright start cell or anchor icon. A pulsing red edge and dot mark
  the live lane in every mic mode until capture stops. Preview never creates
  sample references in trailing cells.
- Both platforms show **Processing mic sample...** with a progress bar and no
  percentage or model-specific helper prose. Publication remains part of the
  busy state; another take waits until it completes.
- SETTINGS offers the three processing choices below and built-in microphone /
  phone speakers only. Model changes are locked during playback or busy work.

### Microphone lifetime

The first MIC use requests permission if needed and prepares the platform graph.
There is no app-start microphone prewarm. After successful preparation, foreground
MIC ↔ SAMPLE switches retain the graph to avoid repeated initialization lag.
The microphone remains active in SAMPLE: its privacy indicator and power use
continue, but no take is written until REC starts.

Backgrounding, leaving the sequencer, opening Library/Settings or starting the
separate full-mix recorder releases input. Background/navigation cancels the
unfinished take and asynchronously waits for native acknowledgement before
freeing project resources. A running model invocation may need to return before
cancellation completes. Route interruptions may require preparation again.

The main transport Record button starts the output-mix recorder even when MIC is
selected. Starting it releases the prepared microphone graph and switches the
cell panel to SAMPLE; it does not arm a microphone take. An active or processing
mic take must finish before the graph can be released.

### Loop recording

**Overwrite is the initial default.** REC can remain on across wraps. The latest
audio at each reached tape position replaces the earlier pass, including a final
partial overwrite; this is not a latest-complete-loop rule. Cleanup publishes
one sample at the original punch-in row, rotating the captured interval back to
that anchor. Native coverage identifies overlapping old cells/tails to replace
in the destination column. Other columns and shared source files remain intact.
The old destination column is suppressed during capture and pending publication.

**Overwrite display/selection correction (November 10):** one-shot mic takes
are now laid out from their own trigger row and WAV duration, with the same
semitone-quantized pitch as playback. A late Loop take is drawn as a bottom
piece followed by its continuation at the top, cropping the chronological
waveform at the wrap instead of squeezing it into the remaining bottom rows.
Partial takes leave uncovered rows empty; later step expansion exposes only the
actual audio duration. Song drawing clips at the section end instead of wrapping.
Sub-tracks retain their mapped original bounds.

The grid retains all mic anchors in a column, rather than one preferred anchor.
Tap hit-testing resolves the recording at that row in MIC and SAMPLE views.
Both wrapped pieces select the same recording, with separate bounded outlines
when there is an empty gap; settings retain the original trigger row. Untouched
Overwrite recordings/sample cells remain available. A blank MIC-column tap
selects the column instead of jumping back to an unrelated recorded piece.

White recording outlines use each selected recording's waveform spans, even
when MIC arming selects the whole column. An eight-step recording inside a
sixteen-step section therefore has an eight-step outline. Empty columns have
only the existing column highlight. The outline shares normal cell selection's
thick bottom/left and thin top/right edges; wrapped pieces remain separately
bounded. Fourteen focused mic-grid tests cover this behavior.

Verification: 40 focused Flutter regressions cover waveform loading, wrapped
geometry, step-15 full/partial takes, independent takes, pitch, selection and
recording state. Native cassette tests include repeated passes with a partial
final overwrite at a row-15 anchor; circular replacement/conflict checks and
real SunVox capture suppression and wrap-edge renders at 16/44.1/48 kHz pass.
These checks found no capture/rotation defect for the reproduced layout cases;
device listening remains a separate check.

### Reopen after iOS updates (November 10)

Saved local paths can contain a previous iOS Data-container UUID. Local audio
resolution now rebases the complete Documents-relative path into the current
container before basename fallbacks, and includes mic WAVs at Documents root.
The same resolution applies to continuous mic sources on snapshot import and
archive export, so playback and nondestructive step editing retain their files.
Six filesystem regressions cover moved containers, root mic WAVs, source WAVs,
nested paths with duplicate basenames, relative/file-URI paths and missing files.
Update verification must check referenced audio files as well as pattern IDs.
The iPhone update preserved all 169 root mic WAV/source files by checksum. The
user subsequently confirmed that the recovered project plays after app closure
and reopen without a missing-samples warning.

### Foreground audio recovery (November 10)

Foreground audio recovery now waits for lifecycle mic shutdown before
reactivating the iOS audio session and restarting miniaudio output. Play retries
the same recovery and returns failure if output cannot start, instead of
briefly starting a transport with no hardware clock. Recovery preserves the
transport position and never starts miniaudio while the mic AVAudioEngine owns
rendering. A host regression checks recovery, failure propagation and retained
transport state; an iPhone background/foreground listening check is still needed.

### Live recording volume (November 12)

The selected recording's VOL now writes its saved cell volume while the fader
moves, without waiting for the old trailing debounce. One undo entry is recorded
on release. Waveform selection resolves the actual audio anchors even outside
SELECT mode, excluding empty visual continuation cells. VOL never starts a
preview, whether playback is active or stopped, in either the recording/cell or
sample panel. During playback it updates the running recording voice; when
stopped it changes the saved setting silently. PITCH retains preview audition.

The optional engine hook `hypnopitch_cell_velocity(pattern, track, line, module)`
reads the cell's resolved volume under render exclusion. The engine caches its
last host value and sends a velocity update to that voice ID only when it changes.
Sampler's existing volume interpolation smooths the change; position, pitch and
envelopes keep running. Zero silences the voice without retiring it, so raising
VOL resumes in place. Other columns using the same sample remain independent.
Continuous Song Sub-tracks follow the current section anchor, including inherited
sample volume and restored state. Recording VOL still precedes layer/master FX;
extreme distortion can reduce the perceived attenuation of intermediate values.

The production native render harness checks half volume, smooth attenuation,
silence, zero-start recovery, in-position restore, sample inheritance, shared-slot
isolation, Loop wraps and current Song-anchor resolution. Existing mute/solo and
publication/restore checks also pass. All 34 focused volume/microphone UI tests
pass. The complete iOS device archive and Android arm64-v8a/x86_64 libraries were
rebuilt; a normal Flutter build alone would retain the old engine behavior.
The signed iPhone release including no-VOL-preview behavior was installed in
place and launched with all files preserved. Device listening remains pending.

### Live pitch and actual source position (November 12)

PITCH changes are sent immediately to native cell/sample settings, with one undo
entry on gesture end. The weak `hypnopitch_cell_pitch` hook retunes the existing
voice ID and updates retained pitch state without restarting the sample or
changing its volume/envelope. Shared samples in other columns stay independent;
sample defaults affect only inheriting cells. Sampler speed and duration change
normally, as accepted by the user; no duration-preserving pitch DSP is added.

Preview is used when the selected sound is inactive, whether transport is stopped
or running. Active-voice queries exclude virtual previews, distinguish the exact
originating cell, and yield on ownership/slot contention. Pitch previews are also
retired if a selected pattern voice starts during audition. Sample setting
notifiers project accepted native volume/pitch after restore/import as well.

The new `sv_sampler_voice_position` API returns the actual source-frame cursor.
App FFI reads use nonblocking native/render ownership (-2 = busy, retaining the
accepted UI cursor). A notifier driven every third existing central sync frame
refreshes waveform overlays without an extra poller or saved-state writes.
Sub-tracks duration scales with pitch. The active part, page and waveform cursor
follow source frames, including sample wraps and mid-playback pitch changes.
If a pitched Song voice has drifted into source audio outside the section's
planned part range, the display shows that actual part with a take-wide counter.
Waveform files and capture processing are unchanged.

Production render checks verify cursor continuity at 2x/0.5x/1x, independent
shared-slot voices, inherited and explicit pitch, state restore, source wrap/end,
current Song anchors, preview exclusion and busy snapshots. The 67 focused Flutter
checks cover live commits/undo, stopped/active/inactive preview policy, waveform
scaling and actual-source counters, including Song drift across part ranges.
Engine libraries were rebuilt for iOS arm64 and Android arm64-v8a/x86_64. The
signed iOS release was installed in place and launched; the data comparison is
recorded in the latest checkpoint above. Device listening remains pending.

### Whole-take Song pitch layout (November 12)

A continuous Sub-tracks take spanning linked Song sections now has one source
origin and one pitch-scaled time map. Section views show intersections of that
map with their repeat windows, rather than resizing each section's original
source slice separately. A source part can continue across a section boundary;
faster playback can place multiple original parts in an earlier section and
leave later views empty. Padded frames consume time without stretching the
recorded waveform. The counter retains whole-take part numbering, and waveform
clipping, source cursor, repeat paging, hit-testing and selection outlines use
those same source fragments. Changing selection does not restart the map.

Cell PITCH gestures apply to all contiguous anchors of that take in the same
column, committing one undo step at gesture end. Slot reuse in other columns or
a discontinuous source range does not link recordings. Sample-default controls
retain their inheritance semantics. Projection uses current Song step/repeat
lengths; an edited repeat count that breaks native continuity falls back to the
existing section view. Existing Song transport boundaries still govern voice
lifetime; this UI projection does not extend the arrangement.

Verification: 67 focused Flutter checks pass, including 0.5x/2x whole-take
projection across selected sections, repeated windows, padding, and linked pitch
edits with shared-slot isolation and one undo commit. Scoped analysis has no
errors or warnings. Native DSP and engine binaries are unchanged by this layout
follow-up.

### Instant mute/solo (November 10)

Layer and column mute/solo now change a per-voice Sampler gain gate instead of
removing notes from patterns. This covers ordinary samples and continuous mic
lanes, including Sub-tracks. Running voices fade over 5 ms while retaining their
sample position, so unmute resumes immediately at the current playback position.
Other columns sharing the sample remain independent. Native flag writes take
slot render exclusion; Flutter no longer rebuilds all patterns for each toggle.
The full-column mic waveform overlay now shows the existing mute/solo shading.

The production host-render regression verifies both recording/sample voices,
layer/column isolation, muted starts, exact gain ramps, rapid reversal and
in-position resume. The mic-grid widget regression verifies that shading updates
immediately. This does not replace a device listening check.

### Sub-tracks implementation (November 9–10)

The new Loop choice is **Sub-tracks**, alongside Overdub and Overwrite. Song
capture selects Sub-tracks internally. The native callback marks exact pass
boundaries; both recording workers retain the complete captured interval.
Partial punch-ins are padded with silence and Song's initial repeat is retained.
Host-clock boundary conversion allows up to 1 ms of clock variation while
retaining the exact observed cuts. A slightly late first wrap uses zero initial
offset; it must not invalidate the whole take. Native Sub-tracks preparation
failures set explicit messages, and Flutter supplies a fallback for empty errors.
For Song, cleanup processes the entire cross-section take once and writes one
continuous playback WAV. One sample-bank slot is shared by its affected section
anchors. The first encountered anchor starts a SunVox Sampler voice at its saved
file offset; following anchors from the same take do not retrigger it. An
explicit seek retires that voice and evaluates the destination section's first
row immediately, so an anchor at the section start is not skipped.
The retirement flag is cleared when a new anchor starts, after the boundary has
retired the preceding voice; it must not silence the replacement on the next
render callback. Continuous source-adjacent anchors retain their original voice.
Loop mode configures the same sample to loop only the selected section's frame
range. If a section loop count changes after capture, the voice stops at that
section boundary and the next section starts from its own offset. Publication
validates all affected sections and swaps the single sample and anchors together,
so a failed batch leaves the previous columns intact. Flutter records one Undo
after that batch. A Loop-only take still loops its ordered parts in one sample.

The UI shows at most four vertical waveform strips per page. Pages slide and
fade when playback reaches the next group of four. A nearly transparent counter
stays at the top of the visible column as the grid scrolls: capture shows the
current part number, playback shows current/total for this section's piece, and
idle shows its total. Song parts beyond the configured repeat count are gray.
Waveform extraction runs in a Dart isolate, reads the saved playback WAV and
its HPST edit map, and caches peak envelopes independently for each part.
Original step counts in that map bound both drawing and selection after end
expansion; transport padding remains silent and appears as empty grid cells.
The lane styling persists in SAMPLE view. Placing an
ordinary sample in a Sub-tracks section column clears that section's prior lane
in the same native cell edit. Archive export includes the continuous source WAV
and restores its path on import. New mic samples carry mode metadata, so
single-part recordings retain mic styling.

This remains **unverified on phones**. The source WAV is retained and each new
Sub-tracks playback WAV now embeds its exact source spans and reversible end
resize map in a RIFF chunk. The native remapper can trim/pad passes, select
section groups by their anchor offset, and render a replacement WAV from the
immutable source. End-step insertion/deletion and direct section-length changes
now prepare new assets for every affected lane before changing rows, then
publish their new anchors as one Undo edit. A preparation failure leaves the
table and prior lanes unchanged. While playing, this edit stops transport
before publication; seamless live resizing is not implemented. Section delete,
reorder, duplicate and paste into an existing section also stage replacement
assets and update all affected anchors before recording one Undo edit. The
renderer leaves unchanged source-contiguous joins untouched and smooths edited
joins. A missing Song part becomes silent at the exact repeat boundary.

The iOS device archive and all four Android ABI libraries were rebuilt with the
pass-boundary hook. A signed iOS release build, a `prod` Android debug APK
build, and focused Flutter/native tests pass. Both platforms still need an
audible cross-section continuity test. On-device end resizing, section edits,
Undo/Redo and archive reopen still need verification before Sub-tracks can be
considered release-ready.

**Overdub is an optional Loop setting.** It retains every recorded pass while REC
stays on. After REC stops, the selected model processes the complete interval
continuously; cleaned passes fold onto one loop, and the existing column is mixed
in once. Later silent loops do not erase earlier singing. Earlier column audio
stays audible during capture and participates in the echo reference. Newly
recorded passes become audible only after Stop, processing and publication.

Overdub writes one full-length 48 kHz stereo WAV at the section's first row,
preserving punch position inside that audio. Existing gain, pan, pitch and offset
are baked into it; layer effects remain live. It uses independent worker decoders
and the shared resampler, not an offline SunVox render, so arbitrary pitched/offset
columns and short note releases may differ from live Sampler playback. The sum
is attenuated only when necessary to avoid clipping. During playback, the old
column switches to the prepared mix at an exact Loop boundary. One Undo restores
the previous column/assets. The session mode resets to Overwrite after restart.

### Song recording

Song captures continuously from the playing/selected section until Song end or
REC-off. Each section produces one sample containing all its repeats. Live
punch-in anchors the first sample at the current row; stopped recording and later
sections use their first row, always in the chosen column. Stop retains completed
sections and the current partial interval; intervals below the existing 50 ms
minimum are omitted. A persisted `play_once` cell flag prevents retriggering at
each repeat. Audio capture continues through section handoffs; processing and
publication run sequentially after capture. Settings keeps Sub-tracks, Overdub
and Overwrite visible in both transport modes. Song selects Sub-tracks and
disables the Loop-only choices with an explanation to switch to Loop mode.

### Persistence, duration and playback

Final WAVs are private project assets using the normal sample-bank/snapshot flow,
with save/reopen and Undo support. Normal takes do not create a Microphone-library
entry or raw/stage archives. Developer archives require explicit
`HP_MIC_TAKE_DIAGNOSTICS=1` or `HP_MIC_NEURAL_CHECK=1` opt-in. Unreferenced Mic
cache entries can be reclaimed for slots; referenced samples, preview/processing
resources and existing audio files are protected.

There is no artificial 30-second take/section cap or hidden 31-second NKF rejection.
Loop and Song use bounded audio spools, worker-written mic/reference files and
unlinked, disk-backed processing buffers. Storage, processing time, page residency,
RIFF size and engine limits still apply. NKF alignment analyzes at most the first
31 seconds; model state continues through the full take. Each publication needs
an available unreferenced bank slot. Resource failures must preserve the destination.

Neutral samples use SunVox event **note 61** and exact WAV-rate playback (sampler
controller 121). Newly written mic WAVs keep 5 ms raised-cosine edge fades,
including No processing and full Loops, to prevent the reported end/retrigger
click. These fades retain duration; existing WAVs are not rewritten.

## Processing and platform differences

| Choice | iPhone | Android | Important difference |
| --- | --- | --- | --- |
| DTLN 512 (default, model 2) | Core ML | Author's two TFLite models through native C API | 16 kHz processing; 512-sample frame / 128-sample hop. Lost bandwidth is not restored by upsampling. |
| NKF → Vocals (model 9) | Core ML NKF and MDX Vocals | Pinned NKF checkpoint exported to explicit-state ONNX, original MDX Vocals ONNX through ONNX Runtime | Same intended algorithm/weights, different runtime. Android Vocals took about 27 seconds per chunk with NNAPI on Redmi Note 8; long takes may take minutes. |
| No processing (model 10) | Captured mic, no model | Captured mic, no model | No automatic output-level adjustment; playback edge fades still apply. |

Processed takes on both platforms use the same automatic output-level adjustment.
The NKF → Vocals chain remains the preferred listening candidate based on earlier
iPhone feedback, while DTLN remains the native/UI default. Android synthetic NKF
matched the iPhone implementation within 3.73e-8 maximum absolute difference;
that does not prove equivalent real-vocal isolation or complete-chain output.

On iPhone, AVAudioEngine captures input and renders SunVox with Apple voice
processing disabled. Android uses a 48 kHz miniaudio/AAudio duplex callback with
explicit built-in mic/speaker selection; ordinary playback retains OpenSL ES.
Both platforms feed the same mono speaker waveform to the model reference during
capture, including right-panned backing; idle playback stays stereo. The earlier
Android opening error came from requesting AAudio while `MA_NO_AAUDIO` disabled
it; that build conflict is fixed and built-in routing was verified on Redmi.

Legacy filter/calibration experiments and research tooling remain in source/cache;
they are not extra current UI choices. Calibration comparisons, model pins,
licences and historical listening evidence live in the
[neural experiment log](microphone_neural_poc.md). The large model menu and quiet
calibration loop are not normal product requirements. Reopen model exploration
only for a specific listening or performance failure.

## Architecture and scope assessment

Native table, sample bank, transport and microphone state remain authoritative.
Flutter sends FFI commands and projects acknowledged results through the existing
timer/notifiers. Read buffers, prepared events and resident audio caches are
lifetime-bound views/resources, not a second editable project. See the shared
[native synchronization contract](../native_state_sync_pattern.md).

| Boundary | Current mechanism |
| --- | --- |
| Native commands/workers | Shared recursive native control mutex; transactions batch edits but do not replace ownership. |
| Rendering | SunVox sound mutex excludes canonical edits. Android keeps slot locking enabled; `SV_INIT_FLAG_ONE_THREAD` is not used. |
| Capture/processing | Audio callback appends to bounded spools. Existing worker performs file IO, inference, decoding and event preparation. |
| Mic publication | `NativeAudioEditLock` tries ownership without waiting; busy publication stays pending. Validate generation, cells, section and sample dependencies, then copy prepared data. |
| Flutter reads/export | Guarded caller-owned table/bank buffers with rebased pointers. Busy timer reads retain the last accepted result; exports freeze buffers and verify versions. |
| Undo/redo | Native worker prepares resident/cold sample resources and section events, then commits coherent table/bank/events. Failed staging leaves state and history cursor unchanged. |

Versions and `table_mark_content_changed()` detect/invalidate changes; they do
not serialize writers or protect borrowed pointer lifetime. Ordinary render read
hooks use render exclusion; the prepared-publication hook may try native ownership
but must not wait for a worker. The worker metadata bug below is a remaining
exception to the intended ownership contract.

Logical unload retains a bounded decoder/sampler cache. Reuse checks identity
and engine generation. Cold undo stages only in idle, logically empty slots,
then moves decoder ownership and sampler mappings without loading live modules.
Section identities let shortening preserve a valid current step/clock. Removing
the playing section restarts its previous surviving section at step one, or the
first remaining section if none precedes it. Ordinary undo avoids global note-off.

These safety mechanisms are justified by smooth playback. Cold/structural undo
and the offline Overdub mixer account for the largest additional complexity;
they implement requested behavior rather than basic microphone capture alone.
Keep the architecture; prefer small local fixes. Later cleanup candidates are
unused filter paths, isolated diagnostics, shared PCM16 WAV writing, named phases,
one model manifest and generic names/types for prepared events reused by Undo.
A new global edit-owner thread, command bus or processor registry is unnecessary.

The full review compared local `master` (`2597e693bc5df`), branch commit `141e306`
and the working tree. Before consolidation, the source inventory was about
216 files / 47,000 added text lines, including intended untracked files but
excluding unrelated `wav_sample_picker/` and ignored downloaded artifacts.
Over half the added lines were vendored libraries; application plus SunVox code
accounted for about 9,700 additions. Android model payloads add about 103 MiB.
The previous branch commit already includes layer/master gain and distortion,
so the eventual merge is broader than “initial microphone setup.” Those effects
use the ordinary native buses/persistence, not mic cleanup; see
[gain/distortion](sunvox_integration/gain_distortion.md).

SunVox itself changed in six source/API files for render hooks, nonblocking
exclusion, transport/pattern queries and sampler voice ownership. Capture/models
remain outside the fork. Always document library source changes in its dedicated
[MODIFICATIONS.md](../../native/sunvox_lib/MODIFICATIONS.md). Normal app builds
consume prebuilt engine binaries; source edits require the explicit rebuild.

## Known bugs — fixes deferred by user

These bugs are documented for later work. They remain in source; no fix is being
implemented now. This deferral does not establish thread-safety completeness or
remove the risks below.

### MIC-1: worker sample-pitch read lacks native ownership

**Priority: high. Platforms: Android and iPhone. Status: deferred.**

After processing, overwrite coverage reads `sample->settings.pitch` from the
canonical pointer returned by `sample_bank_get_sample()`, outside native ownership.
Locations at review: `android_mic_recording.cpp:348–350` and
`ios_mic_recording.mm:768–772`. The pitch setter uses `NativeStateLock`; the worker
reader does not. A later locked duration query cannot protect an earlier read.

**Edge case:** a concurrent native settings change/restore overlaps coverage
calculation. It can produce inconsistent replacement coverage; unprotected C++
read/write access is undefined behavior. UI edit gating reduces opportunities
but does not supply native ownership. A controlled host harness exercised the
actual Android worker path against a writer using the real native mutex;
ThreadSanitizer reported the race at Android line 349. This was not a reproduced
phone UI failure; the matching iOS path was source-inspected only.

**Future minimal fix:** copy required section geometry and sample metadata/durations
under one short native ownership scope, then calculate privately. Do not hold a
render lock through file IO, model inference or the processing pass. Add a focused
contention regression. No new architectural owner is needed.

### MIC-2: cancelled Android output WAV can remain on disk

**Priority: medium. Platform: Android. Status: deferred.**

Worker phase 3 can finish writing `published_path` after cancellation changes the
generation. It skips publication but does not unlink the successful output;
phase 9 removes raw mic/reference spools only. iPhone explicitly unlinks its
successful output on the same generation mismatch.

**Edge case:** REC cancellation/background/navigation lands just after output
writing and before publication. The unused WAV consumes storage; repeated
cancellations of long takes can accumulate files. A deterministic host harness
cancelled immediately after the production writer closed its output: Ready was
acknowledged, nothing published, and the WAV remained. Mono writers also lack
unlink-on-write-failure cleanup, unlike the Overdub writer; partial-output cleanup
was source-inspected, not tested with a full-disk fault.

**Future minimal fix:** give the job ownership of unpublished outputs, clean them
on failure/cancellation after work drains, and transfer ownership on publication.
Never unlink an asset referenced by committed state or undo. Test cancelled
successful output and write failure. This requires no audio-callback file work.

## Validation, installation and remaining limits

Earlier consolidation review: **59 Flutter tests passed**, covering controls, grid,
transport/planning, FFI, pending undo and bus drive. Native checks passed for
Overdub, cancellation, long takes, scratch storage, prepared publication and
real-engine wrap playback. Specific regressions include:

- One voiced Overdub pass followed by two silent loops survives in the saved WAV.
- 100-second capture with an 80-second Loop result, and 110-second Song capture
  split into 70-/40-second WAVs; cassette partial-pass behavior and cancellation.
- Scratch DSP matches heap output; storage allocation failure is recoverable.
- Neutral note/exact-rate playback and wrap edges at 16/44.1/48 kHz.
- Continuous backing during delayed cold restore, structural undo, section removal,
  unchanged state/history on capacity/file failure, coherent publication and no
  C++ allocation in the prepared commit.

Earlier ASan/UBSan and TSAN integration checks passed within their covered paths;
the prebuilt SunVox archive itself was not sanitizer-instrumented. The targeted
MIC-1 audit subsequently exposed the missing worker ownership. The two audit
harnesses were temporary `/tmp` checks, not committed regression tests.

Isolated Redmi measurements recorded resident commits around 0.44–0.51 ms and a
maximum-layout mic publication around 0.469 ms. These exclude full live-device
load. Commits are bounded but can cover 2,048 rows × 20 columns. Pattern creation/
capacity growth still takes render exclusion during preparation; cold Undo can
hold native control ownership long enough to delay FFI/UI reads while audio
continues. Some scratch allocation/processing loops have coarse cancellation
points. These checks do not establish worst-case callback deadlines or all
legacy scalar-prefix ownership; those remain review/validation limits.

The latest all-passes Overdub correction was built, update-installed and launched
on iPhone 14 and Redmi Note 8, retaining existing application IDs and app data.
Earlier Redmi checks verified built-in routing, a real DTLN take and Overdub with
Undo/Redo while playback continued. That documentation consolidation did not
perform a fresh build/install; later November 10 iPhone updates and reopen
verification are recorded in the latest checkpoint above. Build commands, signing setup,
packaging/model fetches and MIUI install requirements are in the
[self-build guide](microphone_self_build.md); do not uninstall or clear data.

Keep phone testing simple: sing one loop, leave REC on for two silent loops in
Overdub, finish and listen; compare Overwrite; then save/reopen and Undo/Redo.
For model quality, use a short phrase at normal volume with a held note and quiet
tail. Longer processed listening, ordinary movement, accumulated vocal bleed,
interruptions/route recovery and maximum-layout load still need device checks.
Compilation/synthetic checks alone do not establish equal iPhone/Android quality.

## Supporting references

- [Build/install instructions](microphone_self_build.md): commands and prerequisites.
- [Native state synchronization](../native_state_sync_pattern.md): shared app contract.
- [SunVox fork modifications](../../native/sunvox_lib/MODIFICATIONS.md): engine contracts/rebuilds.
- [Neural experiment log](microphone_neural_poc.md): model provenance/research history.
- [Archived update/review/plan snapshots](archive/microphone_update_history_2026-11-08.md): historical evidence only.
