# Layer and master delay: implementation plan

**Status:** first implementation in the working tree on 2026-11-12. Matching delay controls exist for each layer and master; there are no cell or sample delay settings. iOS and Android release builds and a focused compact-panel test pass. Signed iPhone 14 and Redmi Note 8 updates were installed and launched. All 436 iPhone Documents files are checksum-identical; Android's private project files could not be read back with ADB. Audible device behavior, callback timing, and tail behavior remain to be checked.

## 1. Product behavior and routing decision

Use **six persistent wet-only stereo delay buses**: one for each of the five layers, plus one for master. Each bus has its own time, feedback and amount. Layer settings belong to the selected section and layer; master settings belong to the project. The amount is an input send: setting it to zero stops feeding new audio while existing echoes decay. This gives master and layer the same controls and behavior without a master time edit changing every layer's delay.

```text
layer samplers → layer EQ → drive/distortion → layer VOL ┬→ master EQ (dry)
                                                      ├→ layer RVB send → shared Reverb → master EQ
                                                      ├→ layer DLY send → Delay[L] → master EQ
                                                      └→ master DLY send (summed dry layers)
                                                                → Master Delay → master EQ
master EQ → master drive/distortion → stop fade/output
```

**Place the delay taps at the same post-volume point as reverb, but keep their wet returns parallel in v1.** The master delay receives the summed **dry** layer signal before the shared effect returns, so it does not repeat the layer delays or reverb. A layer may use its own delay and the master delay simultaneously; the user will hear both repeat patterns. Delay before Reverb is a useful sound when echoes should also reverberate. Making the *entire* delay return pass through Reverb would make delay inaudible when reverb is off and would erase the independence of the two effect amounts. Making the *entire* reverb path pass through Delay would delay the direct reverb. Neither matches the current controls. A later, optional `delay return → reverb` send can produce reverberated echoes without forcing either effect through the other; add it only with a defined amount and tests. The v1 delay returns go directly to master EQ.

This is also how the reviewed Polyend Tracker CE graph is organized: sample voices feed separate pre-delay and pre-reverb mixers; the shared ShortDelay and Polyverb returns join the dry mix on separate mixer channels. There is no Delay → Polyverb connection in that graph. See [Polyend voice-to-mixer routing](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioEngine.cpp) and [shared effect/return routing](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/MixerAndFxs.cpp). This is a reference for routing, not a claim that Polyend's send levels, delay algorithm, or sound should be copied directly.

Musically, parallel sends give each hit a clear dry attack, distinct tempo-spaced echoes, and an independently adjustable ambient tail. Serial Delay → Reverb softens and blends each echo, which is useful for a wash but can obscure rhythmic repeats; serial Reverb → Delay repeats the entire reverb cloud and can get dense quickly. The most flexible later extension is a controlled send from the **wet delay return** into Reverb, while retaining the direct delay return. That creates reverberated echoes when wanted and leaves both effects independently usable.

Keep all six delays and the shared Reverb alive across section changes. A new section applies its layer delay settings, while previously produced echoes and reverb tails continue. Changing a section's delay time or feedback can reshape a ringing tail, so section transitions need an audible continuity test. As with current layer reverb, section-scoped settings are bus automation, not latched per-note settings. Do not clear the buses on an ordinary section switch.

## 2. Compact controls

Add an 80 px `DLY` tab to the existing horizontally scrollable master header (`VOL`, `DIST`, `BPM`, `EQ`, `RVB`, `DLY`) and layer header (`M/S`, `VOL`, `DIST`, `EQ`, microphone controls, `RVB`, `DLY`). Keep the header height, button width and spacing; do not add a second controls row. The tab selects **the same reusable Delay panel** in both locations.

| Location | Lower panel | Range/default |
| --- | --- | --- |
| Master `DLY` | Left/right arrows choose `TIME`, `FDBK`, or `AMT`; one wheel/slider edits the chosen value. Label the context `Master`. | Time: `1/16`, `1/8`, `1/8D`, `1/4`, `1/2`, default `1/8`; feedback: 0–75%, default 25%; amount: 0–100%, default 0%. |
| Layer `DLY` | **The same layout, labels, ranges and interaction.** Label the context with section and layer. | Same defaults and ranges, independently stored for this section/layer. |

`AMT` means input send at both locations. A master amount of zero disables new master echoes; it does not mute layer delay returns. Build one reusable panel widget with an injected settings value and edit callback, using the existing compact EQ control geometry. Show a compact selected-state indicator for `DLY` if existing tabs gain one, but do not increase tile width. Verify the tab and lower panel on the narrowest supported phone with large text scaling; horizontal scrolling already prevents header overflow, while the lower panel must fit without clipped arrows or values.

The initial synced time choices are deliberately few. Store a symbolic division, not a millisecond value, so BPM changes update each bus's echo interval. At the app UI minimum of 60 BPM, `1/2` is 2 seconds; native BPM accepts values below 60, so clamp or explicitly support those cases before sizing buffers. No free-running millisecond mode, stereo offset, ping-pong, or cell-level delay in v1.

## 3. Native graph and realtime contract

Create six Delay modules and six send Amplifiers in `sunvox_wrapper.mm`. Connect each layer's post-volume output to its layer send and the shared master send; the master send sums dry layer audio. Use each Delay's `Dry=0`, `Wet=256`; keep the existing direct layer path. Delay controllers in the bundled module are `Dry=0`, `Wet=1`, `Delay L=2`, `Delay R=3`, `Delay Unit=8`, `Delay Multiplier=9`, and `Feedback=10`. Verify those registrations again before wiring. Use matching left/right time in v1. Route each wet return to master EQ, as with Reverb. Ensure module handles reset on teardown/project replacement and the graph works under both miniaudio and the iOS microphone renderer handoff.

**Resolve Delay's render-time allocation before exposing live time/BPM changes.** `psynths_delay.cpp::handle_changes()` can call `smem_resize2()` from `PS_CMD_RENDER_REPLACE` when the requested interval exceeds the existing buffer. The implementation must reserve the maximum supported interval for **all six instances** off the audio callback and prove later controller changes do not grow it, or make a narrowly scoped engine change that guarantees this. Budget twelve channel buffers and measure memory and CPU at supported sample rates. Follow `app/native/sunvox_lib/AGENTS.md` and `MODIFICATIONS.md` if vendored source changes; rebuild/link the engine binaries explicitly.

Use one owner for control updates under the native ownership and SunVox render-exclusion rules in `native_state_sync_pattern.md`. Prepare time changes on the control side; publish bounded parameter updates without file IO or allocation in the callback. Specify what a live time change does to echoes already in the ring (a pitch/phase jump may be audible). For v1, snap to the new division at the next safe control update and test it audibly; if it clicks, add a bounded transition rather than a large UI-side ramp. Clamp feedback below unity to avoid runaway repeats. On a section switch, update only layer settings that changed; never reset a Delay or Reverb module merely because a section changed. BPM changes update the time of every active delay bus according to its own division.

The current stop-fade/output path silences all wet returns on ordinary Stop; this first implementation preserves that existing transport behavior. A project replacement clears the buses. Full-mix recording uses the final SunVox output and therefore includes the delay returns. Verify this on device and check any offline export path separately before promising post-stop tails.

## 4. State, persistence and undo

- Native `TableState`: add section/layer delay settings `{division, feedback, amount}`, default `{1/8, 25%, 0}`. Include them in section create/copy/reorder/delete, table read-buffer sizing/copying, native undo snapshots/restores, and dirty notifications. Keep canonical writes under native ownership. Expose setters/getters consistent with layer RVB/EQ; apply an edit immediately if its section is currently sounding.
- Master: keep the same `{division, feedback, amount}` fields in the authoritative native playback/master-effect state, with FFI setters/getters and Dart `PlaybackState` notifiers. Avoid introducing new borrowed native array pointers. Make master values restorable by the current master-effect undo path if that path covers master edits; if it does not, add the missing history contract rather than claiming undo support.
- Snapshot JSON: add optional `delay: {division, feedback01, amount01}` inside each `layer_fx[section][layer]` and optional `master_fx.delay` with the same fields. Missing fields mean delay off. Version the schema if the project format policy requires it, and update accepted-version import logic and defaults together. Preserve existing audio and state when importing older projects. Check checkpoints, latest states, archive export/import, and project switching.
- Dart/UI: add matching `PlaybackBindings`, `PlaybackState`, one reusable Delay panel in master/layer contexts, and save notifications. Ensure the UI reads accepted native values after undo, import and section selection rather than retaining a stale local slider cache. Keep FFI signatures and struct layouts synchronized with both platform binaries.

## 5. Implementation order and verification

1. **Graph and safety gate:** six wet-only delays and a two-second initial ring allocation are implemented; iOS/Android engine and app builds pass. Callback allocation measurement, impulse renders, independent routing, and memory measurements remain.
2. **Layer and master state:** native fields, FFI, section application, BPM conversion and undo snapshot coverage are implemented. Audible section-switch and live-edit checks remain.
3. **Compact UI and persistence:** `DLY` tabs share one panel; snapshot fields are optional with default-off migration. The 280 px panel test passes. Project reopen, section operations, undo/redo and archive round trips still need end-to-end checks.
4. **Audio regression:** render at 60/120/300 BPM and both platform sample rates; change BPM/time/feedback during a tail; test Stop, Loop/Song section changes, mute/solo, mic mode handoff, full-mix recording and export. Measure worst callback time, underruns, memory, and verify no allocation or blocking control mutex on the audio callback.

Use the existing focused native harnesses for deterministic impulse/tail and routing assertions, plus a device listening pass. The large uncommitted working tree must be preserved; inspect scoped diffs before editing and do not overwrite unrelated mic or recovery work.

## Source starting points

- Graph and section switch: `app/native/sunvox_wrapper.mm`, `app/native/playback_sunvox.mm`.
- State/history: `app/native/table.h`, `table.mm`, `playback.h`, `undo_redo.mm`.
- FFI and UI: `app/lib/ffi/playback_bindings.dart`, `app/lib/state/sequencer/playback.dart`, `app/lib/widgets/sequencer/v1/sound_settings.dart`, `layer_settings_widget.dart`.
- Persistence: `app/lib/services/snapshot/export.dart`, `import.dart`.
- Delay DSP: `app/native/sunvox_lib/lib_sunvox/psynth/psynths_delay.cpp`.
