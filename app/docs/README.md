# HypnoPitch: app architecture and documentation entry point

Reviewed against the working tree on **2026-11-10**. Start here for app-wide work.
Read [current status](current_status.md) next for recent changes, verification and
open issues. This is an orientation map; native concurrency rules live in
[native state synchronization](native_state_sync_pattern.md).

## Current product

HypnoPitch is an offline music sequencer for iOS and Android, built with Flutter
and a native audio engine. The current entry point opens Projects; pattern and
library data are local. The repository contains older Rehorsed/thread/server
material, but those documents do not describe the active application startup.
The current app version in `app/pubspec.yaml` is **1.1.7+35**.

The main implemented feature areas are:

- **Projects/patterns:** create and open patterns, project previews, local latest
  state, checkpoints and switching between projects.
- **Sequencing:** sections, A–E layers, sample cells, Loop/Song transport,
  configurable section length/repeats, selection, copy/paste/delete and undo/redo.
  Native capacity is 2,048 total rows, 20 columns, 64 sections and five layers
  with up to four columns each. A row is a sixteenth-note step.
- **Samples:** bundled samples, local/custom imports, preview, sample/cell volume,
  pitch, pan and offsets. The bank has 100 user slots plus one preview slot.
- **Mixing:** layer/column mute and solo; layer/master volume, EQ, reverb and
  distortion controls. Audio processing is native.
- **Mic recording:** built-in/wired microphone capture and selectable wired output
  (wired hardware validation pending; Bluetooth unsupported), local voice processing,
  Overwrite/Overdub/Sub-tracks, persistent vertical waveform lanes and selection.
  Song capture uses Sub-tracks. See the separate current mic handoff below.
- **Full-mix recording and sharing:** sequencer-output WAV recording, MP3
  conversion, local library/checkpoints, project archives and audio/video export.
  Full-mix recording and mic-to-column capture have different owners/lifecycles.
- **Supporting UI:** onboarding/tutorial state, project/sample/library settings
  and export/media pickers. Treat availability and behavior on each platform as
  something to confirm in its current implementation, not a blanket QA claim.

## Architecture

```text
main.dart / Provider
  ├── Projects, Library, settings and export screens
  └── SequencerScreenV2 + sequencer widgets
        ├── Flutter edit/selection/recording state
        └── TableState / PlaybackState / SampleBankState
              ↓ FFI commands         ↑ accepted native state copies
        Native table / sample bank / transport / undo
              ↓ prepared playback events and audio resources
        SunVox wrapper → modified SunVox engine
              ↓
        Hardware renderer (miniaudio, or the iOS MIC AVAudioEngine)

Local persistence:
  project index + latest-state envelopes + checkpoints + audio assets
  ↔ snapshot import/export and sample-reference/path resolution
```

### State and audio ownership

`main.dart` supplies shared table, playback and sample-bank providers above the
sequencer. There is one active native arrangement in memory; multiple projects
are not independent live engine instances. `SequencerScreenV2` adds the active
screen's editing, microphone, history and save coordination.

Native table/sample state is authoritative for the arrangement and audio
resources. SunVox patterns/events are its playback representation. Flutter sends
commands through `app/lib/ffi`, and native results are projected through polling
and notifiers. Selection, colors and panel state also have Flutter-owned parts;
not every UI preference is a native field.

**Read the synchronization contract before editing native state or FFI:**

- A version counter does not provide ownership or make unsynchronized C++ reads
  safe. Native control edits use the shared recursive ownership mutex.
- Table/bank UI pointers refer to Dart-owned accepted read buffers, not editable
  canonical native arrays. Respect their lifetime and export consistency rules.
- Render hooks use SunVox exclusion; the audio callback must not wait on file IO,
  model inference or a blocking control mutex. Prepare resources off the callback
  and publish accepted edits under the documented bounded locking contract.
- Undo/redo restores native state and audio resources. A saved path or sample-slot
  number by itself is not enough to establish that a resource can be restored.

Normal output uses miniaudio with SunVox. On iOS, prepared microphone mode hands
hardware rendering to AVAudioEngine; it must be the sole renderer during that
handoff. Android mic capture uses its native duplex route. Background/navigation
mic shutdown, foreground output recovery and transport commands must respect the
same device owner.

### Persistence and project identity

`Documents/patterns.json` is the project index. Latest working states live under
`Documents/cache/latest_states/<pattern-id>.json`; checkpoints and library data
have their own stores. Latest state is the normal reopen source. Explicit
snapshot inputs also exist; check the bootstrap implementation before changing
fallback behavior.

Snapshot JSON currently uses schema version 3 with `source.table`,
`source.playback` and `source.sample_bank`. Its import/export is Flutter-side;
this serialized format is distinct from native undo snapshots and native structs.
Read the actual importer/exporter rather than copying older JSON examples.

Project switching flushes the outgoing loaded project before shared state is
reused. Save eligibility is tied to the screen's loaded pattern ID as well as the
active pattern ID. Preserve that coordination when modifying navigation or saves.

Audio assets are separate from JSON. Mic WAVs can be directly in Documents;
recordings, custom samples and other audio also use subdirectories. iOS updates
can relocate the Data container. `LocalAudioPath` rebases stored
Documents-relative paths before basename fallbacks. Both the playback WAV and a
Sub-tracks take's continuous source must remain resolvable. A valid project index
alone does not prove its audio survived or can reopen.

## Source map

Paths below are relative to the repository root.

| Area | Starting files/directories |
| --- | --- |
| Startup/providers/navigation | `app/lib/main.dart`, `app/lib/screens/main_navigation_screen.dart` |
| Projects and project identity | `app/lib/screens/projects_screen.dart`, `app/lib/state/patterns_state.dart`, `app/lib/services/local_pattern_service.dart` |
| Active sequencer orchestration | `app/lib/screens/sequencer_screen_v2.dart` |
| Sequencer visuals and controls | `app/lib/widgets/sequencer/v1/`, especially `sound_grid_widget.dart`, `sound_settings.dart`, `subtrack_column_fill.dart` |
| Recording waveform/take projection | `app/lib/state/sequencer/mic_lane_asset.dart`, `mic_lane_layout.dart`, `mic_take.dart` |
| Flutter sequencer models | `app/lib/state/sequencer/` (`table`, `playback`, `sample_bank`, `edit`, `mic_recording`, `undo_redo`) |
| Native interface and state | `app/lib/ffi/`, `app/native/table.*`, `sample_bank.*`, `playback_sunvox.mm`, `undo_redo.*` |
| Engine/render contracts | `app/native/sunvox_wrapper.*`, `app/native/sunvox_lib/MODIFICATIONS.md` |
| Mic capture/processing | `app/native/ios_mic_recording.mm`, `android_mic_recording.cpp`, `mic_*.h`, platform model workers |
| Persistence and paths | `app/lib/services/snapshot/`, `app/lib/services/cache/`, `app/lib/utils/local_audio_path.dart`, `sample_reference_resolver.dart` |
| Library/media/export | `app/lib/screens/library_screen.dart`, `app/lib/state/library*.dart`, `app/lib/services/export/`, `app/native/recording.*`, LAME wrappers |
| Build/platform integration | `app/pubspec.yaml`, `app/ios/Runner.xcodeproj/`, `app/android/`, `app/native/CMakeLists.txt` |
| Focused regression harnesses | `app/tool_tests/` (Flutter tests and separately compiled native harnesses) |

The active V2 screen still reuses widgets in the `sequencer/v1` folder. That folder
name does not establish that a widget is legacy or safe to replace wholesale.

## Reading order for a new chat

1. **This file:** product, architecture, source map and document precedence.
2. **[Current status](current_status.md):** latest work, evidence, open issues and
   installation/data safeguards.
3. **[Native state synchronization](native_state_sync_pattern.md):** required
   before native, playback, FFI, undo or cross-thread work.
4. **Task-specific detail:**
   - [Microphone current implementation/handoff](features/microphone_recording_status.md).
   - [Section navigation stability review and tests](features/section_navigation_stability.md).
   - [Code Simplification Plan](code_simplification_plan.md) for the proposed playback architecture.
   - [Offline auto-save](OFFLINE_AUTO_SAVE.md); confirm exact load/save behavior
     against `SequencerScreenV2` and the cache services.
   - [Data layout overview](features/sunvox_integration/data_architecture_overview.md)
     for the table/section/SunVox mapping; its old struct examples are incomplete.
   - [SunVox modifications](../native/sunvox_lib/MODIFICATIONS.md) for vendored
     behavior and explicit binary rebuild requirements.
   - [Build/model/install guide](features/microphone_self_build.md), plus the
     safe-update rules in current status.

## Historical documents

`main.md` describes early fixed-grid/miniaudio behavior. `features/project_loading.md`,
`features/patterns_draft_and_switching.md`, `features/snapshot.md` and the
thread/collaboration/server guides contain historical names, formats, paths or
loading policies. They can explain earlier choices, but should not override this
entry point, current status, the native synchronization contract or live code.
Plans and files named `FINAL_*` are not evidence that the present working tree has
passed release testing. For a discrepancy, inspect the relevant current code and
update the current document that owns that contract.
