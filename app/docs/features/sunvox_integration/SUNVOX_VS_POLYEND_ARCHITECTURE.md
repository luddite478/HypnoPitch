# SunVox and Polyend Tracker CE: architecture comparison

**Conclusion:** SunVox is the more suitable existing backend for HypnoPitch. Polyend's track-oriented organization offers useful design ideas, but its source does not establish that replacing SunVox would solve the reported glitches or provide unrestricted per-note effects.

Reviewed **2026-11-03**. Polyend is pinned to [`9b9a13b56fef94710e5c1d4bf1a321681080a6c8`](https://github.com/polyend/tracker-ce/tree/9b9a13b56fef94710e5c1d4bf1a321681080a6c8). HypnoPitch was reviewed from the working tree based on `5c40952ef18e9b154927c037c9d1b0210579143c`, including existing uncommitted changes. “SunVox” below distinguishes the general engine from HypnoPitch's local fork and wrapper. Prebuilt libraries were not checked for equivalence to these sources, and no reported audio fault was reproduced.

Read alongside the [Polyend overview](POLYEND_TRACKER_ARCHITECTURE.md) and [backend assessment and implementation plan](POLYEND_BACKEND_ASSESSMENT.md).

## 1. The architectural difference

SunVox exposes an embeddable C API over a sequencer and a configurable PSynth module graph. A sample player and its downstream effects are separate modules. Polyend combines a tracker application model with eight sample voices, predefined voice processing, shared send effects, storage and hardware firmware. HypnoPitch currently adds its own section model above SunVox and modifies SunVox's pattern playback to implement it. [SunVox API](../../../native/sunvox_lib/sunvox_lib/headers/sunvox.h), [PSynth renderer](../../../native/sunvox_lib/lib_sunvox/psynth/psynth_net.cpp), [Polyend engine](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioEngine.cpp), [Polyend voice graph](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/AudioVoice.cpp).

| Dimension | SunVox / current HypnoPitch | Polyend CE | Practical consequence |
| --- | --- | --- | --- |
| Packaging | Public C API; already hosted by miniaudio and Dart FFI. | Firmware; `libTracker.a` also includes interface and storage subsystems. | Polyend requires extraction and a mobile port. |
| Signal graph | Configurable generators, effects, modulation and routing. | Fixed sample-voice chains plus shared mixer effects. | SunVox already supports multiple serial and parallel DSP effects. |
| Sequencing | Patterns on a timeline; per-track effect/note state. | Patterns of tracks, song playlist, per-track runtime state. | HypnoPitch must translate its section behavior in either case. |
| Section repeats | Local loop-count / sequence modifications. | Playlist and queued pattern-switch behavior. | Existing app semantics do not transfer automatically. |
| Step commands | One `ctl` word containing controller/effect bytes, sharing one `ctl_val`. | Two FX type/value pairs, separate volume and microtiming. | Polyend is roomier at the step-data level, not unlimited. |
| Effect scope | Module-global parameters plus module-specific local note controls. | Instrument defaults, voice/track overrides, FX-slot and performance precedence. | Voice identity and override lifetime must be modeled explicitly. |
| Sample concurrency | Samplers can be polyphonic; app has up to 5 layers × 4 columns. | Eight sample-player instances; extra MIDI tracks are not extra sample voices. | A direct port can reduce required sample concurrency. |
| Reverb lifetime | App has one persistent shared reverb, controlled by layer send amplifiers. | Persistent mixer-owned Polyverb with per-voice sends. | The app already uses the relevant tail-preservation idea. |
| Audio time | SunVox callback divides work around musical/event boundaries. | Sequencer tick and parameter refresh precede AudioStream block rendering. | Neither source review nor hardware reputation proves superior timing. |
| Audio representation | App requests 48 kHz stereo float output; PSynth internals depend on build. | 128-frame signed 16-bit blocks; target-specific rates near 44.1 kHz. | Porting requires explicit rate, buffer and conversion handling. |
| Synchronization | Library stream locks / event commands, plus custom direct mutations. | MCU interrupt exclusion, foreground work and audio execution. | Both need correct host ownership; hardware exclusion is not a mobile mutex. |
| Storage | App-owned project/sample state is compiled into SunVox patterns/modules. | Workspace, separate patterns/instruments, incremental saves and SD streaming. | Persistence and recovery need adapters too. |
| Extensibility | New PSynth modules or host DSP; source available. | Firmware changes, conditional synth SDK, offline `.ptfx` sample effects. | The extension surfaces solve different problems. |
| Adoption terms | Vendored SunVox core is MIT. | Firmware noncommercial; editor SDK MIT; synth/DSP archives hardware-restricted. | License scope matters for individual components and a backend port. |

Table sources: [app wrapper](../../../native/sunvox_wrapper.mm), [app table limits](../../../native/table.h), [SunVox note format](../../../native/sunvox_lib/sunvox_lib/headers/sunvox.h), [SunVox core license](../../../native/sunvox_lib/lib_sunvox/LICENSE), [Polyend pattern model](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.h), [Polyend constants](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtStructs.h), [Polyend callback](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/Tracker.cpp), [AudioStream](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/libs/Audio/AudioStream.h), [license boundaries](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/LICENSE).

## 2. What “multiple effects for a sample” actually requires

There are four separate requirements:

1. **Several DSP processors on the same audio stream:** for example filter → distortion → delay. SunVox supports this through module connections. The limitation is the current app graph and controls, not one processor per sample.
2. **Several independent commands on one step:** for example offset + pan + pitch slide. SunVox's compact pattern event cannot encode arbitrary independent command values. Polyend adds a second FX pair, but still has a finite limit.
3. **Different processing for two simultaneous uses of the same sample:** this requires separate processing state per voice or column. A processor after a shared sampler sees its combined output and cannot recover the separate notes.
4. **An offline stack baked into sample audio:** this can be rendered ahead of playback. Polyend's MIT editor-effect sources are relevant here, but do not implement a live per-voice rack.

SunVox controllers are not all global: the vendored Sampler explicitly supports local panning. Conversely, not every module control is local. Filter/reverb processors downstream of a shared sampler affect that module's mixed audio. Each parameter needs a defined scope. [Sampler controls and local panning](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_sampler.cpp), [Polyend FX slots](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.h), [editor-effect interface](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/tracker_plugin.h).

In HypnoPitch, samplers are indexed by **layer and sample slot**, not by column or individual note. Columns playing the same sample in the same layer therefore share the sampler and downstream layer processing. Merely adding more filter/reverb controls will not give those columns independent insert processing. [Sampler lookup, loading and routing](../../../native/sunvox_wrapper.mm).

## 3. Current app audio and transition paths

```mermaid
flowchart LR
    S[Samplers shared by layer and sample] --> E[Layer EQ]
    E --> V[Layer volume]
    V --> M[Master EQ]
    V --> Send[Layer send amplifier]
    Send --> R[Shared Reverb]
    R --> Ret[Return amplifier]
    Ret --> M
    M --> F[Final output amplifier]
    F --> O[Output]
```

`connect_layer_reverb_graph()` creates the shared reverb once. Runtime section changes change send, EQ and volume values. Stored section room/damp values are deliberately ignored by `sunvox_wrapper_apply_section_layer_reverb()`. There are also dedicated dry preview samplers that bypass this graph. [Graph creation and runtime setters](../../../native/sunvox_wrapper.mm).

Two transition paths differ materially:

- **Automatic song advancement:** the modified SunVox audio callback changes the pattern at a line boundary. `poll_thread_func()` later notices the new section and calls `sunvox_wrapper_on_section_switch()`.
- **Manual navigation:** song mode uses the “seamless” path with direct position changes; loop mode uses `switch_to_section_immediate()`, which stops and restarts playback. Stop itself uses an asynchronous fade worker.

Thus “switch section” is not currently one operation with one audio-time contract. [Playback bridge](../../../native/playback_sunvox.mm), [engine advancement](../../../native/sunvox_lib/lib_sunvox/sunvox_engine_audio_callback.cpp).

## 4. Concrete findings in the current integration

The following are **source observations**. Predicted audible consequences are hypotheses until reproduced against the actual shipped binary. They are not evidence that stock SunVox has these same defects.

### F1 — Single-thread configuration conflicts with actual callers

`sunvox_wrapper_init()` enables `SV_INIT_FLAG_ONE_THREAD`. The public header defines this for audio rendering and song modification on one thread. However, miniaudio renders on its callback thread; the polling thread changes effects; FFI functions modify playback/pattern state; the fade thread changes output gain and stops playback.

In this mode, `sv_sound_stream_control()` increments/decrements lock bookkeeping but **skips `sundog_sound_lock()` and unlock**. Existing `sv_lock_slot()` calls therefore do not provide the expected mutual exclusion. In addition, custom loop/sequence setters and `sv_set_position()` directly mutate engine state without publishing an audio-thread command.

**Implication:** a strong candidate for timing-dependent state corruption, inconsistent transitions and intermittent playback faults. Choose one actual audio owner or use the proper multithread configuration and audit every mutation. Changing only the init flag does not repair the unlocked custom setters. [Initialization](../../../native/sunvox_wrapper.mm), [thread contract](../../../native/sunvox_lib/sunvox_lib/headers/sunvox.h), [stream control and custom APIs](../../../native/sunvox_lib/sunvox_lib/main/sunvox_lib.cpp), [direct position mutation](../../../native/sunvox_lib/lib_sunvox/sunvox_engine.cpp).

### F2 — End-of-sequence path can index pattern metadata with −1

In the added loop-count handling, finishing the last pattern sets `single_pattern_play = -1`. The same boundary path then reaches:

```cpp
new_line_counter = s->pats_info[ s->single_pattern_play ].x;
```

The initial `pnum >= 0` check predates that assignment and does not protect this access. This is a concrete invalid-index path in the reviewed source, although no crash was reproduced. It deserves a focused end-of-song test and a bounds/control-flow correction before broad DSP changes. [Boundary handling, approximately lines 2311–2362](../../../native/sunvox_lib/lib_sunvox/sunvox_engine_audio_callback.cpp).

### F3 — Old repeat-expanded position arithmetic remains

`playback_set_song_mode()` searches sections using `section_steps * loops` and derives loop number from absolute line position. The current no-clone timeline stores each section once and repeats by jumping inside the engine. `update_current_step_from_sunvox()` already uses that different model.

For two 16-line sections where the first repeats four times, section B starts at line 16 in the no-clone timeline. The older mode-switch calculation treats lines 0–63 as section A, so switching modes while B plays can select A. Re-enabling song mode also calls setters that reset loop counters; the wrapper's `current_loop` argument does not preserve them through the current implementation. [Mode switching and position polling](../../../native/playback_sunvox.mm), [mode setup](../../../native/sunvox_wrapper.mm), [counter setters](../../../native/sunvox_lib/sunvox_lib/main/sunvox_lib.cpp).

### F4 — Section audio settings arrive after the musical boundary

The polling thread sleeps for 16 ms between observations. Automatic section advancement happens inside the render callback, whereas applying the destination's send/EQ/volume waits for polling. Scheduling and subsequent event processing can add further delay; 16 ms is not a hard upper bound. At 48 kHz, 16 ms corresponds to 768 frames.

Consequently, a new section's first sound can begin under old settings. Reverb makes that especially noticeable because an incorrect early send contributes lasting energy. The three setter groups are separate calls, not one boundary transaction. **This mechanism exists in the source; whether it explains the user's particular recording remains unverified.** [Polling and section detection](../../../native/playback_sunvox.mm), [section effect application](../../../native/sunvox_wrapper.mm).

### F5 — A persistent reverb does not isolate every outgoing sound

Avoiding reverb resets preserves the already accumulated wet tail. It does not preserve the dry tail of a sample still playing through the shared layer EQ/volume, or its future contribution to the send. `sunvox_wrapper_on_section_switch()` snaps those settings to the destination section. An outgoing long sample can therefore change tone, level or send mid-note. The actual transient size also depends on smoothing inside each module.

The app deliberately avoids runtime reverb-controller writes. The reverb handler flags filter recalculation on global/local controller events, and its clean command clears processing state, so these are worth tracing if another path touches the module. Do not assume the existing controller-write workaround resolves F1–F4 or this voice-lifetime issue. [Section setters](../../../native/sunvox_wrapper.mm), [Reverb handler](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_reverb.cpp).

### F6 — Sample-offset encoding has several independent problems

`sunvox_wrapper_set_pattern_event_with_offset()` currently:

- Writes `0x0900` and `0x0700`. The engine extracts effects from the **low byte**, so these encode controller selections rather than effects `0x09` and `0x07`.
- Treats `0x07` as an additive fine-frame offset. In this Sampler, `PS_CMD_SET_SAMPLE_OFFSET2` instead sets a proportional position using `value / 0x8000` of the sample length.
- Writes the second event to `track + 1`, which can overwrite an ordinary cell; a later full-section sync can overwrite that helper event in turn.
- Discards the requested cell pan when an offset is present.

Even correcting the byte order would leave the proportional-offset semantics, adjacent-cell collision and note-identity issue: the Sampler matches an offset event to a voice by event ID, so another track is not automatically the original note. This is evidence for repairing event compilation, not for replacing the DSP graph. [Offset helper and sync loops](../../../native/sunvox_wrapper.mm), [effect decoding](../../../native/sunvox_lib/lib_sunvox/sunvox_engine_audio_callback.cpp), [Sampler offset handling](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_sampler.cpp).

### F7 — Other realtime and state risks remain

The custom boundary path logs from the audio callback. Microphone-mix recording may allocate/free buffers in that callback. The playback “seqlock” uses a plain integer version and does not by itself serialize multiple writers or provide C++ atomic memory ordering. These merit targeted audits rather than being labeled confirmed causes of every glitch. [Boundary logging](../../../native/sunvox_lib/lib_sunvox/sunvox_engine_audio_callback.cpp), [recording/fade/polling code](../../../native/playback_sunvox.mm), [state representation](../../../native/playback.h), [logging macros](../../../native/log.h).

Finally, the app links prebuilt SunVox artifacts. A source fix will not establish that an installed build contains it; record hashes/build identifiers for each linked ABI during reproduction. [Android/native linkage](../../../native/CMakeLists.txt), [iOS project](../../../ios/Runner.xcodeproj/project.pbxproj).

## 5. Corrections to the existing SunVox architecture material

The existing [architecture guide](SUNVOX_LIBRARY_ARCHITECTURE.md) is useful orientation but should not be treated as an exact specification. The following distinctions affect this decision:

| Existing description | Source-grounded correction |
| --- | --- |
| Classic mode permits only one overlapping pattern. | Classic mode also handles overlapping patterns. Supertracks change how playback state is assigned/shared by timeline lane. |
| Timeline `y = 0, 1, 2` means three independent supertracks. | State mapping uses `(y + 16) / 32`; adjacent small Y values can share a state slot. Choose coordinates from intended note-continuity semantics. |
| Every module is rendered separately for every sample. | Rendering operates on frame ranges/blocks, splitting work around timing and events. PSynth recursively resolves input dependencies. |
| All `sv_*` calls use a command buffer / slot lock. | Some operations enqueue events; others mutate data directly. The custom APIs and one-thread flag are critical exceptions. |
| MultiSynth is a multi-oscillator audio synth. | MultiSynth routes/transforms note events; its flags include `NO_RENDER`. |
| `sv_init()` succeeds only with zero. | The local implementation returns a positive version value on success; the actual wrapper correctly tests `< 0`. |
| Offset/effect examples can be copied as-is. | Verify codes against the vendored decoder; the low effect byte and shared value are easy to misuse. |

Sources: [pattern state assignment](../../../native/sunvox_lib/lib_sunvox/sunvox_engine_patterns.cpp), [PSynth rendering](../../../native/sunvox_lib/lib_sunvox/psynth/psynth_net.cpp), [API implementation](../../../native/sunvox_lib/sunvox_lib/main/sunvox_lib.cpp), [MultiSynth](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_multisynth.cpp), [effect decoder](../../../native/sunvox_lib/lib_sunvox/sunvox_engine_audio_callback.cpp).

The theory portion of [effects_implementation_guide.md](effects_implementation_guide.md) also lists Sampler reverb/filter controller numbers that do not match this Sampler's eight registered controls. Its current-implementation section is more useful for the app graph. Consult each module's `psynth_register_ctl()` declarations before implementing controls. [Actual Sampler registration](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_sampler.cpp).

These documents were not rewritten as part of this three-document review; the corrections are recorded here to prevent carrying their assumptions into a migration.

## 6. Which architecture better fits the reported problems?

| Reported problem | Best next investigation | Would a Polyend switch inherently solve it? |
| --- | --- | --- |
| Reverb glitches on section changes | Thread ownership, exact settings-commit time, outgoing dry/send lifetime, resets. | No. Shared effect lifetime is already present; a port still needs transition semantics. |
| Too few effects on one sample | Separate live DSP chains from step-command capacity and voice isolation. | No. Two FX pairs and fixed voice chains impose different limits. |
| Random section playback/switching bugs | F1–F4, end-of-sequence indexing, old position arithmetic, stale binaries. | No. A replacement might remove these code paths but introduces new ones and format/behavior migration. |
| Other intermittent audio faults | Deterministic fixtures, realtime telemetry and device reproduction. | Unknown; no comparative reliability measurements were performed. |

The actionable architectural change is to make one audio-time owner commit a prepared transition and to define the lifetime of each effect and voice. That can be implemented on the existing SunVox backend. The [assessment](POLYEND_BACKEND_ASSESSMENT.md) turns this into a staged decision and validation plan.
