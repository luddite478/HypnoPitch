# HypnoPitch: current working-tree status

November 28 Song handoff fix. The iPhone recording from November 27 carried
section 1's mixer into the first 95 ms of section 2. SunVox now schedules
section mixer controls at the same frame as the destination's first row. The
checkpoint replay matches the manually aligned reference. Native stress,
AddressSanitizer and both Android native Release builds pass. Signed iOS
1.1.10 (39) was installed in place on iPhone 14 and launched (PID 6572).
All 983 Documents files remain, including 14 projects, 21 working states and
35 indexed checkpoints. All 866 audio hashes match. Startup rebased three
paths in the library index. Backup and verification are in
`/private/tmp/hp-song-mixer-iphone.Adqw1r/`. Phone listening is pending.

November 15 wired routing: mic settings expose built-in/wired input and
speaker/wired output with Bluetooth excluded. Route edits require stopped playback
and no active take. iOS speaker selection also chooses built-in input; wired mic
selects wired output. Android uses discovered explicit device IDs. Capture retains
the existing 48 kHz hardware input requirement; unsupported accessory formats
report a clear error. 37 focused Flutter tests,
Android native arm64 and Kotlin release compilation pass; signed iOS builds.
Wired hardware/listening validation remains outstanding; 44.1 kHz-only microphone
input is unsupported.
No new denoiser or automatic processing-model change was introduced. See the
[mic handoff](features/microphone_recording_status.md#wired-audio-routes--november-15).


November 14 recording-provenance follow-up: a 96.144-second output-mix MP3 had
been automatically placed in section 1 / layer E / column 1, using preview slot
100. Production isolated rendering with the user's backed-up file reproduced
audible playback in section 2 / loop 2 despite no anchor there; clearing its real
origin silenced it. Output-mix Stop now keeps the recording/checkpoint workflow
without loading a bank slot, clearing layer E or inserting a grid note. Recording
display/selection identity also follows stable recording IDs/paths when old mode
metadata is absent, so those files show REC rather than an unmarked sample cell.
Reloading the same native file/ID retains mic mode, part counts and source path;
a different asset still clears them. New mic_rec_N IDs use the intended prefix.
64 focused Flutter checks and the native bank residency/reload regression pass;
both Android native release ABIs rebuilt. Signed iOS release installed/launched
(PID 3887), and the user confirms the patterns are visible again.

A manual data-transfer error during the requested latest-pattern cleanup briefly
removed the phone's project list/data. The complete 791-file backup was restored.
All 12 pattern entries and 24 indexed checkpoints are present; all 742 original
audio hashes match and all 1096 saved audio references resolve. Other project
drafts are byte-identical to backup. All 280 regular sample placements remain.
The earlier connected mic take was removed as requested; the user's subsequent
new mic take/checkpoints/audio were preserved, and the newly auto-inserted output
mix cell was removed. Active data directories have app-owned write access.
Recovery backups remain local and on-device. No cache format/routing changes
were shipped. See [transfer safeguards and recovery evidence](features/iphone_data_recovery_2026-11-14.md).
Evidence: `/private/tmp/hp-recording-provenance-iphone.OCAoFn/verification-reviewed.json`.
Post-update listening and a new on-device autosave were not exercised here.

November 14 live repeats/deletion/control update: Song repeat edits now update
the active SunVox pattern under render exclusion while preserving its elapsed
repeat and playhead; the next boundary uses the new count. Loop mode stays
infinite. Reproduced incomplete DEL with two overlapping wrapped recordings:
both selections resolved to the top waveform, skipping the underlying anchor.
Populated cells now retain their own targets, also fixing ordinary samples
covered by a waveform. Deleted Sub-tracks lanes clear runtime trigger state.
Cross-section voice ownership follows the current piece, fixing an earlier-piece
deletion cutting a surviving later piece. Other section pieces/column copies
remain outside the selection. Layer effect overlays use A–E rather than section
numbers/L1…; delay parameter arrows and labels match EQ styling.
54 focused Flutter checks pass. Production render tests cover live count changes,
deletion/re-adding/copies and cross-section playback at four block sizes, also
passing AddressSanitizer. Full navigation stress passes. Both Android release
native ABIs rebuilt; the signed iOS release is installed and launched on iPhone 14
(PID 3407). All 785 files remain and all 736 audio hashes match; all 542 saved
audio references resolve. Only startup timestamps and container paths changed.
Phone interaction/listening checks remain separate. Evidence:
`/private/tmp/hp-live-loops-delete-iphone.ghs9fP/verification-reviewed.json`.

November 13 header background/name refinement: the selector/mode group is now
borderless and lighter, with larger width/height-dependent padding. Its height
stays at or below 90% of the header. White sample selector/name styling, regular
inactive mode buttons and light-orange active MIC remain. Mic display names omit
the `.wav` suffix, including existing takes; audio filenames and regular sample
names are unchanged. The signed iOS release built, installed in place and launched
on iPhone 14 (PID 3182). All 731 files remain and all 690 audio hashes match;
513 saved audio references resolve. Arrangement data is unchanged; only mic
display names, startup timestamps and container paths changed. Evidence:
`/private/tmp/hp-header-micnames-iphone.4notCE/verification-reviewed.json`.

November 13 final header colors: SELECT SAMPLE and the selected sample name keep
their previous white styling. Inactive MIC/SAMPLE mode switches use the regular
button colors; active MIC is light orange with dark text. Compact group padding
is unchanged. The signed iOS release built, installed in place and launched on
iPhone 14 (PID 3178). All 727 pre-update files remain and all 686 existing audio
hashes match; two newer recording files and the newer working state were retained.
All 515 saved audio references resolve. Evidence:
`/private/tmp/hp-mic-colors-iphone.u4rHwC/verification-reviewed.json`.

November 13 compact sample/MIC controls follow-up: the selector/switch group has
small horizontal/vertical insets, lighter controls and a distinct MIC highlight.
Mode choices are centered and can select the next take's mode during playback
or capture; the active take keeps its latched mode. New recordings receive
`mic_rec_N` names. Deleting their final placement evicts the unused mic bank
entry while retaining its file for Undo. The cleanup helper uses the existing
`CellData` reader, fixing both the missing FFI extension and `Size` import conflict.
The signed iOS release builds, installs in place and launches on iPhone 14
(PID 3160). All 725 files remain and all 684 audio files match their backup;
514 saved audio references resolve. Only startup timestamps and relocated
container paths changed. Evidence:
`/private/tmp/hp-mic-controls-iphone.zC5roN/verification-reviewed.json`.
This deployment verifies build/startup/data preservation; interaction and listening
checks for these latest changes remain separate.

November 13 hold/compact MODE follow-up: holding +/- repeats after 350 ms, waiting
for each edit and then 75 ms before the next; release/cancel/movement, limits,
section changes and failures stop repetition. Moving footer widgets cannot lose
the held pointer or leave repeating work queued. Multipliers remain single-tap.
MODE choices are now 32 points high and at most 100 points wide, shrinking with
fitted labels on narrow devices rather than filling the panel. Focused UI tests
cover asynchronous release, scrolling, limits and sizing at 230/320/430/768 px.
All 106 focused Flutter tests pass; scoped production analysis has no errors or
warnings (existing informational lints remain). The signed iOS release was
verified, installed in place and launched on iPhone 14 (PID 3126). All 600 files,
including all 559 audio files, project index and working states are checksum-
identical before/after; all 511 audio references resolve. Backup/evidence:
`/private/tmp/hp-hold-compact-iphone.eijxus/verification.json`.

November 13 automatic Sub-tracks/MODE update (supersedes the row-only rules below):
all four section controls repartition Sub-tracks automatically, with no policy
or confirmation dialog. Shorter sections produce more parts, longer sections
fewer; one remaining part keeps its actual waveform length and adds silent/empty
rows. Source order/speed/pitch and original assets are preserved. Connected Song
cuts reflow into following sections with unchanged repeats and retained overflow;
shrinking a formerly collapsed take recreates continuations. Other mic modes
keep their existing behavior. MODE now sits between REC and VOL and opens three
inline choices; it has moved out of Settings. Sub-tracks is the shared native/Dart
default. Mic resource replacement retains the safe stopped commit; seamless live
replacement has not been verified. Source/UI/Undo/color/path/FFI/live-capture
regressions (101 focused Flutter tests) and production ASan resize/Song playback
tests pass. Both Android native release ABIs build successfully. The automatic
revision was installed/started on iPhone 14 (PID 3108): all 535 files remain, all
494 audio hashes match; one startup save only refreshed paths/times/display names,
with arrangement settings/audio identities unchanged. All project entries remain
and 508 audio references resolve. Evidence:
`/private/tmp/hp-auto-parts-iphone.g8ONMC/verification-reviewed.json`.

Historical November 13 row-only correction (superseded above): local `+`/`−` now bypass audio/map preparation
entirely and retain the recording slot, source and parts unchanged (Loop or Song).
Connected takes keep the established cross-section cut/spill behavior. Row edits
show no progress dialog; multiplier progress is delayed 350 ms. All 41 focused
grid/layout/Undo tests and production resize ASan pass, including repeated row
edits with the immutable source temporarily unavailable and real Undo/Redo.
The signed iOS release and both Android native release ABIs build successfully.
Installed in place on iPhone 14: all 531 files / 491 audio files are unchanged;
project index/working states match and all 505 saved audio references resolve.
Backup: `/private/tmp/hp-row-only-iphone.JvhKiG/`. After unlocking, the updated
app launched successfully and remained running (PID 3009). Device listening and
interactive checks remain separate.

November 13 selection/color follow-up: rectangular selection now keeps empty
placement cells outlined when crossing a populated sample, while recordings keep
their full waveform boundaries. Target counts/settings remain sound-only. Edited
recordings preserve their project color across replacement sample slots, repeated
resizes, Undo/Redo and reopen using a visual take-lineage key in unique derived
asset IDs. The existing project JSON and FFI state layouts remain unchanged.
Focused Flutter regressions pass (74 tests), including actual finger drags and
color/slot reuse; production resize ASan and pure-map ASan/UBSan pass.
Installed this revision in place on iPhone 14; signature and app identity verified.
All 507 files, including 467 audio files, are checksum-identical after installation;
project index/working states are unchanged and 505 audio references resolve.
Backup/evidence: `/private/tmp/hp-selection-color-iphone.xSdEWe/`.
After unlocking, the updated app launched successfully and remained running
(PID 2440). Device listening and interactive gesture validation remain separate.

Updated **2026-11-13**, including the recording selection/section-footer work.
The user's confirmed iPhone reopen/playback check remains recorded below. Read [the app overview](README.md) for features, architecture and source
locations. This file records current evidence and unfinished work; it is not a
full-app release certification.

## Working baseline

- Flutter/Dart app for iOS and Android; Provider state, Dart FFI, native C++ /
  Objective-C++, modified SunVox and miniaudio. Version: **1.1.7+35**.
- The active app startup is offline Projects/Patterns, local library and
  sequencer. Authentication, threads, server sync and collaboration described in
  older documents are not the current startup architecture.
- The sequencer, persistence, UI, native synchronization and mic changes span a
  large uncommitted working tree. Inspect `git status` and scoped diffs before
  editing. Preserve existing work; do not restore entire files to HEAD as a way
  to undo one recent change.
- Earlier iPhone deployment (2026-11-13, selection/row follow-up): signed release
  installed in place on iPhone 14 and launched; it remained running through
  post-update verification. All 489 pre-update files remain and all 449 original
  audio files are checksum-identical. The post-copy has 505 files / 465 audio:
  16 new recording/resize assets and a newer valid working state appeared during
  verification and were preserved. All ten project-index entries remain, with
  only one update timestamp changed. Twelve checkpoints only rebase their audio
  container paths. All 506 saved audio/source references resolve. Evidence:
  `/private/tmp/hp-select-followup-iphone.ErfY5i/`, including
  `verification-reviewed.json`. No uninstall/storage clearing. Listening and
  further manual UI validation remain separate.
- Earlier iPhone deployment (2026-11-13): the signed recording UI/section-resize
  release was installed in place on iPhone 14 using the existing app identity
  and signing team. Signature verification passed; the app launched and remained
  running. All 485 Documents files, including all 445 audio files, project index
  and seven latest states, are checksum-identical before/after. All 504 saved
  audio/source references resolve. Backup/manifests and install evidence:
  `/private/tmp/hp-ui-resize-iphone-install.P94i0a/`. No uninstall/storage clearing;
  audible/device interaction checks remain pending.
- Previous iPhone deployment (2026-11-12): rebuilt the latest source as a signed
  release, verified its signature, and installed in place on iPhone 14. The new
  app launched and remained running, including after the post-update backup.
  All 438 Documents files remain; all 398 audio files and the project index/latest
  states are checksum-identical. Twelve checkpoint JSON files changed only their
  `audio_file_path` container prefix; relative targets and all other fields are
  unchanged. All 124 saved audio references resolve. Backup/manifests and install
  evidence: `/private/tmp/hp-latest-iphone-install.OK18KV/`. The reported manual
  startup failure's original cause was not established; the older app also
  accepted a CoreDevice launch before replacement. The latest build remains
  version 1.1.7 (35), since local build iterations share that version number.
- Latest section navigation hardening passes normal/native sanitizer checks,
  clean iOS/Android engine rebuilds, signed Android release build and unsigned
  iOS release compilation. After phone install approval, the matching-signed
  Android prod release was installed in place on Redmi Note 8 at
  **2026-11-12 14:39:00** and launched/resumed. The installed APK checksum matches
  the tested artifact; original install time/data directory remain unchanged.
  Private audio files could not be checksum-read with release ADB `run-as`.
  See [review, test matrix and APK/rollback paths](features/section_navigation_stability.md).
- Earlier Android deployment: the reviewed Song mic playback handoff/seek fix was
  built as a signed `prod` release and installed in place on Redmi Note 8 on
  2026-11-12. The app launched and remained resumed. Old/new APK certificate
  SHA-256 digests match; the original `firstInstallTime` (2026-11-06 19:22:58)
  and private data directory are unchanged. The previous APK and focused native
  regression/baseline logs are under `/private/tmp/hp-song-playback-review/`.
  Private project/audio files were not checksum-verified; this release app does
  not provide ADB `run-as` access. Device listening remains pending.
- Delay update deployment on 2026-11-12: signed iPhone 14 release was installed
  in place and launched. The fresh pre/post Documents copies have identical
  checksums for all 436 files, including 396 audio files. Backup and manifests:
  `/private/tmp/hp-delay-install.RlavVa/`. Audible delay behavior is unverified.
  The matching-signed Android prod APK was installed in place on the Redmi Note
  8 with `adb install -r`; the app launched and stayed in the foreground. Its
  original `firstInstallTime` and private `dataDir` remain. Android private
  project files were not checksum-verified because this release app does not
  allow `adb run-as`; the previous APK is saved at
  `/private/tmp/hp-delay-android-before.apk`.
- Earlier iPhone deployment: signed iPhone 14 release update with whole-take
  pitch layout across linked Song sections and linked-anchor pitch gestures,
  installed in place on 2026-11-12. Launch was blocked because the iPhone was
  locked. All 436 Documents files were
  identical by checksum before and after installation, including all 396 audio
  files, the project index and latest states. All 124 saved audio references
  resolve. Backup/manifests: `/private/tmp/hp-whole-take-install.CXyZvs/`.
  A network disconnect interrupted the post-update copy; copying only the missing
  files and the interrupted file completed the verified comparison. Device
  listening remains pending. Earlier backups remain at
  `/private/tmp/hp-live-pitch-install.nbd3Kn/` and
  `/private/tmp/hp-output-record-install-20261110/`. iOS and Android engine
  libraries were rebuilt for live pitch; this Flutter layout follow-up uses
  those same engines. No Android app deployment/device check is claimed.

## November 13 recording UI and resize follow-up

SELECT now takes priority over prepared MIC mode for taps and real finger drags,
so samples and recordings stay selected together. Custom Select shows colored
**REC** / **REC 2** chips for recording anchors/copies, rather than a sample-slot
number or covered-cell count. Recording geometry, boundaries and continuation
chevrons retain the earlier fixes.

**+**/**−** resize without a prompt and retain recorded source spans. Loop tails
reappear after expansion; connected Song takes carry excess source audio across
section cuts. Only **/2**/**2×** ask **Rearrange section recordings?** with **Yes**,
**No**, and a close control, using the app's dialog style. Repeat/trim is removed.
The circular buttons center their icons/text, have 16-point internal / 40-point
inter-pair gaps, and wrap their pairs on narrow screens. Project import now seeds
the loaded Undo baseline, fixing the first rearrangement being un-undoable.

Verification: **71 Flutter tests**, native resize with real Undo/Redo under ASan,
the pure map harness under ASan/UBSan, and the existing Song handoff/seek suite
pass. Tests include actual mixed drags, copied REC chips, no-prompt row changes,
first loaded-state Undo, row-tail recovery, cross-section spill, and four screen
widths. Scoped analysis has no errors or warnings (informational lints remain).
Android arm64-v8a/x86_64 release and signed iOS release builds pass. See the
[current mic handoff](features/microphone_recording_status.md#recording-selection-and-section-footer-november-13-follow-up)
for behavior and source/resource contracts. Deployment evidence is in the working
baseline above; audible phone validation remains pending.

## Latest implemented behavior and fixes

| Area | Current result | Verification / limit |
| --- | --- | --- |
| Mic modes | Loop has Overwrite (initial default), Overdub and Sub-tracks. Song records Sub-tracks. All three choices remain visible in settings; Song disables the Loop-only choices with an explanation. | 10 focused settings tests passed; installed on iPhone. |
| Output mix Record | The main transport Record starts full-mix capture even with MIC selected. It releases the prepared mic graph and switches the cell panel to SAMPLE. | Focused mic handoff test passed; the updated app was installed and launched on iPhone 14, but this button has not been exercised there. |
| Sub-tracks | Continuous processed take, pass/section markers, shared section anchors, Loop part cycling and Song repeat alignment. One continuous Song voice can pass adjacent section boundaries without retriggering. | Native/Flutter coverage exists; complete audible cross-section and platform regression matrix remains pending. |
| Song mic playback handoff | Replacement mic anchors clear the old voice's retirement flag; manual Song section seeks trigger the destination's first row under one native/render ownership scope. The first-repeat trigger gate is retained. | Production host rendering reproduces missing-first-repeat and old-voice-overlap failures, then passes separate/shared takes, source discontinuities, changed/missing repeats, ordinary samples and stopped navigation at four callback sizes, plus 20 concurrent seeks. Existing native publication/restore/live-voice checks pass. Android device listening for this correction remains pending. |
| Rapid section navigation | All native navigation exports share current mode/playing dispatch, coalesced first-row seeks, exact pattern voice retirement and immediate section controls. Automatic Song handoffs schedule layer effects on the destination's first frame. Loop no longer creates stop/restart/fade workers per tap. Coherent cursor polling cannot restore a stale section. Cancelled fades cannot change a newer Start. Stop uses a nonblocking render request. | [Review and test matrix](features/section_navigation_stability.md) covers over 16,000 section selections, isolated-audio comparisons, concurrent rendering, real mixer graph/tails and Stop/Start bursts. Device deadlines and listening remain pending. |
| Mic UI | Persistent vertical waveforms in MIC/SAMPLE, at most four strips/page, active-part paging/counter, recorded bounds after resize. Late Overwrite takes wrap visually at the correct waveform position; multiple takes in a column remain represented. | Focused waveform/grid and native cassette/wrap tests passed; no blanket UI/device QA claim. |
| Recording selection | Light column highlight remains as before. White outlines derive from the selected recordings' actual waveform spans, even if arming selected the whole column. Thick bottom/left, thin top/right, matching cell-selection weights. | 14 mic-grid tests passed, including eight recorded steps inside sixteen and wrapped takes. |
| Live recording VOL | Fader changes update the held voice without restarting it. Zero silences it and raising VOL resumes in position. VOL never starts preview, including when stopped or in the sample panel; waveform selection resolves actual audio anchors. | Production render tests cover smooth half-volume/zero/recovery, shared-slot isolation, inherited sample volume, restored state, Loop wrap and current Song anchors. 34 focused Flutter tests pass. iOS/Android engine libraries rebuilt; signed iPhone update including the no-preview behavior installed and launched with all files preserved. Device listening pending. Recording VOL still feeds layer/master distortion. |
| Live PITCH / source cursor | Held voices retune in place; inactive selected sounds use preview even while transport runs. One undo commit per gesture. Multi-section Sub-tracks scale as one complete take before projection onto section/repeat windows; linked anchors share cell pitch edits with one undo. Part/page/cursor displays use real source frames. | Production native render checks cursor continuity at 2x/0.5x/1x, shared-slot isolation, inheritance/restore, wrap/end, Song anchors, preview exclusion and busy reads. 67 focused Flutter checks pass, including whole-take 0.5x/2x layout, padding/repeats and linked pitch isolation. Full iOS/Android engine rebuilds complete; signed iPhone build installed in place, with all pre-existing audio preserved. Latest launch blocked by locked device; device listening pending. Pitch intentionally changes speed and duration. |
| Mute/solo | Layer/column flags gate individual running Sampler voices with a 5 ms gain ramp. Muted voices retain playback position; unmute resumes in place. Muted notes remain scheduled; shared samples in other columns stay independent. | Real-engine host tests check isolation, muted starts, exact ramps, reversal and resume. Device listening confirmation is not recorded. |
| Volume/distortion | GAIN buttons retired. Layer and master VOL default to 100% and reach 200%; VOL is immediately before DIST in both menus but remains after distortion in the audio path. DIST 0–50% adds smooth saturation; 50–100% adds progressive hard clipping for extreme fuzz at maximum. Legacy gain values stay in project data for rollback but do not affect audio. | Real-engine host rendering checks neutral output, extreme fuzz on normal/quiet inputs, identical layer/master processing and output attenuation. Signed release installed in place and launched on iPhone 14 with all 273 Documents files preserved. User listening for the stronger voicing remains pending. Values above 100% can clip the final mix. |
| Foreground output | Wait for lifecycle mic shutdown, reactivate the iOS session and restart miniaudio output. Play retries recovery. Avoid starting miniaudio while the mic engine owns rendering. | Native recovery test and signed iOS build passed. The reported background → return → Play failure has a code fix; a specific user confirmation of this sequence is not recorded. |
| Local mic assets after updates | Resolve old absolute paths inside the current Documents tree, including root mic WAVs; rebase continuous source paths on import/export too. | Six filesystem tests passed. After installation, all 169 root mic WAV/source files matched pre-update checksums; existing project sources were retained. User confirmed the recovered project plays and survives closing/reopening without a missing-samples warning. |
| Layer/master delay | Six independent tempo-synced wet delay buses: five layer sends and one master dry-mix send. Each has the same compact TIME/FDBK/AMT editor. Layer settings follow the section; master settings follow the project. Snapshot import/export and native undo state include both. | Focused UI test and iOS/Android release builds pass. Both signed device updates installed and launched. iPhone Documents are checksum-identical; Android private files could not be read back with ADB. Audible routing, section-change tails and callback timing still need device checks. See [delay implementation plan](features/sunvox_integration/LAYER_MASTER_DELAY_PLAN.md). |

### Recording recovery outcome

The apparent loss after iPhone app updates was caused by stale iOS Data-container
paths. The audio files still existed. Checking only pattern IDs had missed that
failure and is insufficient for future updates.

All seven existing pattern entries were retained. A separate eighth project,
**Recovered mic recordings**, preserves an earlier mic arrangement from the
pre-update backup while keeping the newer original project. The user confirmed
that recovered recordings appear, play, and survive app closure/reopen without a
missing-samples warning. Do not remove that recovery copy during unrelated work.

Session recovery artifacts are under `/private/tmp/hp-mic-path-recovery.2vTl1l/`
on the development Mac (backups, recovered state and before/after checksum data).
Temporary files are diagnostic aids, not the app's persistent storage or a
permanent backup strategy. A new chat can inspect them if they still exist.

## Known unfinished work

The [section navigation review](features/section_navigation_stability.md#open-findings--deferred-by-user-november-13)
records three findings explicitly deferred by the user on **2026-11-13**:

- **NAV-1, high, confirmed:** a structural restore before a selected section's
  pending seek is rendered can leave a stale wrapper target, silence playback
  and keep source reads busy. No data loss observed. Reproduction and follow-up
  coverage are documented; no fix is implemented.
- **NAV-2, medium, test gap:** the concurrent stress check re-seeks before its
  final audio comparison and uses references from the same implementation. It
  can miss a bad original handoff; this is not another confirmed runtime bug.
- **NAV-3, medium investigation priority, unmeasured risk:** repeated section
  configuration holds render exclusion; weak-phone deadline/lock measurements
  with many loaded mic slots are still needed. No dropout rate is established.

The [microphone handoff](features/microphone_recording_status.md) owns detailed
contracts and the explicitly deferred bugs:

- **MIC-1, high, both platforms:** overwrite coverage reads sample pitch outside
  native ownership. UI edit gating does not remove the C++ data race. Fixing it
  was deferred; it has not been silently resolved by the UI/path work.
- **MIC-2, medium, Android:** cancellation after writing an output WAV can leave
  an unreferenced file. Some write-failure cleanup also needs coverage. Deferred.
- Finish the full cross-platform matrix for cross-section mic continuity,
  missing/excess Song parts, structural edits, undo/redo, resource failures and
  long processing/cancellation. Focused tests do not prove callback deadlines or
  all legacy scalar-state ownership paths.
- Wired routing has build/test coverage as described above; physical accessory
  validation remains pending. Bluetooth and dedicated street-noise removal remain
  unsupported. Long neural processing on Redmi can take minutes.
- Older app-wide documentation needs gradual reconciliation with the offline
  app. Start at the new overview rather than treating all historical plans as
  current product requirements.
- Features such as library/media/video export and tutorials were mapped from
  current source for this handoff, not freshly exercised end to end in this chat.

### Offline render follow-ups

Offline WAV and MP3 now keep up to two seconds after SunVox's exact Song end
frame, with a smooth fade over the last 500 ms of that window. The export trims
trailing audio below −80 dBFS, preserving gaps between echoes and silence
inside the arrangement. With a silent tail, the WAV ends at the Song boundary.
Share regenerates MP3s from the earlier renderer when requested again.

- [ ] Measure and address live output clipping. The reviewed arrangement reached
  +6.6 dBTP at the engine output in both the pre-render and current builds. Check
  the on-device playback routes and preserve the project's intentional distortion.
- [ ] Write LAME delay and padding metadata and verify decoded MP3 alignment. The
  reviewed export decoded about 23 ms late relative to its WAV.
- [ ] Move render scratch files into the app cache and reclaim abandoned work
  folders after an interrupted render. Only the selected format goes into Takes.
- [ ] Reclaim rendered audio when its last Take or Library reference is removed.
  Verify that deleting a Take retains audio still in use.

## Build, installation and data rules

- Check `app/pubspec.yaml`, native headers and the actual platform configuration
  before changing versions, layouts, bundle identifiers or ABI assumptions.
- Native/FFI changes require matching symbols and struct layouts in the app
  binary. A source edit alone is not an installed fix.
- Changes inside vendored SunVox require its `AGENTS.md` and `MODIFICATIONS.md`,
  plus explicit engine rebuilds; ordinary Flutter builds consume existing engine
  binaries. Current Android app ABIs are arm64-v8a and x86_64.
- iPhone update used `flutter build ios --release --no-pub`, followed by
  `xcrun devicectl device install app --device <device-id> <Runner.app>`.
  Keep the configured app identity. **Do not use `flutter install`, uninstall the
  app, or enable `CLEAR_STORAGE` on the user's device.** A previous Flutter
  install workflow removed local data.
- Back up Documents before device updates or recovery edits. Verify the project
  states **and audio/source files**, including path resolution after container
  relocation. Use an in-place Android update (`adb install -r`) with the matching
  package/signature. See the [build guide](features/microphone_self_build.md).
- For app-data transfers, never use `--remove-existing-content true`. A file
  destination must include its complete filename. Prefer the existing AFC
  app-container file service for manual writes and verify directory ownership.
  See the [November 14 recovery safeguards](features/iphone_data_recovery_2026-11-14.md).
- Keep current project edits when restoring an older arrangement: prefer a named
  recovery copy over replacing a newer state. Cancel/drain mic and pending undo
  work before replacing engine/project resources.

## New-chat starter

Read `app/docs/README.md`, `app/docs/current_status.md`, and
`app/docs/native_state_sync_pattern.md`. Then read the linked document for the
requested feature and inspect its live code and current git diff. For microphone
work, also read `app/docs/features/microphone_recording_status.md`; for vendored
engine changes read `app/native/sunvox_lib/AGENTS.md` and `MODIFICATIONS.md`.
