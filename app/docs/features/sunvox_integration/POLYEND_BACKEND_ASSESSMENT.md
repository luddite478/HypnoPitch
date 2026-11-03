# Should HypnoPitch reuse Polyend code or replace SunVox?

**Recommendation: keep SunVox, fix the playback integration, and borrow selected architecture ideas. Evaluate narrowly scoped effect sources only when they add a specific missing capability. Do not start a full Polyend backend migration on the present evidence.**

Reviewed **2026-11-03**, using Polyend CE [`9b9a13b56fef94710e5c1d4bf1a321681080a6c8`](https://github.com/polyend/tracker-ce/tree/9b9a13b56fef94710e5c1d4bf1a321681080a6c8) and the HypnoPitch working tree based on `5c40952ef18e9b154927c037c9d1b0210579143c`. This decision is based on source inspection. No device audio reproduction, benchmark, firmware port or shipped-binary/source equivalence check was performed.

Supporting documents: [Polyend architecture](POLYEND_TRACKER_ARCHITECTURE.md) and [comparison with detailed local findings F1–F7](SUNVOX_VS_POLYEND_ARCHITECTURE.md).

For the subsequent agreed per-cell design, including empty destination cells preserving the outgoing voice and its settings, see [PER_CELL_EFFECTS_PLAN.md](PER_CELL_EFFECTS_PLAN.md).

## 1. Why a replacement is not the first intervention

The app's current source contains specific problems with thread ownership, section-boundary settings, repeat-position arithmetic, sample-offset event encoding and an end-of-sequence array index. These are mostly in HypnoPitch's wrapper and modified playback logic. They can be investigated without replacing sample playback, routing, device integration and persistence at the same time.

SunVox already provides the audio graph needed to put several effects after a sampler. The more difficult requirement is independent processing of overlapping notes that currently share a sampler. Polyend's fixed eight-voice sample engine and two FX slots per step do not automatically solve that requirement. Its sample-editor plugin system serves a different, offline workflow. [Current integration findings](SUNVOX_VS_POLYEND_ARCHITECTURE.md#4-concrete-findings-in-the-current-integration), [Polyend voices](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioEngine.h), [step representation](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.h).

The applicable grant is also important: firmware incorporation into commercial applications is prohibited under the published root license. Making music commercially is a separate permitted use. The editor SDK has an MIT exception, and third-party files require individual provenance checks. The proprietary synth/DSP archives cannot be used in a mobile product, even a noncommercial one, under their published hardware-only grant. Monetization plans were not provided; the technical recommendation holds either way. [Root license](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/LICENSE), [archive license](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/synth/lib/LICENSE-PROPRIETARY.txt).

## 2. Options and decision

Effort categories below are relative engineering judgments, not delivery estimates.

| Option | Expected benefit | Effort / principal risk | Decision |
| --- | --- | --- | --- |
| Repair current SunVox integration | Directly targets the observed defects while retaining app behavior. | Small-to-medium scope per defect; broader synchronization audit is necessary. | **Start here.** |
| Add explicit column/voice effect ownership over SunVox | Several live processors and predictable parameter scope. | Medium-to-large; voice allocation, tail policy, sample memory and automation design. | **Preferred next architecture step.** |
| Adapt MIT editor-effect sources | Specific offline sample tools, possibly reusable DSP after adaptation. | Small-to-medium per effect; rate handling, instance isolation and quality checks. | **Selective experiment.** |
| Evaluate independently licensed reverb DSP | Different reverb character or a better parameter-transition implementation. | Medium; algorithm integration and listening/CPU tests. | **Only after isolating the reverb processor as the problem.** |
| Keep SunVox DSP but move section scheduling into an app-owned scheduler | Reduces dependence on custom SunVox arrangement patches. | Large; correct sample-time scheduling and note identity must replace current sequencing. | **Fallback if the minimal fork remains difficult to maintain.** |
| Extract and port Polyend's sequencer/sample engine | A ready-made tracker model to adapt. | Very large; dependencies, licenses, voice limits and behavior migration. | **Not justified now.** |
| Replace everything with Polyend firmware/backend | Broad change to nearly every native audio concern. | Very large; no ready mobile integration, proprietary components, regression surface. | **Do not pursue under current conditions.** |

## 3. What is worth taking from Polyend

### Architecture ideas

These should become independently specified app behavior, rather than copying whole firmware subsystems:

- Prepare destination pattern/section data before a switch; commit a small state change at the musical boundary.
- Give each track/voice explicit parameter state and defined precedence among defaults, step overrides and live edits.
- Keep delay/reverb return processors alive across pattern changes; reset them only for an explicit reset policy.
- Attach generations to prepared work so a superseded sample load or transition cannot overwrite newer state.
- Separate foreground loading/editing from bounded audio-time work.

These ideas are visible in Polyend's [pattern buffers and swapping](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.cpp), [FX lifecycle](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioSequencer.cpp), [persistent mixer](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/MixerAndFxs.cpp), and [stream generations](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/VoiceStreamManager.cpp). The proposed mobile implementation still needs atomics/queues appropriate to its threads.

### Concrete source candidates

| Candidate | Useful application | Adaptation needed |
| --- | --- | --- |
| `editor-fx-sdk/effects/multimode_filter.c` | Offline filter/drive tool; possible live filter prototype. | Replace static global state with instances; validate automation and numerical behavior. It already consults host sample rate. |
| `editor-fx-sdk/effects/stereo_delay.c` | Offline delay with optional baked tail. | Replace fixed 44.1 kHz sizes/calculations, define 48 kHz behavior, isolate state. Live use additionally needs smooth parameter changes and bounded processing. |
| `editor-fx-sdk/effects/analog_kick_gen.c`, `chiptune_gen.c` | Generated sample assets. | Native compilation, app parameter mapping, reproducible generation and sample-cache integration. |
| `editor-fx-sdk/tracker_plugin.h` | Reference for parameter descriptors and an offline processor interface. | Prefer an app-owned ABI; the firmware binary format is not a mobile plugin format. |
| `core/libs/Audio/Polyverb/` | Reverb algorithm investigation. | Files retain MIT notices and identify adaptation; inspect each dependency/change before reuse. Replace ARM `ssat` assembly, hardware memory assumptions and rate constants. |

Sources: [filter](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/effects/multimode_filter.c), [delay](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/effects/stereo_delay.c), [SDK effects](https://github.com/polyend/tracker-ce/tree/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/effects), [SDK header](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/tracker_plugin.h), [Polyverb algorithm](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/libs/Audio/Polyverb/reverb.h), [ARM-dependent utility](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/libs/Audio/Polyverb/util.h).

Do not extend the SDK's MIT exception to `core/effector/` or its firmware loader simply because the files serve the same plugin system. For third-party DSP, an original upstream implementation with clear provenance may be a cleaner starting point. No Polyend implementation code was copied into the application by this review.

A different reverb can be hosted as a new SunVox module or as a separately fed native send processor. Processing only the final mixed output externally would lose the current per-layer send distinction; preserve separate send audio if that feature is required.

## 4. Recommended target architecture

```mermaid
flowchart TD
    UI[Flutter edits and transport intent] --> Prepare[Control side: validate and prepare revision]
    Prepare --> Queue[Bounded command handoff]
    Queue --> Audio[Audio owner: commit at scheduled boundary]
    Audio --> Seq[Section and note scheduling]
    Seq --> Voice[Explicit column / voice state]
    Voice --> Inserts[Insert chains]
    Inserts --> Dry[Dry mix]
    Inserts --> Sends[Persistent delay / reverb buses]
    Sends --> Out[Master and output]
    Dry --> Out
    Audio --> Snapshot[Consistent playback snapshot]
    Snapshot --> UI
```

This is a proposed design, not a description of the current implementation.

### One authority for playback

The audio owner should determine active section, loop iteration, note ownership and the exact commit time of a transition. UI polling should read snapshots; it should not perform audible transition work after observing a section change.

A prepared transition should identify the section and project revision, requested boundary, loop policy, destination settings and treatment of existing voices/tails. Commit it before emitting the destination's first note. Changes inside a render buffer must use the same frame offset as the sequencer boundary. Applying setters once before a large `sv_audio_callback()` call is not sufficient if a boundary falls inside that call.

Two viable implementation strategies exist:

- **Minimal fork:** keep SunVox sequencing and add a narrowly scoped command/boundary mechanism that applies a precomputed settings snapshot within its rendering timeline. The callback consumes fixed-size/preallocated data, not Flutter calls or table traversal.
- **Later scheduler separation:** let an app-owned audio scheduler own section transitions and feed correctly timed events to SunVox as a sound graph. This requires explicit handling of event IDs, command ordering and buffer subdivision; it is a separate project, not a quick workaround.

An external producer queue must be safe for its actual producers. Either serialize FFI/polling/worker requests before an SPSC queue, or use an appropriate bounded multi-producer design. Define queue-full and obsolete-generation behavior. Do not make the audio callback wait for a loader or free a graph still used by a retiring voice.

### Define effect scope and lifetime

| State | Proposed ownership | On a section change |
| --- | --- | --- |
| Sample asset and PCM | Sample cache; independent of section. | Remains available while any voice references it. |
| Note pitch, start offset, pan, envelope | Voice/column note state. | Existing voices follow an explicit continue/release/cut rule. |
| Filter/distortion insert state | Voice or column, according to product behavior. | Reuse only when the intended tail/control semantics allow it. |
| Reverb/delay tail | Persistent return bus. | Keep processing buffered energy. |
| New section send/level targets | Prepared section state. | Become effective at the boundary, with defined smoothing. |
| UI playhead and loop display | Audio-owner snapshot. | Reflect completed audio state. |

For a simple product rule, **one active sample voice per column, with a column insert chain and shared reverb/delay sends**, is understandable and bounded. If old dry voices must overlap new notes with different inserts, reserve retiring voices/chain instances and define a resource limit. The app already has up to twenty columns; Polyend's eight-voice limit would need redesign to preserve that capacity. [App limits](../../../native/table.h), [current sampler sharing](../../../native/sunvox_wrapper.mm).

Do not allocate one full sampler/sample copy for every possible sample × column × effect combination. Profile actual sample memory ownership first; shared PCM and voice pooling may require sampler work. A shared sampler's mixed output cannot be routed retrospectively into independent per-note racks.

### Make tail behavior a product contract

Decide independently whether old **dry voices**, already generated **wet tails**, and future **sends from old voices** continue. For example, “wet tail survives, old dry voice releases, new section sends take effect immediately” is a testable contract.

Changing a shared reverb's room algorithm while its old tail rings is a different problem. If distinct rooms per section are required, consider two preallocated return instances: feed the destination room while letting the old room decay, with a bounded retirement policy. That has a CPU/memory cost. A simple gain ramp alone cannot preserve two different reverberant states.

## 5. Staged work before considering migration

### Stage A — Establish reproducible behavior and binary identity

Record a minimal project and command sequence for each failure, including song/loop mode, automatic/manual switch, repeat count, sample length, sample offset, reverb send and device/build. Record the loaded SunVox version and hashes or build identifiers for the selected iOS/Android libraries. The current build uses prebuilt artifacts. [Native linkage](../../../native/CMakeLists.txt), [iOS linkage](../../../ios/Runner.xcodeproj/project.pbxproj).

Build a deterministic render harness using user-supplied audio callbacks. Use short impulses to locate events and longer sustained samples to expose tail and parameter discontinuities. Disable unrelated random behavior or seed it. Keep at least one physical-device reproduction: offline rendering alone cannot expose OS scheduling and audio-device problems.

### Stage B — Correct the identified integration defects

Recommended priority:

1. Correct and test the end-of-sequence negative-index path (F2).
2. Resolve the `ONE_THREAD` contract violation and all direct custom transport/sequence mutations (F1). If using library locks as an interim approach, make custom setters participate and avoid long control operations while rendering is blocked.
3. Remove repeat-expanded position arithmetic and define loop-counter behavior for mode changes (F3).
4. Repair sample-offset byte encoding, semantics and note targeting; stop using ordinary neighboring cells as helper storage (F6).
5. Commit section settings at the audio boundary and unify automatic/manual transition semantics (F4).
6. Apply explicit old-voice/tail policy, then assess remaining audible discontinuities (F5).
7. Remove audio-side logging/allocation from critical paths and establish correctly synchronized snapshots (F7).

These are suggested follow-up changes, not changes made by this documentation task. Traceable evidence and symbols are in the [comparison](SUNVOX_VS_POLYEND_ARCHITECTURE.md#4-concrete-findings-in-the-current-integration).

### Stage C — Separate event representation from the UI grid

Represent a musical step as a note plus a list of typed parameter changes, each with an explicit target and value. Compile that representation into backend events. Validate conflicting changes before playback. Preserve pitch/offset/pan and insert/send automation as distinct operations rather than forcing them into one overloaded field.

Possible implementations include preallocated automation lanes for module-global controls and a bounded same-note event bundle for local controls. Extra tracks are not a universal solution: local note events must retain the original voice identity, and changing a global controller still affects other voices on the module. Define deterministic event order and restore/reset rules before adding more sliders.

Start with one vertical slice: two columns play the same sample while independently controlling pan, offset and a filter; both feed one shared reverb. This exposes the ownership problem without building a complete effects editor first.

### Stage D — Evaluate a specific effect substitution only if needed

If a controlled test still isolates the reverb algorithm as the source of unacceptable behavior, compare the current Reverb with a separately licensed candidate using the same impulse, send automation and transition schedule. Match loudness/headroom before listening. Compare CPU, tail duration, parameter-change artifacts, stereo behavior and stability. Do not change the scheduler and reverb algorithm in the same experiment.

## 6. Acceptance tests that decide whether this worked

These are proposed tests; none were executed during this review.

| Fixture | Required observation |
| --- | --- |
| One section with a finite repeat count reaches song end | Exact event count, valid final position, no negative indexing under a sanitizer-enabled native build. |
| A repeats four times, then B; switch song → loop while B plays | B remains selected; position/counter follows the documented mode-change rule. |
| Automatic A → B with opposite send/EQ settings | B's first event uses B's settings at the same scheduled frame. |
| Impulse through reverb, then a silent section | With the preserve-tail policy and unchanged reverb parameters, wet output matches a continuous reference render within numerical tolerance. |
| Long sample spans A → B | Dry level/timbre and continued send follow the chosen old-voice policy, without accidental destination overrides. |
| Offset + pan on one cell, occupied adjacent cell | Both requests are applied to the intended voice; adjacent note remains intact. Include offsets below/above 256 frames and large offsets. |
| Same sample in two columns with different inserts | Changing one column does not alter the other's ongoing sound. |
| Rapid switch, resize, reorder, stop/start commands | Revision order is deterministic; obsolete work is rejected; no stale pointer or late stop affects a new playback generation. |
| Vary callback lengths: 64, 128, 256, 512, 1024 frames | Musical events remain at the intended sample positions; internal-boundary behavior does not depend on the host block size. |
| Device stress: UI edits, background loading, mic recording | No races or dropouts in the defined stress run; record callback duration percentiles/max and underrun counts. |

Use exact event traces for transport correctness and audio comparisons for continuity. A click detector alone can mistake a musical transient for a bug. An initial acceptance target is exact section/loop event counts and same-frame settings commitment; performance thresholds should be set against supported devices and buffer durations, with measured headroom.

## 7. What a full Polyend port would actually entail

Even with adequate rights and a deliberately reduced feature set, the work would include:

1. Extract sequencing/playback from global project, interface, file-manager and platform dependencies.
2. Replace interrupt-based assumptions, timers, MCU memory placement and ARM DSP operations with portable execution.
3. Adapt fixed 128-frame, near-44.1 kHz, 16-bit processing to the mobile callback contract, and validate rate-dependent DSP.
4. Replace or omit proprietary synth/DSP dependencies; establish that the chosen subset builds independently.
5. Expand/redesign eight sample voices for HypnoPitch's column behavior and overlapping tails.
6. Translate sample settings, sections, repeats, previews, live edits, recording, export and saved projects.
7. Build and validate iOS and Android targets, device lifecycle behavior and a rollback path for existing projects.

Sources of those dependencies are the [core build](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/makefile), [IMX linkage](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/platforms/imx/makefile), [platform interface](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/include/Platform.h), [sequencer](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.cpp), and [exporter](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/Exporter/mtAudioExport.cpp).

This is a new backend project. No defensible schedule or performance advantage can be assigned from source inspection alone.

## 8. Conditions for revisiting the decision

Reconsider replacing the backend only if:

- The focused fixes leave a reproducible failure inside SunVox rather than the host integration, or required voice/effect behavior becomes demonstrably impractical.
- A prototype of the alternative meets the app's actual concurrency, transition, effects and export requirements on both mobile platforms.
- Reuse rights and every required dependency are settled for the intended distribution.
- Measured reliability, CPU/memory or implementation simplicity justifies project migration and maintaining the new port.

Until then, the strongest return is from repairing state ownership and transition scheduling, followed by a deliberate effect/voice model. Polyend is useful as a design reference and a source of a few separately eligible components; it is not an evidence-backed cure for the current playback bugs.
