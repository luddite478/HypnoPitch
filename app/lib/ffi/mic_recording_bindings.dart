import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';

import 'native_library.dart';

/// Exact prefix of MicRecordingNativeState in native/ios_mic_recording.h.
final class NativeMicRecordingState extends ffi.Struct {
  @ffi.Uint32()
  external int version;
  @ffi.Int32()
  external int phase;
  @ffi.Float()
  external double level;
  @ffi.Float()
  external double seconds;
  @ffi.Int32()
  external int progress;
  @ffi.Int32()
  external int model;
  @ffi.Int32()
  external int input;
  @ffi.Int32()
  external int backingDb;
  @ffi.Int32()
  external int calibrating;
  @ffi.Int32()
  external int takeSection;
  @ffi.Int32()
  external int takeStartStep;
  @ffi.Int32()
  external int recordingColumn;
  @ffi.Uint64()
  external int renderedFrames;
  @ffi.Uint64()
  external int inputFrames;
  @ffi.Uint32()
  external int availableModels;
  @ffi.Uint32()
  external int generation;
  external ffi.Pointer<Utf8> takePath;
  external ffi.Pointer<Utf8> error;
  @ffi.Int32()
  external int loopMode;
}

class MicRecordingSnapshot {
  final int phase, progress, model, input, backingDb, takeSection;
  final int renderedFrames, inputFrames, availableModels;
  final int generation;
  final int takeStartStep;
  final int recordingColumn;
  final int loopMode;
  final double level, seconds;
  final bool calibrating;
  final String takePath, error;

  const MicRecordingSnapshot({
    required this.phase,
    required this.progress,
    required this.model,
    required this.input,
    required this.backingDb,
    required this.takeSection,
    this.takeStartStep = -1,
    this.recordingColumn = -1,
    this.loopMode = 2,
    required this.renderedFrames,
    required this.inputFrames,
    required this.availableModels,
    required this.generation,
    required this.level,
    required this.seconds,
    required this.calibrating,
    required this.takePath,
    required this.error,
  });

  /// Bounded seqlock read. Pointer views are borrowed; Dart never frees them.
  static MicRecordingSnapshot? read(
      ffi.Pointer<NativeMicRecordingState> pointer) {
    if (pointer == ffi.nullptr) return null;
    for (var attempt = 0; attempt < 3; attempt++) {
      final first = pointer.ref.version;
      if (first.isOdd) continue;
      final native = pointer.ref;
      final snapshot = MicRecordingSnapshot(
        phase: native.phase,
        progress: native.progress,
        model: native.model,
        loopMode: native.loopMode,
        input: native.input,
        backingDb: native.backingDb,
        takeSection: native.takeSection,
        takeStartStep: native.takeStartStep,
        recordingColumn: native.recordingColumn,
        renderedFrames: native.renderedFrames,
        inputFrames: native.inputFrames,
        availableModels: native.availableModels,
        generation: native.generation,
        level: native.level,
        seconds: native.seconds,
        calibrating: native.calibrating != 0,
        takePath: native.phase == 4 && native.takePath != ffi.nullptr
            ? native.takePath.toDartString()
            : '',
        error: native.phase == 8 && native.error != ffi.nullptr
            ? native.error.toDartString()
            : '',
      );
      if (first == pointer.ref.version) return snapshot;
    }
    return null;
  }
}

/// Commands write native state; UI reads its versioned prefix via readState().
class MicRecordingBindings {
  final _lib = NativeLibrary.instance;
  late final _state = _lib.lookupFunction<
      ffi.Pointer<NativeMicRecordingState> Function(),
      ffi.Pointer<NativeMicRecordingState>
          Function()>('mic_recording_get_state_ptr');
  late final _statePointer = _state();
  late final prepare =
      _lib.lookupFunction<ffi.Int32 Function(), int Function()>(
          'mic_recording_prepare');
  late final start = _lib.lookupFunction<ffi.Int32 Function(ffi.Pointer<Utf8>),
      int Function(ffi.Pointer<Utf8>)>('mic_recording_start');
  late final startLoop = _lib.lookupFunction<
      ffi.Int32 Function(ffi.Pointer<Utf8>),
      int Function(ffi.Pointer<Utf8>)>('mic_recording_start_loop');
  late final startSong = _lib.lookupFunction<
      ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Int32),
      int Function(ffi.Pointer<Utf8>, int)>('mic_recording_start_song');
  late final setTargetColumn =
      _lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
          'mic_recording_set_target_column');
  late final setBackingDb =
      _lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
          'mic_recording_set_backing_db');
  late final setModel =
      _lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
          'mic_recording_set_model');
  late final setLoopMode =
      _lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
          'mic_recording_set_loop_mode');
  late final subtrackLap =
      _lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
          'sunvox_wrapper_get_subtrack_lap');
  late final setModelDirectory = _lib.lookupFunction<
      ffi.Int32 Function(ffi.Pointer<Utf8>),
      int Function(ffi.Pointer<Utf8>)>('mic_recording_set_model_directory');
  late final setAndroidBuiltinDevices = _lib.lookupFunction<
      ffi.Int32 Function(ffi.Int32, ffi.Int32),
      int Function(int, int)>('playback_set_builtin_mic_devices');
  late final routeAvailability =
      _lib.lookupFunction<ffi.Int32 Function(), int Function()>(
          'mic_recording_route_availability');
  late final setOutput =
      _lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
          'mic_recording_set_output');
  late final setInput =
      _lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
          'mic_recording_set_input');
  late final stop = _lib.lookupFunction<ffi.Void Function(), void Function()>(
      'mic_recording_stop');
  late final cancel =
      _lib.lookupFunction<ffi.Uint32 Function(), int Function()>(
          'mic_recording_cancel');
  late final beginShutdown =
      _lib.lookupFunction<ffi.Uint32 Function(), int Function()>(
          'mic_recording_begin_shutdown');
  late final shutdown =
      _lib.lookupFunction<ffi.Void Function(), void Function()>(
          'mic_recording_shutdown');
  late final acknowledge =
      _lib.lookupFunction<ffi.Int32 Function(), int Function()>(
          'mic_recording_acknowledge');
  late final publish = _lib.lookupFunction<
      ffi.Int32 Function(ffi.Int32, ffi.Int32, ffi.Int32, ffi.Pointer<Utf8>,
          ffi.Pointer<Utf8>),
      int Function(int, int, int, ffi.Pointer<Utf8>,
          ffi.Pointer<Utf8>)>('mic_recording_publish');

  MicRecordingSnapshot? readState() => MicRecordingSnapshot.read(_statePointer);
}
