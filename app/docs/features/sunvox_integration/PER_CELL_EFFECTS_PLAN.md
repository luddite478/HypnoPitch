# Per-cell effects: implementation sketch

**Status:** proposed design for later implementation. Written 2026-11-03; no runtime changes are included.

**Goal:** independent effect settings per cell across up to 20 columns, using reusable column processing and persistent shared reverb/delay. When the next section has no new note in a column, its existing sample and effects continue naturally.

Keep SunVox as the backend. Borrow Polyend's organization: cells contain settings; a bounded set of playback voices/processors executes them. See the [architecture comparison](SUNVOX_VS_POLYEND_ARCHITECTURE.md) for the source review and [backend assessment](POLYEND_BACKEND_ASSESSMENT.md) for broader alternatives.

## 1. Current architecture and required change

Today, [cell settings](../../../native/table.h) contain volume, pitch and pan. In the [wrapper](../../../native/sunvox_wrapper.mm), samplers are shared by **layer + sample slot**. Their audio combines into a layer before its reverb send. This prevents independent sends for simultaneous cells in that layer, particularly when they use the same sample.

The change is to preserve separate column audio until after its inserts and sends:

```text
Column 1: sample voice → reusable inserts / gain ┬→ dry layer mix
                                               └→ send 5% ───┐
Column 2: sample voice → reusable inserts / gain ┬→ dry layer mix│
                                               └→ send 100% ──┤
Other columns: separate voices and sends ─────────────────────┤
                                                             ↓
                                                    shared reverb
                                                             ↓
dry layer mix → layer / master processing ───────────────→ final mix
```

Delay gets a similar shared send/return path in a later phase. Reverb room/damping and delay time/feedback are bus settings; cells independently control send amounts. Sends do not divide a fixed capacity: all columns may send simultaneously.

The diagram shows ownership, not a final wiring specification. Before changing routing, explicitly resolve whether layer EQ/volume affect the sends. The current tap is after layer EQ/volume; preserve that behavior through suitable routing/parameter resolution, or define and migrate the changed behavior deliberately. A column gain must not accidentally be applied twice.

## 2. Playback rules

Use one stable runtime identity per column across sections. The initial design permits **one foreground sample voice per column**; new notes replace/release that voice with a short click-prevention transition.

| Event | Required behavior |
| --- | --- |
| Cell with a new note | Resolve its settings and apply them at the same audio-frame offset as note-on. |
| Empty cell | Keep the existing voice and settings. An empty cell is not an implicit reset. |
| Section changes, destination column is empty | Continue the old sample with its original insert/send settings; preserve the shared wet tail. |
| Section changes, destination column has a new note | Start that note with its own resolved settings; previously generated shared tails continue. |
| Explicit note-off | Release the voice; continue processing effect returns. |
| Ordinary transport stop | Proposed default: release/fade source voices and let returns decay. Confirm against the desired stop UX. |
| Explicit hard reset / project replacement | Deliberately clear voices and buses after a controlled output transition. |

If section B remains empty for several steps and then plays a note, A's voice retains its settings until that note. Merely entering B must not apply B's default effects to A's continuing voice.

Natural reverb tails continue even after a voice ends because the bus retains its internal state. The audio callback must keep rendering returns during silence/stopped sequencing; offline export must include a bounded tail-rendering period too.

Independent old and new dry voices with different inserts in the **same column** are a later capability. If needed, use a bounded pool of retiring voices/chains. A brief voice-replacement fade must not grow into unlimited overlapping chains.

## 3. Data and event model

Extend cell data with optional overrides, starting with `reverbSend`, followed by `delaySend`, filter cutoff/resonance and distortion amount. Keep volume, pitch and pan as existing controls.

- Distinguish **inherit/default** from an explicit zero. Zero reverb send must remain possible.
- Resolve all note settings when the note is scheduled. For compatibility, a missing cell reverb override can inherit the legacy section/layer send at note-on. Store that resolved value on the voice until a new note or explicit live edit changes it.
- Define neutral defaults for added inserts, such as bypassed filter and zero distortion.
- Specify explicit live-edit, mute and solo behavior. Layer mute should stop the relevant source contribution without globally clearing shared tails; later mute/unmute follows the chosen live-control rule.
- Version persistence and update FFI layouts, undo/redo, clipboard, import/export, checkpoints and previews together. Old projects must retain their sound when no cell override is present.

A compiled note should carry a parameter bundle rather than squeezing every independent value into SunVox's single pattern effect/value pair. Keep local note identity intact for pan/offset and use correctly scoped module events for inserts/sends. Do not write extra commands into ordinary neighboring cells.

## 4. Audio ownership and source feasibility

The render side owns active voices, effective settings and transition timing. The control side prepares immutable revisions/commands; UI polling reads playback snapshots. Apply parameters inside the rendering timeline before the corresponding note, including boundaries inside a callback buffer. No loading, graph creation, allocation or UI calls at note-on.

The existing `ONE_THREAD` use, direct transport mutations and end-of-sequence indexing need correction before this work relies on stable playback. Details are in [findings F1–F7](SUNVOX_VS_POLYEND_ARCHITECTURE.md#4-concrete-findings-in-the-current-integration).

**First technical gate: isolate column source audio without multiplying sample memory.** Adding a send after today's shared sampler cannot separate notes already mixed inside it. Also, one stock Sampler per column is not automatically a cheap way to select every loaded sample.

Prototype either a bounded/preloaded sampler arrangement with acceptable memory use or a minimal sampler extension supporting shared immutable PCM and separate playback state. Measure loading, sample changes and memory ownership before choosing. Avoid creating every possible sample × column × effect combination, and never reload a sample in the audio callback. Keep source assets alive while an active voice references them.

## 5. Implementation stages

| Stage | Work | Completion criterion |
| --- | --- | --- |
| 0. Baseline | Create repeatable transition renders; fix prerequisite transport/thread faults; identify actual linked binaries. | Stable baseline and reproducible event traces. |
| 1. Two-column prototype | Isolate two voices, including two uses of the same sample; give each a send into the existing shared reverb. | Kick at 5% and snare at 100% independently; no extra reverb instance. Sample-memory cost is known. |
| 2. Cell automation and tails | Add cell send data, event bundles and the empty-cell/section rules. | Changes arrive with the intended note; empty destination cells preserve continuing voices and tails. |
| 3. Full column count | Expand to 20 columns; define voice retirement, bypass/silence behavior and resource limits. | Measured CPU/memory headroom on supported iOS and Android devices. |
| 4. More effects | Add filter/distortion per column and one shared delay bus; define parameter smoothing and shared bus settings. | Independent insert settings and sends behave consistently on playback and export. |
| 5. Product integration | Add controls, sample defaults if wanted, persistence migration, undo/redo and matching preview/export behavior. | Old projects remain compatible; edited projects round-trip correctly. |

Start with reverb sends. This tests the essential routing change while reusing the current reverb algorithm and keeping the experiment small.

## 6. Cost model and verification

Target cost scales with **active column voices + reusable column inserts + shared buses**, rather than table-cell count. This is a design target, not a measured speed guarantee. Sample storage and any retiring voices are separate costs to budget.

Essential checks:

- Eight simultaneous instruments with different sends, then twenty; every instrument receives its requested amount.
- The same sample in two columns with different sends and insert settings; changing one leaves the other unchanged.
- A long note in section A followed by empty cells in B; its dry sound, inserts and future sends retain A's effective settings.
- A short impulse followed by silence in B; the wet tail matches a continuous reference render within numerical tolerance.
- A new note appears later in B; its settings begin exactly with that note, without erasing the old shared wet tail.
- Repeat the switches in song/loop modes and with varied callback lengths. No early/late automation or unintended restart.
- Check explicit zero versus inheritance, note-off, stop, mute/solo, rapid edits, section reorder and project replacement.
- Measure worst-case callback time, underruns and memory, including mic recording and UI activity; compare against the baseline.

Likely touch points: [table data](../../../native/table.h), [native table operations](../../../native/table.mm), [wrapper graph/events](../../../native/sunvox_wrapper.mm), [playback/transition ownership](../../../native/playback_sunvox.mm), [Dart FFI](../../../lib/ffi/table_bindings.dart), [cell settings UI/state](../../../lib/state/sequencer/sound_settings.dart), and [project model](../../../lib/models/pattern.dart). A small SunVox source change may be needed for shared sample access and correctly timed event bundles; choose it after the prototype.

**First implementation milestone:** two isolated column voices, independent per-cell reverb sends, one persistent reverb, and an A → B empty-column transition that preserves the outgoing sound. Scale and add inserts only after that behavior and its resource cost are demonstrated.
