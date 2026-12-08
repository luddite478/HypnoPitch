# Native-to-Flutter State Synchronization Pattern

Native owns one authoritative state per module. Flutter sends FFI commands and
projects accepted native results through the existing timer and notifiers.
Version counters, writer ownership, render exclusion and resource lifetime have
different jobs; a version counter alone does not make concurrent payload access
safe.

## Current synchronization contract (2026-11-14)

- **Control and worker ownership:** `native_state_guard.h` serializes table,
  sample-bank and affected playback/undo access with a shared recursive mutex.
  A transaction batches an edit; it does not replace this ownership boundary.
- **Render reads:** SunVox hooks run under the engine's sound mutex. Short
  canonical table/bank mutations acquire that render exclusion before changing
  values and retain it through the corresponding event update. Android must not
  enable `SV_INIT_FLAG_ONE_THREAD`, which bypasses the slot lock. Ordinary render
  read hooks use that exclusion without acquiring native control ownership.
  The prepared-publication hook below is the explicit nonblocking exception.
- **Audio publication:** `NativeAudioEditLock` tries native ownership and the
  engine lock without waiting. A busy microphone publication stays pending for
  another callback. Preparation, decoding and buffer allocation happen on the
  existing worker, before publication. Prepared vectors remain alive until
  callback acknowledgement.
- **Table/bank UI reads:** Dart owns reusable buffers sized by
  `table_state_size()` / `sample_bank_state_size()`. Native `*_read_state()`
  copies under native ownership and rebases every array pointer into the caller's
  buffer. Normal timer reads use `wait=0`: busy reads keep the previous accepted
  result. Initial setup can use `wait=1`. The result is a read buffer, never an
  edit owner. Dispose it with its Dart state; never free native canonical state.
- **Accepted pointer lifetime:** UI cell/sample pointers refer to those buffers,
  and are valid only while the owner lives and its accepted buffer is unchanged.
  `withReadSnapshot()` prevents reentrant refresh during projection/export.
  Export also checks native table/bank versions after serialization and retries
  if a concurrent edit changed either source.
- **Versions and notifications:** table/bank writer nesting opens/closes the
  version interval only at its outer boundary, using native atomic operations.
  `content_epoch` is only a dirty marker used to skip unchanged table scans; it
  provides neither exclusion nor pointer lifetime. `table_mark_content_changed()`
  signals content/UI invalidation; it does not synchronize SunVox patterns.
- **Transport handoff:** recording callbacks use the packed atomic
  `MicPlaybackState` view rather than concurrently reading ordinary playback
  fields. The playback poller holds native ownership for one update and sleeps
  outside it.
- **Section navigation:** all manual navigation exports share one implementation
  and resolve current native mode/playing state. The command owns the native
  mutex and then one recursive SunVox render exclusion across voice retirement,
  target/mic state, repeat reset, section effects and state publication. Running
  seeks use `sv_set_position_and_start`; the latest target survives old queued
  PLAY/STOP events and its first row is evaluated on the next render. Stopped
  selection stays stopped. Song reuses its sequence; Loop replaces its single
  pattern without hardware restart or fade workers. The render observer retires
  old ordinary/mic voices by their original pattern IDs. Automatic mic handoff
  remains render-owned and clears retirement when the replacement anchor starts.
- **Transport/mixer ordering:** mixer controls use `sv_set_module_ctl_value_now`
  under render exclusion, avoiding stale controls in the bounded event ring.
  The poller reads the exact render cursor/repeat coherently and defers while a
  seek's first row is pending. On automatic Song advance, the render hook reads
  section mixer settings under render exclusion and schedules PSynth controls
  at the destination row's frame offset. The poller publishes playback state.
  Live layer edits hold render exclusion across the table write and immediate
  update to the section at the render cursor. Stop fade generation checks and
  gain/Stop application hold native ownership together. Cancelled workers
  cannot affect a newer Start. The app's
  normal transport `sv_stop_async` request avoids the legacy Stop's unsynchronized wait and is
  accepted by the renderer. A stopped cursor selection retains a pending Stop;
  a new running seek replaces it. See [review and tests](features/section_navigation_stability.md).
- **Live Song repeat edits:** the section-repeat setter holds native ownership
  and render exclusion while publishing the count and updating the corresponding
  SunVox pattern. It restores the elapsed repeat counter after the engine setter,
  which otherwise resets it. No seek/restart is issued: the next boundary uses
  the new count, including when it is below the elapsed repeat. Loop playback
  remains infinite. No FFI state layout changed.
- **Recording deletion:** populated selected cells retain their own sound target
  even when another wrapped waveform covers them; only empty continuation cells
  redirect to a recording anchor. Native pattern reconciliation clears the
  deleted lane's trigger cache. A continuous Song voice resolves through its
  current anchor even when its earlier originating piece has been deleted.
  Copies in other columns/sections retain their own anchors and resource
  references. DEL stays scoped to the current section selection.
- **Live voice volume:** `hypnopitch_cell_velocity` reads resolved cell/sample
  volume under the existing SunVox render exclusion, alongside voice sustain
  checks. The bounded render observer updates the originating voice's velocity
  without restart or a native control lock. Its cached target lives in internal
  pattern state; table/bank writes retain the same render exclusion through
  pattern sync. Current Song anchors supply continuous Sub-tracks voice levels.
- **Live pitch/source cursor:** `hypnopitch_cell_pitch` uses the same read
  ownership and targets the existing voice frequency. Retained pitch state is
  updated so later ticks keep the edit. `sunvox_wrapper_*_source_frame` UI reads
  try native ownership and render exclusion; busy or pending-seek reads return
  -2 without waiting. Sampler cursor reads exclude previews and never mutate canonical
  project state. The existing central Flutter ticker refreshes only waveform
  overlay listeners every third frame; source positions are not serialized.
  Multi-section Sub-tracks geometry is a Flutter projection of the complete
  take's source frames onto Song section/repeat windows. It does not write
  geometry back to native state. Cell pitch gestures expand to source-contiguous
  anchors in the same column, using existing native cell commands and one final
  undo commit. Other columns and disconnected uses of a sample stay independent.
- **Section footer resize:** `table_resize_section(section, action, policy,
  generation)` is a status-returning FFI command run on a Dart worker isolate.
  All actions automatically repartition only Sub-tracks audio; the native policy
  argument is reserved for ABI compatibility and no longer selects behavior.
  Source order/rate and logical tails survive join/split and padding. Flutter's
  header exposes recording modes through inline MODE controls; initial native
  and Dart capture mode is Sub-tracks (2), without changing state-prefix layout.
  Native control ownership pins the source table/bank identities while preparing
  replacement WAVs, unused sampler resources and section events; IO/decoding
  never holds render exclusion. A short render-owned commit publishes the
  prepared assets, bulk row movement, anchors and events together, then records
  one Undo. A cancellation generation is checked before entering that commit;
  failed/cancelled preparation leaves the arrangement/history unchanged. Flutter
  retains its accepted read buffers while busy, blocks competing edits, and
  cancels/drains pending resize work before project teardown. Mic structural
  resize stops transport on successful publication; ordinary cell resize retains
  transport. The command adds exports, not fields to native FFI state prefixes.
- **Undo resources:** project import clears prior history and records the fully
  imported native arrangement as the initial baseline; the first subsequent
  edit therefore has a pre-edit state to restore. Logical sample removal retains a bounded per-slot decoder
  and sampler cache. Reuse requires matching path, ID and engine generation.
  Cold restores prepare audio in idle, logically empty existing slots; the native
  command runs on an isolate worker. Commit permutes owning decoder pointers and
  sampler mappings with bank metadata, table and prepared events under one render
  exclusion. Unavailable staging capacity or failed preparation retains the old
  arrangement and history cursor. Undo availability uses an atomic flags getter.
  Navigation awaits cancellation/completion before freeing project resources.
  Session-only section IDs preserve transport identity across undo; no project
  format or FFI prefix change is needed. Resizing retains the valid step clock;
  removing the playing section restarts its surviving predecessor at step one.
  Restore does not call the region helper that globally cuts held notes.
- **Recording identity on reload:** a bank reload with the same file path and
  sample ID retains existing mic mode, part counts and source metadata. An asset
  replacement does not inherit them. UI recording provenance also follows known
  recording IDs/paths if old mode metadata is missing; that display identity
  never invents a playback mode or changes FFI layouts. Output-mix capture saves
  its recording/checkpoint without automatically modifying the arrangement or
  using the reserved preview slot as a persistent grid target.

Microphone capture storage is a worker resource, not a second project owner.
Audio callbacks append only to bounded SPSC spools; the worker writes temporary
mic/reference files. Duration-sized processing arrays use file-backed scratch
mappings, and cancellation acknowledgement protects their lifetime. Only a
prepared WAV/sample publication changes authoritative project state. Loop Overdub
snapshots source sample identities and revalidates them with the original cells
before committing. Its independent decoders/mix run on the worker; the existing
Loop-boundary hook publishes the prepared fixed-size edit while playback runs.
Flutter owns neither the mix nor the mode setting. No file IO
or mapping allocation is introduced on the audio callback.

This is **not** a claim that the whole application is lock-free or that every
legacy prefix has been converted. Playback/microphone still have legacy
versioned scalar readers that need their own ownership review. The
[microphone handoff](features/microphone_recording_status.md#known-bugs--fixes-deferred-by-user)
records a reproduced worker read of borrowed sample pitch outside native
ownership; the contract above is not yet applied to that path. The user deferred
its fix. Future work should copy the required metadata under short ownership
before using it on a worker. Pattern capacity growth/creation uses render
exclusion during preparation; bulk-edit lock duration and device timing remain
open. The same handoff consolidates the implementation review and safety notes.

### Wired microphone route ownership (November 15)

Route discovery/AVAudioSession configuration runs on the iOS main queue. Output
choice and wired input choice add commands, not native FFI prefix fields. Flutter
only changes routes while stopped and idle; it shuts down the Ready graph before
preparing a replacement. The existing cancellation/drain path still owns busy
teardown. The iOS sink retains its existing 48 kHz hardware-input contract;
unsupported formats fail explicitly. Output mixing uses the hardware output
format. No inference or IO moves into callbacks. Bluetooth category options
remain off. Actual input/output ports are validated before starting the graph.
Android discovery remains on the platform channel; explicit whitelisted device
IDs feed the existing duplex owner and are checked against opened AAudio streams.
No table, bank, undo or project serialization ownership changes.

## Overview

Our audio application requires real-time synchronization between native audio engine state and Flutter UI state. The challenge is to efficiently read changing native state from Dart without blocking the audio thread or causing UI stutters.

## Legacy scalar-prefix example

The following examples explain the existing scalar prefix convention. They are
not a synchronization recipe for new concurrent C++ arrays or pointer views.
Use the guarded read-buffer contract above for table/sample payloads. Matching
versions do not legalize concurrent ordinary C++ reads/writes, serialize writers,
or protect a later pointer dereference.

### 1. **Native Side: Single State + Seqlock Writer**

Each module exposes one authoritative state struct. The first field is a seqlock version used for consistency. Optionally, include pointer “views” to internal arrays for zero‑copy reads.

```c
typedef struct {
    uint32_t version;        // Seqlock version (even=stable, odd=writer)

    // Scalars visible to Flutter
    bool is_playing;
    int current_step;
    int bpm;

    // Optional pointer views for zero‑copy arrays
    int* items_ptr;          // &items_storage[0]

    // Canonical storage
    int items_storage[64];
} StateStruct;

static StateStruct g_state = {0};

static inline void state_write_begin() { g_state.version++; }
static inline void state_write_end()   { g_state.version++; }

static inline void state_update_prefix() {
    // keep prefix fields coherent; set pointer views if any
    g_state.items_ptr = &g_state.items_storage[0];
}

const StateStruct* get_state_ptr() { return &g_state; }
```

**Key Points:**
- One state struct per module (single source of truth)
- Version starts at 0 (even = stable)
- Odd version = writer in progress; matching even versions detect a change only
  within a separately valid reader/writer and lifetime contract
- Wrap visible mutations with `state_write_begin()`/`state_write_end()` and refresh pointer views in `state_update_prefix()` as needed

### 2. **FFI Bindings: Struct Mapping**

Dart FFI structs mirror the native prefix layout exactly (version + scalars + pointer views):

```dart
final class NativeStateStruct extends Struct {
  @Uint32()
  external int version;
  
  @Bool()
  external bool is_playing;
  
  @Int32()
  external int current_step;
  
  @Int32()
  external int bpm;

  external Pointer<Int32> items_ptr; // pointer view
}

class StateBindings {
  late final ffi.Pointer<ffi.NativeFunction<ffi.Pointer<NativeStateStruct> Function()>> _getStatePtr;
  
  ffi.Pointer<NativeStateStruct> getStatePtr() => _getStatePtr.asFunction()();
}
```

### 3. **Flutter Side: Seqlock Reader Pattern**

Flutter uses a retry loop to ensure consistent reads from the single state struct:

```dart
class AppState extends ChangeNotifier {
  // Local state fields
  bool _isPlaying = false;
  int _currentStep = 0;
  int _bpm = 120;
  
  // ValueNotifiers for UI binding
  final ValueNotifier<bool> isPlayingNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<int> currentStepNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> bpmNotifier = ValueNotifier<int>(120);
  
  void syncFromNative() {
    final ptr = _bindings.getStatePtr();
    late final _NativeSnapshot snapshot;
    
    // Seqlock reader pattern
    int tries = 0;
    const maxTries = 3;
    while (true) {
      final v1 = ptr.ref.version;
      if ((v1 & 1) != 0) { // Odd = writer active
        if (++tries >= maxTries) return; // Skip this frame
        continue;
      }
      
      // Legacy scalar reads; this does not itself make payload loads atomic.
      snapshot = _NativeSnapshot(
        isPlaying: ptr.ref.is_playing,
        currentStep: ptr.ref.current_step,
        bpm: ptr.ref.bpm,
      );
      
      final v2 = ptr.ref.version;
      if (v1 == v2) break; // Consistent read
      if (++tries >= maxTries) return;
    }
    
    _updateFromSnapshot(snapshot);
  }
  
  void _updateFromSnapshot(_NativeSnapshot snapshot) {
    bool anyChanged = false;
    
    if (_isPlaying != snapshot.isPlaying) {
      _isPlaying = snapshot.isPlaying;
      isPlayingNotifier.value = snapshot.isPlaying;
      anyChanged = true;
    }
    
    if (_currentStep != snapshot.currentStep) {
      _currentStep = snapshot.currentStep;
      currentStepNotifier.value = snapshot.currentStep;
      anyChanged = true;
    }
    
    if (_bpm != snapshot.bpm) {
      _bpm = snapshot.bpm;
      bpmNotifier.value = snapshot.bpm;
      anyChanged = true;
    }
    
    if (anyChanged) notifyListeners();
  }
}

class _NativeSnapshot {
  final bool isPlaying;
  final int currentStep;
  final int bpm;
  
  const _NativeSnapshot({
    required this.isPlaying,
    required this.currentStep,
    required this.bpm,
  });
}
```

### 4. **Timer Integration**

A high-frequency timer drives the synchronization:

```dart
class TimerState {
  Timer? _timer;
  final AppState _appState;
  
  void start() {
    _timer = Timer.periodic(Duration(milliseconds: 16), (_) {
      _appState.syncFromNative();
    });
  }
  
  void stop() {
    _timer?.cancel();
  }
}
```

## Architecture Benefits

### **Performance**
- **Reusable buffers**: table/bank read storage is allocated once per Dart owner
- **Bounded busy fallback**: retain the previous accepted read when native is busy
- **Efficient diffing**: Only changed fields trigger UI updates
- **Prepared microphone commit**: audio defers instead of waiting for edit ownership

### **Reliability**
- **Consistency**: native ownership protects copied table/bank payloads
- **Graceful degradation**: Retry limit prevents infinite loops
- **Explicit ownership**: shared native data still requires guards and lifetime rules

### **Maintainability**
- **Clear separation**: Native truth, Dart presentation
- **Explicit flow**: Easy to trace data path
- **Type safety**: FFI structs catch layout mismatches

## Implementation Steps

### Microphone-to-cell integration

The current microphone UI follows this pattern too:

- `native/ios_mic_recording.h`: `MicRecordingNativeState` has the versioned FFI prefix,
  borrowed path/error views and canonical callback/worker atomics in one module
  object. A single worker publishes the coherent prefix while running; stopped
  commands publish only when that worker is absent. Audio callbacks never wait
  for the UI or acquire a UI-state writer lock.
- The microphone prefix also exposes `take_start_step`: Loop recording retains
  its original punch-in row while native rotates the cleaned cassette audio to
  that fixed anchor. Later Song sections use their first row. Flutter does not
  infer the saved destination from visual loop wraps.
- Playback voices retain their originating pattern/row in native track state.
  The render observer stops a voice when that cell is deleted/replaced or its
  bank slot is unloaded, without a Flutter timer or a module-wide mute. Cell
  deletion also stops only its matching preview through the existing native
  table command. Sampler velocity smoothing prevents a hard cut click.
- The microphone prefix's `recording_column` fills the existing alignment space
  before the frame counters. The appended `loop_mode` at offset 88 makes the
  current arm64 prefix 96 bytes. Matching commands set canonical native storage
  before capture. Native render hooks
  suppress that track and collect overwritten rows; the cleanup worker prepares
  duration-aware replacement and encoded events. Audio publication validates the
  generation and unchanged section, then copies the prepared cells/sample/events
  under nonblocking guards. It does not call the general table transaction or
  whole-section sync. Flutter never erases cells from playhead notifications.
- `lib/ffi/mic_recording_bindings.dart`: mirrors the native prefix, caches its borrowed
  pointer, groups reads into one bounded three-attempt seqlock read and owns the
  command bindings. Dart does not free native state or its string views.
- `lib/state/sequencer/mic_recording.dart`: holds the UI projection and project-audio
  publication workflow; level/elapsed-time `ValueNotifier`s update the status
  controller independently. Broader listeners are notified only for changed
  control/status fields.
- `TimerState` invokes `syncFromNative()` using `SyncFrequencyPolicy`; microphone
  state has no independent periodic UI poller. Capture cuts and Song section
  boundaries are driven by native audio-clock markers, never by Flutter ticks.

The older scalar native getters remain available to native diagnostic checks;
the normal Flutter UI reads the struct prefix rather than polling those getters.
Cancellation commands return a generation token, and the caller waits for that
generation's non-cancelling state before switching projects or reusing buffers.
On Android, `mic_recording_render_begin()`/`mic_recording_render_end()` cover the
whole SunVox render and microphone capture interval. Cancellation waits for that
interval to finish before acknowledging Ready, and a delayed sample-load result
must match its generation and expected phase before advancing to publication.

For background/navigation teardown on both platforms, the command
`mic_recording_begin_shutdown()` stops input and returns a cancellation generation.
Dart waits asynchronously for that generation's Ready/Off state before calling
the existing final shutdown. The wait retains native buffers through an in-flight
model call; new sequencer project loading waits for the pending shutdown. This
does not move a live native worker past the lifetime of the data it uses.

### Legacy scalar example, continued: define native state
```c
// In your_module.h
typedef struct {
    uint32_t version;          // seqlock prefix
    bool my_field;             // scalars
    int another_field;
    int* items_ptr;            // pointer view
    int items_storage[64];     // storage
} YourStateStruct;

extern const YourStateStruct* your_module_get_state_ptr();
```

### Step 2: Implement Native Writer
```c
// In your_module.c
static YourStateStruct g_state = {0};

static inline void state_write_begin() { g_state.version++; }
static inline void state_write_end()   { g_state.version++; }
static inline void state_update_prefix() { g_state.items_ptr = &g_state.items_storage[0]; }

const YourStateStruct* your_module_get_state_ptr() {
    return &g_state;
}

void update_my_field(bool value) {
    state_write_begin();
    g_state.my_field = value;
    state_write_end();
}
```

### Step 3: Create FFI Bindings
```dart
// In your_module_bindings.dart
final class NativeYourStateStruct extends Struct {
  @Uint32()
  external int version;
  
  @Bool()
  external bool my_field;
  
  @Int32()
  external int another_field;

  external Pointer<Int32> items_ptr;
}

class YourModuleBindings {
  late final _getStatePtr = _lookup<ffi.NativeFunction<ffi.Pointer<NativeYourStateStruct> Function()>>('your_module_get_state_ptr');
  
  ffi.Pointer<NativeYourStateStruct> getStatePtr() => _getStatePtr.asFunction()();
}
```

### Step 4: Implement Flutter State Manager
```dart
// Follow the pattern shown in the Flutter side example above
```

## Best Practices

### **Native Side**
- Keep write sections short to minimize audio thread blocking
- Update state only when values actually change
- Choose native ordering and ownership for every reader/writer; atomic versions
  alone do not protect ordinary payload reads or object lifetime

### **Flutter Side**
- Limit retry attempts to prevent frame drops
- Group related fields in single snapshot read
- Only call `notifyListeners()` once per sync cycle
- Dispose ValueNotifiers properly

### **FFI Bindings**
- Keep struct prefix layouts identical between C and Dart
- Use explicit sized types (@Int32, @Uint32, etc.)
- Validate pointer lifetime management

## Common Pitfalls

1. **Struct layout mismatch**: Use `@pragma('vm:ffi:struct-fields')` for verification
2. **Infinite retry loops**: Always set maxTries limit
3. **Memory leaks**: free Dart-owned read buffers, never borrowed canonical pointers
4. **Race conditions**: version checking is not native writer serialization or
   resource-lifetime protection
5. **UI stutters**: Batch multiple field updates in single notifyListeners() call

## Performance Characteristics

- **Read latency**: depends on payload size and native ownership availability;
  normal table/bank UI reads return immediately if ownership is busy
- **Memory overhead**: reusable table/bank buffers per Dart owner
- **CPU usage**: accepted versions/dirty epochs skip unchanged projection work
- **Scalability**: Linear with number of state fields

Measure render exclusion on target devices; host correctness checks and finite
array bounds do not establish a phone audio deadline.
