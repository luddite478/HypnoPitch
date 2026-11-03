# Polyend Tracker CE architecture overview

Reviewed on **2026-11-03**, against [`polyend/tracker-ce` commit `9b9a13b56fef94710e5c1d4bf1a321681080a6c8`](https://github.com/polyend/tracker-ce/tree/9b9a13b56fef94710e5c1d4bf1a321681080a6c8), committed on 2026-11-02. This is a source review, not a firmware build, listening test, or measurement of device reliability.

Companion documents: [SunVox comparison](SUNVOX_VS_POLYEND_ARCHITECTURE.md) and [reuse / backend decision](POLYEND_BACKEND_ASSESSMENT.md).

## 1. What has been released

Tracker CE is the application firmware for a family of hardware instruments. It contains sequencing, sample playback, DSP, recording, export, storage, screen rendering, and hardware integration. Although the build produces a `libTracker.a`, that library includes UI and file-management code as well as audio. It is not equivalent to SunVox's embeddable C audio API. The supported build targets are the Original Tracker, Tracker+, and Tracker Mini. [Repository overview](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/README.md), [core build](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/makefile).

The licensing boundaries also divide the architecture:

| Component | Published terms |
| --- | --- |
| Firmware, headers, documentation, synth SDK | PolyForm Noncommercial with additional permissions; commercial application incorporation is prohibited by the published grant. |
| `editor-fx-sdk/`, including reference effects | Separately MIT licensed. |
| `libPolySynth.a`, `libPolyDSP.a` | Proprietary binaries restricted to authentic Polyend hardware. |
| Third-party components | Their own applicable licenses. |

Sources: [root license](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/LICENSE), [binary license](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/synth/lib/LICENSE-PROPRIETARY.txt), [third-party notices](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/NOTICE.md). “Published source” should not be read as unrestricted reuse permission.

## 2. Architectural map

```mermaid
flowchart TD
    UI[Buttons, pads, screen and UI] --> Model[Project, instruments and patterns]
    Files[Workspace and project file manager] --> Model
    Model --> Seq[Sequencer and per-track player state]
    Seq --> Players[8 sample playerEngine instances]
    Seq --> MIDI[MIDI outputs]
    Seq --> Synth[Optional PolySynth integration]
    Players --> Voices[AudioVoice fixed DSP chains]
    Voices --> Mix[Dry mix and shared delay / reverb sends]
    Synth --> Mix
    Mix --> Output[Output processing and hardware / USB audio]
    Platform[Platform abstraction and device drivers] --> Files
    Platform --> UI
    Platform --> Output
```

This is a dependency overview. Actual audio execution is coordinated by the hardware audio callback, described below; it does not traverse the diagram from UI to output on every buffer.

| Area | Main source entry points | Responsibility |
| --- | --- | --- |
| Application coordinator | `core/source/Tracker.cpp` | Initializes subsystems; separates foreground updates from audio updates. |
| Sequencer | `core/source/mtSequencer.{h,cpp}` | Musical clock, steps, tracks, song order, queued pattern changes, live recording and performance behavior. |
| Project model | `core/source/mtStructs.h` | Instruments, sample metadata, song playlist, mixer/settings state. |
| Playback control | `core/AudioEngine/mtAudioEngine.*`, `mtAudioNoteOnHandle.cpp`, `mtAudioSequencer.cpp`, `mtAudioUpdateHandle.cpp` | Notes, parameter precedence, envelopes, sample-player state. |
| DSP graph | `core/AudioEngine/AudioVoice.*`, `MixerAndFxs.*`, `AudioOutput.*` | Fixed voice processing, send effects, output routing. |
| Block processing | `core/libs/Audio/` | AudioStream graph, sample playback modes, filters, delay, reverb, block allocation. |
| Sample streaming | `core/AudioEngine/VoiceStreamManager.*` | Background SD reads, caches and per-voice ring buffers. |
| Persistence | `core/FileManager/` | Workspace operations, project save/load, version translation. |
| Sample editing | `core/effector/`, `editor-fx-sdk/` | Destructive sample processing, preview and external editor effects. |
| Platform | `core/include/Platform.h`, `platforms/mk66/`, `platforms/imx/` | Codec, timers, filesystem, MIDI, display, USB and MCU-specific support. |

Source directories: [core](https://github.com/polyend/tracker-ce/tree/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core), [platforms](https://github.com/polyend/tracker-ce/tree/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/platforms).

## 3. Musical data and runtime state

The musical model has a direct instrument/track organization:

- `strMtProject` contains sample instruments, sample-memory metadata, project values and a `strSong` playlist.
- `Sequencer::strPattern` contains tracks; each track stores its length and step array.
- A step contains a note, instrument, **two type/value FX pairs**, plus separate volume and microtiming fields.
- `Sequencer::strPlayer` holds runtime state: transport mode, pending pattern switch, positions, swing, tempo overrides, note lengths, rolls and per-track state.
- Each `playerEngine` controls the current sample instrument and its voice processing. This gives effects an explicit track/voice context.

The reviewed CE constants define 8 sample tracks, 8 additional MIDI tracks, 48 sample instruments, up to 128 steps per track, pattern indices 1–255, and a 255-entry song playlist. `audioEngine::kVoices` is **8**: sixteen sequencer tracks do not mean sixteen simultaneous sample voices. Three synth instrument slots are conditional on `FEATURE_SYNTH`; they are separate from this sample-voice count. These are source-version facts, not a claim about every historical retail firmware. [Pattern/player structures](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.h), [project and limits](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtStructs.h), [audio engine](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioEngine.h).

This organization makes a sample-centric instrument editor straightforward. It does not provide an arbitrary number of independently processed voices or an arbitrary insert rack by itself.

## 4. Audio execution and timing

The foreground `TrackerImpl::update()` services streaming, display, file operations, interface state and sequencer housekeeping. The audio-side `TrackerImpl::updateAudioBuffers()` instead performs:

1. MIDI update and block timestamp setup.
2. `sequencer.tick(length / hardwareSampleRate)`.
3. `engine.update()`, including sample-player parameter/envelope refresh.
4. `engine.updateAudioBuffers()`, which invokes `AudioStream::update_all()`.

The reviewed callback uses 44,100 Hz for IMX and approximately 44,117.647 Hz for MK66. AudioStream blocks contain 128 signed 16-bit samples per channel, about 2.9 ms. A fixed pool supplies reference-counted blocks; objects execute through a linked update list established during construction. This is not a general runtime topological sorter. [Callback](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/Tracker.cpp), [block definitions](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/libs/Audio/AudioStream.h), [block processing](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/libs/Audio/AudioStream.cpp).

`Sequencer::tick()` accumulates elapsed audio time, consumes musical microsteps and handles external clock input. It also calculates sub-block MIDI clock offsets. **That is not sufficient evidence of sample-offset scheduling for every sample voice:** the visible integration advances sequencing before rendering the block. A port would need timing tests rather than assuming stronger precision than SunVox. [Clock implementation](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.cpp).

Hardware interrupt exclusion is part of synchronization. Replacing it with desktop/mobile threads requires a new ownership and command-handoff design; replacing MCU calls with empty functions would not establish thread safety. [Interrupt control](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/interruptsControl.h), [effect control](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioSequencer.cpp).

## 5. Pattern transitions

Two RAM pattern objects, `seq[2]`, back `currentPattern` and `bufferPattern`. During playback the sequencer requests the next pattern near the end of the current one. `cFileManager::loadWorkspacePattern()` schedules a foreground operation; loading and version translation populate the buffer. At a pattern boundary, `switchRamPatternsNow()` cancels step FX, swaps pattern pointers, updates the active pattern and resets relevant pass counts. Song mode and an explicitly armed next-pattern selection both use this mechanism. [Sequencer transitions](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtSequencer.cpp), [load request](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/FileManager/fileManager.cpp), [pattern loading](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/FileManager/fileManagerPattern.cpp).

The useful design principle is **prepare data before the boundary, then commit a small state change at the boundary**. Persistent audio objects do not need to be recreated just because a pattern changes.

There are still assumptions to audit. For example, the sequencer sets `sequencialSwitch_loaded` after requesting a load; the request function can reject a busy file-manager state. That flag alone is not proof that every transition is protected by an immutable, fully loaded snapshot. This review does not establish glitch-free operation under all storage loads.

## 6. Sample voices, effects and reverb tails

The sample voice chain is constructed in `AudioVoice`:

```text
Sample player → bit-depth processor → filter → amplifier → panning/stereo output
                                                          ├─ dry mix
                                                          ├─ delay send
                                                          └─ reverb send
```

MK66 has a mono source chain and mono-to-stereo stage. IMX has left/right chains and panning amplifiers. This is a predefined set of processors, not a user-defined modular patch graph. [Voice construction](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/AudioVoice.cpp).

`MixerAndFxs` owns shared delay and Polyverb instances. Per-voice sends are mixed into those processors, and their returns are mixed with dry audio. The reverb send mixer feeds the two reverb inputs; this is not an independent reverb instance per sample. Existing reverb state can remain alive while the pattern changes because its lifetime belongs to the mixer. [Mixer graph](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/MixerAndFxs.cpp).

`playerEngine::seqFx()` first ends the previous command in a given FX slot, then installs the replacement. The implementation tracks control sources for instrument defaults, both sequencer FX slots, and performance changes. This is a useful reference for specifying how competing parameter overrides begin, persist and end. It still requires explicit rules when two controls target the same parameter. [Effect lifecycle](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioSequencer.cpp), [parameter refresh](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioUpdateHandle.cpp).

Polyverb's processor source is visible. It uses delay/all-pass structures and internal modulation. The wrapper processes AudioStream blocks; `clearReverb()` explicitly resets it. A normal pattern-pointer swap does not itself call that reset. However, audible continuity still depends on sends, parameter changes, voice termination and every other reset caller. [Reverb wrapper](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/libs/Audio/effect_polyverb.cpp), [DSP implementation](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/libs/Audio/Polyverb/reverb.h), [explicit clearing](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/mtAudioEngine.cpp).

## 7. Three different meanings of “effects”

| Kind | What it changes | Architectural limit |
| --- | --- | --- |
| Step FX | Note behavior, playback position, filter parameters, sends, timing, etc. | Two FX pairs per step, with separate volume/microtiming fields. |
| Live audio DSP | Voice signal and shared returns | Fixed voice processors plus mixer/output processing. |
| Sample Editor effects | Stored sample audio, with preview before applying | Offline/destructive processing rather than live insert instances. |

The new `.ptfx` system belongs to the third category. Its metadata describes parameters and scratch-memory needs; its entry points initialize state, change parameters and process planar `int16_t` buffers. Firmware loads ARM Thumb-2 plugin payloads into executable memory. A mobile application could adapt eligible C effect sources, but those binary files are not native iOS/Android plugins. [Editor effects guide](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/docs/modular_effects_system.md), [SDK ABI](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/tracker_plugin.h), [builder](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/ptfx_builder.py).

For example, the reference stereo delay keeps static globals and uses fixed 44.1 kHz delay calculations. Turning it into multiple concurrent 48 kHz live instances requires state isolation, sample-rate handling and parameter-transition behavior. Having a block-processing function does not make that work automatic. [Stereo delay source](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/editor-fx-sdk/effects/stereo_delay.c).

## 8. Storage, streaming and export

Projects use separate project, pattern and instrument representations, with a workspace and file-operation state machines. `ProjectSave::update()` advances through project, pattern and instrument stages. This lets foreground work proceed incrementally instead of treating every save as a single audio-side operation. [Project structures](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/source/mtStructs.h), [save implementation](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/FileManager/ProjectSave.cpp).

`VoiceStreamManager` combines cached sample data with background streaming. It has eight voice states, per-channel ring buffers, loop-wrap caches and generation counters for rejecting obsolete work after a voice changes. Its normal update is a background scheduler; offline rendering has a synchronous pump. Physical SD-sector translation and async device reads are substantial platform dependencies. [Streaming interface](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/VoiceStreamManager.h), [streaming implementation](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/AudioEngine/VoiceStreamManager.cpp).

The exporter manages render mode, virtual audio time, stem queues and temporary buffers. Consequently, replacing a backend would involve export semantics too, not just realtime playback. [Exporter](https://github.com/polyend/tracker-ce/blob/9b9a13b56fef94710e5c1d4bf1a321681080a6c8/core/Exporter/mtAudioExport.cpp).

## 9. What this means for HypnoPitch

Polyend is a useful architectural reference for track-owned parameters, prepared pattern transitions, bounded streaming resources and long-lived shared effects. Its hardware-oriented graph and dependencies are a poor direct fit for replacing a cross-platform library inside Flutter.

Most importantly, neither two FX columns nor an offline editor plugin system provides unlimited independent live effects on overlapping sample notes. That requirement needs an explicit definition of **sample asset, voice, column, insert chain and shared send** in HypnoPitch regardless of backend. The [comparison](SUNVOX_VS_POLYEND_ARCHITECTURE.md) examines that distinction against the current application source.
