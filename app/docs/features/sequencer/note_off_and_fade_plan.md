# Note Off and Fade cells — implementation plan

Status on 2026-12-08: implemented in the working tree. The implementation
uses the A1 picker footer and a one-step fade. Native storage uses reserved
cell tags in the existing payload field so the Dart/native layout stays
compatible. Snapshot v4 stores the explicit cell type and fade duration.
The native row hook reads commands from the canonical table. The Sampler
uses a per-voice gain ramp for both commands.

The remainder of this document records the original plan and acceptance
criteria. See the current results at the end.

Follow-up review: [fork modifications](../../../native/sunvox_lib/MODIFICATIONS.md),
the native state contract, section navigation, the microphone handoff and the
existing per-cell effects plan. The older effects plan describes compatible
playback behavior. The current Sampler routing already supports voice isolation
for this feature.

## Intended behavior and design

Add two choices to the sample picker so a grid position can contain a sample,
Note Off, Fade, or nothing. Commands occupy a real cell and affect audio already
playing in that column. They do not allocate a sample-bank slot.

Use **Option A — Lighter, Borderless Refinements** in
[`design/note off Fade.zip`](../../../../design/note%20off%20Fade.zip), whose
`code.html` contains A1–A4 footer variations. Use A1's seamless split strip as
the initial layout within A: two equal-width actions, a quiet horizontal and
central divider, and the same surface as the picker. This A1 detail is a planning
assumption; the user's selected design family is A.

| Cell | Grid label | Playback behavior |
| --- | --- | --- |
| Sample | Existing sample presentation | Existing trigger, volume, pitch, pan and offset behavior. |
| Note Off | `===` | Stop the column's held voice(s) at this row, with the existing short anti-click smoothing. |
| Fade | `~~~` | Start fading the column's held voice(s) from their current level to silence, then release them. |
| Empty | Existing empty presentation | Do nothing; allow a preceding sample to continue. |

Proposed first-release Fade duration: **one grid step (a sixteenth note)**,
following tempo. At 120 BPM that is 125 ms. This is a proposed default, not a
duration specified by the design or user. Store `fade_steps` with default 1 so
later duration editing does not require another format change. Do not add an
unrequested duration panel in the first UI pass.

Behavior contracts:

- An idle column makes either command a harmless no-op. A command must never
  trigger/restart a sample or act on another column, layer, or live preview.
- A subsequent sample starts at its own normal level and cancels the old
  column fade; silence must not leak into that new note. A second Fade restarts
  from the current audible level. Note Off ends any active fade immediately.
- Include held voices originating before a loop wrap or in the previous Song
  section. Do not limit targeting to the current pattern's local track state.
- Stop/start, manual seek, project replacement, voice retirement and Undo restore
  must clear or reconcile transient fade ownership. Do not serialize a running
  envelope or resurrect a stopped voice after an edit.
- Treat commands as occupied cells for selection, copy/paste, drag, deletion,
  resizing, duplicate sections, previews and export. They have no sample controls
  or audio preview. Muting must not prevent scheduled commands from retiring a
  hidden voice that could otherwise return on unmute.
- Delay/reverb tails already in the effect buses continue naturally. These
  commands control source voices, not an entire shared bus or the master output.
- Mic recordings use the same column scope. Placing a command on a continuation
  row preserves the recording anchor and asset. Replacing the actual anchor
  replaces that cell; inserting a command must not invoke the ordinary sample
  placement rule that clears an entire Sub-tracks lane.

## What the bundled SunVox already provides

The repository contains **SunVox 2.1.2b**, declared in
`app/native/sunvox_lib/lib_sunvox/sunvox_engine.h`. Verify this fork, not just the
current upstream manual or old app effect proposals.

| Building block | Evidence in the bundled source | Use and limitation |
| --- | --- | --- |
| `NOTECMD_NOTE_OFF = 128` | `sunvox_lib/headers/sunvox.h`; `sunvox_engine_audio_callback.cpp`, `case NOTECMD_NOTE_OFF` | Releases the held note on the specified pattern track. It is not an unconditional hard cut; Sampler envelopes can leave a tail. |
| Pattern events | `sv_set_pattern_event(..., nn, vv, mm, ccee, xxyy)` | Commands can live on the sequencer timeline without a sample/module reference. Encode effect `0A` as `ccee = 0x000A`, not `0x0A00`. |
| `0A` velocity slide | `sunvox_engine_audio_callback.cpp`, `case 0xA` and `sunvox_handle_track_effects` | Decreases one voice's velocity each tracker tick using the low byte of `ctl_val`; it is additive, tick-based and reset each row. One isolated `0A` cell does not mean a persistent arbitrary-duration fade. |
| Per-voice velocity and release | Sampler `PS_CMD_SET_VELOCITY`, `PS_CMD_NOTE_OFF` | Existing voice-ID targeting and volume interpolation can do the audio work. No module-wide volume changes or second audio engine are needed. |
| Anti-click release | Sampler `release_sampler_channel`; existing deletion observer and `preview_stop_internal` | The app already uses zero velocity followed by note-off for a prompt, smoothed stop. Reuse this behavior at the command's exact timeline offset. |

Example ordinary SunVox events (illustrative, not the whole app implementation):

```cpp
// Release the previous note on this pattern track.
sv_set_pattern_event(slot, pattern, track, line,
                     NOTECMD_NOTE_OFF, 0, 0, 0, 0);
// Slide the held note down by 0x20 internal velocity units per tick on this row.
sv_set_pattern_event(slot, pattern, track, line, 0, 0, 0, 0x000A, 0x0020);
```

The newer upstream Sampler Attack/Release controllers were introduced after
this fork. Do not assume those controllers exist here, copy controller numbers
from older app planning docs, or upgrade the library just for this feature.
Changing a shared Sampler's release or volume would also affect other columns
using that sample.

Official references checked:

- [SunVox library API](https://warmplace.ru/soft/sunvox/sunvox_lib.php): note
  commands, event fields and `sv_set_pattern_event`.
- [SunVox manual](https://www.warmplace.ru/soft/sunvox/manual.php): effect `0A`,
  ticks per line, Sampler and independent pattern states.
- [SunVox 2.1.4 changes](https://www.warmplace.ru/?n=177): introduction of
  Sampler Attack/Release controllers.

**Conclusion:** reuse SunVox's existing voice release, velocity and smoothing.
The app still needs cell modeling and command scheduling. A small fork-side
integration may be necessary for exact fade timing and cross-pattern ownership;
“SunVox supports note-off” does not by itself solve those app contracts.

## Current integration gaps

1. Native `Cell` only has `sample_slot` and sample/mic settings. Native setters
   reject slots below -1; numerous Dart/native paths treat negative slots as
   empty. Using -2/-3 as pseudo-samples would silently lose commands in import,
   prepared restores, or drawing.
2. Pattern generation is duplicated in `sunvox_wrapper_sync_cell`,
   `sunvox_wrapper_sync_section`, and the prepared `MicPatternEvent` builder
   used for recording/restore/resize. All must encode the same cell kinds.
3. `hypnopitch_cell_should_trigger` rejects cells with no loaded sample, and
   it gates all row commands, not only note-ons. Command cells need their own
   accepted path before sample-bank and repeat-only trigger checks.
4. The app enables supertracks and sets `SV_PATTERN_FLAG_NO_NOTES_OFF` to
   retain held tracks across loop wraps. SunVox assigns supertrack state by
   `(pattern_y + 16) / 32` and the wrapper uses the zero-based section index
   for `pattern_y`. Most adjacent sections share state. Test both shared state
   and transitions such as 15 → 16 and 47 → 48 before deciding where stock
   note-off and `0A` suffice. Use the tracked origin pattern and row for
   ownership. A released one-shot can outlive its held-track bit. Include it
   in the audio prototype and distinguish its dry signal from the effect return.
5. The render observer updates `cur_vel` when the host's resolved base volume
   changes. It caches the last host value, so it does **not** overwrite a slide
   every callback. A user volume change during a fade can still overwrite the
   slide unless base volume and fade attenuation are composed explicitly.
6. Schema v3 import skips negative `sample_slot` cells. `CellData.isEmpty`,
   grid hit-testing, clipboard data, resource scans, snapshot validation, and
   visual exports need kind-aware behavior.
7. Loop Overdub bakes the existing column into a WAV using a separate
   decoder/resampler in `mic_recording_overdub.h` on both platforms. Apply
   both commands to that backing mix with the same row timing as live playback
   so the new take preserves stops and fades.

## Implementation sequence

### 1. Prove the engine path before wiring UI

Add a focused offline-render harness using the current fork and production
wrapper hooks, following `app/tool_tests/run_mic_song_playback_test.py`. Compare
Note Off, `0A`, and zero-velocity-plus-note-off against a sustained sine fixture.
Exercise two columns sharing one Sampler, a loop wrap, Song boundaries with
shared and distinct supertrack state, and a previously released one-shot.
Use the released-tail case from `section_navigation_stress_test.cpp` as a
reference fixture.

Determine tick-zero ordering, row resets, actual release tails, smoothing, and
whether the preceding pattern's voice remains reachable. This is the gate for
choosing the smallest bridge; a same-pattern demo alone is insufficient.

### 2. Add explicit cell kinds and native commands

In `app/native/table.h` and `table.mm`, add fixed-width fields:

```text
CellType: empty=0, sample=1, noteOff=2, fade=3
Cell.type: int32
Cell.fade_steps: int32 (1 for a new Fade; otherwise 0)
```

Keep `sample_slot = -1` for empty/command cells and require a valid loaded slot
only for sample cells. Add shared `is_empty`, `has_sample`, `is_command`
predicates and a validated command setter such as
`table_set_cell_command(step, col, type, fade_steps, undo_record)`.

Initialize all fields consistently. Sample placement clears command metadata;
command placement clears sample/mic metadata; clear-cell creates an empty cell.
Preserve commands through row/section movement, bulk updates, doubling/halving,
prepared restore and native Undo snapshots. Audit occupancy separately from
sample-resource references so commands neither disappear nor reserve slots.

Mirror the exact layout in `app/lib/ffi/table_bindings.dart`; update `CellData`
construction, equality/hash, getters, row buffers, state projection/notifiers,
clipboard, and command bindings in the same change. Every target must rebuild
its app/native bridge after this ABI change.

### 3. Compile cells and schedule column commands

Introduce one shared cell-to-event encoder for ordinary sync and prepared
pattern events, parameterized by section/layer and any staged resource mapping.
Keep existing sample pitch/pan/offset behavior. Never borrow another visible
column to store a command's timing or overwrite its event.

Dispatch commands at the existing render-owned row boundary and its exact frame
offset. Resolve only voices owned by that logical column, including retained
preceding pattern states, using their real `(state, track)` voice IDs. Avoid
the virtual preview track and module-wide `ALL_NOTES_OFF`, clean, mute, volume,
or release edits.

- **Note Off:** reuse zero-velocity smoothing plus per-voice note-off, retire
  matching track status, and cancel associated fade state. Plain `128` remains
  the release primitive; the velocity step gives the proposed prompt-stop
  behavior even with an instrument release envelope.
- **Fade:** prefer `0A` where the render proof establishes the required timing
  and ownership. Do not equate a fixed rate with a fixed duration at all initial
  levels. If stock row resets/timing cannot meet the contract, add a bounded
  per-voice fade record in the existing engine state, drive the existing
  velocity primitive at engine timing, and release exactly at its end. Preserve
  this record across a pattern/row boundary without writing extra user cells.
  Compare with a dedicated per-frame gain ramp in the Sampler if the tick
  increments cannot deliver the intended smoothness or endpoint. The fork's
  5 ms per-voice mute/solo ramp is a reference for how to apply that gain.
  Keep mute/solo gain and cell fade gain independent.
- Keep base cell/sample volume distinct from fade progress so live volume and
  pitch edits cannot restore full volume. New note-ons reset attenuation; a
  deleted/replaced origin is retired through the existing sustain checks.
- Reconcile mic Sub-tracks active-slot/started/restart bookkeeping when a
  command ends a take's voice. A later valid anchor must be able to trigger;
  commands must not corrupt capture/overwrite suppression or saved take assets.

Do not schedule these events through Dart timers, a sleeping worker, or the
master transport stop-fade. Follow `app/docs/native_state_sync_pattern.md`:
native control ownership for edits, short render exclusion for publication,
and no allocation, file IO or blocking control locks on the audio callback.

If the spike requires vendored changes, update
`app/native/sunvox_lib/MODIFICATIONS.md` with behavior, affected APIs, ownership,
rebuild requirements and actual checks, as required by its `AGENTS.md`.
Flutter links prebuilt SunVox libraries. Rebuild the host test archive,
iOS device and simulator archives as applicable, and Android arm64-v8a and
x86_64 libraries before validating the apps against engine changes.

### 4. Persist commands and migrate old projects

Advance snapshots to schema v4. Store explicit `type` for cells and
`fade_steps` for Fade; preserve existing sample fields and separate assets.
Import v1–v3 with the existing slot rule: -1 is empty and a valid nonnegative
slot is a sample. Infer legacy kinds only while migrating old snapshots.

Validate new kinds/durations before the importer clears the current project.
Reject unknown kinds or malformed command/sample combinations clearly. Update
snapshot validation, latest-state/checkpoint loading, archive import/export,
sample identity/missing-file recovery, and resource-reference scans. Commands
must not cause unloaded-sample errors or require any audio file.

Native Undo captures the enlarged table, but prepared event regeneration and
resource preparation must also understand commands. One multi-cell placement
is one Undo operation. Transient fade progress remains runtime-only.

### 5. Implement design A in the active picker and grid

In `sample_selection_widget.dart`, pin the A footer below the scrollable browser:
`=== Note Off` and `~~~ Fade`. Keep it accessible in nested folders, empty lists
and loading/error views; commands do not depend on sample-manifest availability.
Use theme equivalents of A's neutral charcoal surface, muted symbols and thin
dividers. Preserve touch targets and narrow-screen layout.

For a cell target, stop any audition, apply the command directly through the
native-backed table state, then close the picker. Use the existing multi-cell
selection batch when applicable. Hide these actions when editing a bank slot,
because commands cannot be bank entries. Do not require a free sample slot.

Draw `===` and `~~~` as neutral, distinct occupied cells in
`sound_grid_widget.dart`. Preserve selection/playhead feedback. A command on
a mic continuation row owns its hit target instead of redirecting to the
recording anchor. Wire replace/delete/drag/copy/paste and disable sample-only
settings/audition for commands. Update project/pattern thumbnails and visual
exports so the same commands remain recognizable outside the editor.

## Acceptance checks

| Area | Required evidence |
| --- | --- |
| Timing and audio | Render at several callback sizes and BPMs. Note Off is aligned to its row; Fade decreases from the existing level, reaches zero at the intended end, and releases. Verify quiet/full-volume voices and tick-zero behavior. |
| Isolation | Two columns using the same sample: the unaffected column matches a reference render. Other layers, previews and existing effect tails survive. |
| Transport | Commands before/after loop wrap and in the first/last row of Song sections reach held prior voices, including across a supertrack boundary. Repeats, new triggers, seek, stop/start and project switch leave no stale fade. |
| Live edits and mic | Editing source volume/pitch, deleting/replacing cells, and Undo during fade cause no volume resurrection. Sub-tracks anchors remain valid and later triggers resume correctly. The Overdub backing mix respects both commands. |
| Editing and resources | Single/batch insert, replacement, delete, copy/paste/drag, section copy/resize and Undo/Redo preserve kinds. A full bank still permits commands and does not attempt asset loading. |
| Persistence | Reopen/round-trip v4 through latest state, checkpoints and archives; load v1–v3 unchanged; reject invalid v4 before destructive import. Commands survive prepared restore. |
| UI and builds | A footer works in all picker states and narrow layouts, hides for bank targets, and renders command cells/previews correctly. Focused Flutter/native checks and iOS/Android rebuilds pass. Listen on a device for clicks and fade quality. |

The full host section navigation stress suite and the focused AddressSanitizer
render check passed. The command regression verified same-Sampler isolation,
one-step timing, retrigger, and a Song supertrack transition at three tempos
and three buffer sizes. Scoped Dart analysis reported no errors or warnings.
The iOS device and Android SunVox libraries were rebuilt and linked from the
app's expected paths. Flutter widget tests could not start because this session
could not bind a loopback socket. Xcode rejected the workspace during archive
for build 42, and this session could not resolve App Store Connect. Build 42
has not been uploaded or heard on a device.
