# Code Simplification Plan

Move HypnoPitch's sequencer and sample voices into one native renderer. Keep the
existing SunVox effects behind an adapter that accepts audio buffers and timed
controls. The migration is worthwhile if it retires the tracker pattern mirror,
the cloned Sampler lifecycle, and the HypnoPitch callbacks inside the tracker.

## Why change the playback boundary

HypnoPitch owns the project table, but SunVox runs a second representation of
its sections, cells, and repeats. Undo prepares a table restore, reconstitutes
tracker patterns, and stages sampler resources before committing. The wrapper
precreates 606 Sampler modules across five layers and dry preview, and loads each
occupied sample slot into six modules. These are separate systems to maintain
whenever playback behavior changes.
[Pattern synchronization](../native/sunvox_wrapper.mm#L1453) ·
[Sampler setup](../native/sunvox_wrapper.mm#L917) ·
[Undo restore](../native/undo_redo.mm#L110)

In the recorded section 1 → 2 glitch, the tracker started the new section while
the poller was still using the previous mix. The fix schedules the new mixer
settings at the first frame of section 2. Use the fixed renderer as the baseline
for the migration.
[Current status](current_status.md)

## Renderer design

- **Transport.** One audio frame clock drives Song and Loop, section repeats,
  and microphone markers. The callback applies the destination mixer and starts
  the first row at the same frame, even inside a device buffer. UI polling reads
  the rendered position. A seek changes the musical position on that clock.
- **Voices and assets.** Decode each unique audio asset once. Voices hold their
  own source position, loop bounds, pitch, gain, and pan and share the decoded
  data across layers and preview. Size the voice pool for the supported project
  limits and overlapping releases. Use asset ownership separate from logical
  slot numbers so Undo can prepare audio without borrowing a project slot.
- **Effects.** Feed the five stereo layer buses into the existing EQ, drive,
  reverb, and delay graph. Keep its state alive across sections so existing wet
  returns can decay. Match the shipped routing and controller behavior during
  the migration. A macOS probe fed two independent stereo inputs to the internal
  graph. A gain change landed at the requested frame with 64-, 257-, and
  480-frame buffers, and the delay and reverb tails matched the steady reference.
- **State and capture.** Prepare immutable playback revisions and decoded assets
  off the callback. Publish coherent revisions through a bounded handoff and
  reclaim resources off the audio thread after playback releases them. Route mic
  loop, repeat, and section markers from the same scheduler. Use the existing
  iOS and Android device paths and keep saved projects loadable as-is.
  [Native state synchronization](native_state_sync_pattern.md)

## Migration stages

1. **Capture the baseline.** Reproduce automatic Song handoff with the affected
   project and add a deterministic fixture with a mixer change and an outgoing
   tail. Capture PCM and frame positions for section entries, first notes, repeats,
   and mic markers. Include existing projects with sample offsets, non-root
   pitch, mic Sub-tracks, and preview. Record callback timing and sample memory
   on representative iOS and Android devices.
2. **Prove one complete playback path.** In a host test harness, render the same
   Song through shared sample buffers, a transport and voice pool, and the SunVox
   effects adapter. Compare audio and frame positions at several callback sizes.
   Verify the incoming mix, ongoing voices, mic source offsets, and wet tails.
   This is the first point to assess how much of the wrapper the design removes.
3. **Exercise live playback and restore.** Run the replacement through the
   existing native entry points in development builds. Cover manual and automatic
   section changes, resize and reorder, an outstanding seek during Undo, mic
   capture publication, slot replacement while a voice is active, and Stop/Start.
   Compare saved-project playback and full-mix recordings. Measure deadline
   misses, worst callback times, and peak audio memory on iOS and a lower-powered
   supported Android device while editing and recording.
   [Section navigation cases](features/section_navigation_stability.md)
4. **Replace the old path.** After the acceptance checks pass, remove the tracker
   pattern build and restore code, sampler-group load and remap code, and
   HypnoPitch-specific tracker and Sampler hooks. Retire the temporary backend
   switch. Document the effects adapter and the resulting render and publication
   contracts. [Current SunVox changes](../native/sunvox_lib/MODIFICATIONS.md)

## Acceptance criteria

- **Playback parity.** The affected transition puts the mixer change and first
  note on the same frame at every tested buffer size. Compare existing project
  renders for onset, pitch, level, stereo balance, loop length, and tails.
  Investigate audible differences and verify mic capture alignment and project
  round trips on both platforms.
- **Real-time performance.** Long Song runs, rapid edits, and recording meet
  device callback deadlines with comparable or better headroom than the baseline.
  Measure peak audio memory and verify that layers and preview share one decoded
  copy of an asset.
- **Code removed.** Review the complete deletion and replacement diff, including
  vendor patches and Undo and mic publication. Confirm that live edits use one
  playback revision and the three old systems can be retired together. If the
  prototype still needs any of those systems, keep the current renderer and
  reconsider the design before production integration.
