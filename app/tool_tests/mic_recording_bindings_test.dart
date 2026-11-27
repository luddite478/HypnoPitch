import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/ffi/mic_recording_bindings.dart';
import 'package:hypnopitch/ffi/table_bindings.dart';

void main() {
  test('FFI prefix and cell stride match the native arm64 layout', () {
    expect(ffi.sizeOf<NativeMicRecordingState>(), 96);
    expect(ffi.sizeOf<Cell>(), 36);
  });

  test('seqlock reads the coherent state and copies borrowed string views', () {
    final pointer = calloc<NativeMicRecordingState>();
    final path = '/local/Mic_section_3.wav'.toNativeUtf8();
    final error = 'Input interrupted'.toNativeUtf8();
    addTearDown(() {
      calloc.free(pointer);
      calloc.free(path);
      calloc.free(error);
    });
    pointer.ref
      ..version = 2
      ..phase = 4
      ..model = 9
      ..loopMode = 1
      ..takeSection = 2
      ..takeStartStep = 37
      ..recordingColumn = 5
      ..generation = 7
      ..seconds = 8
      ..availableModels = (1 << 2) | (1 << 9)
      ..takePath = path
      ..error = error;
    final snapshot = MicRecordingSnapshot.read(pointer)!;
    expect(snapshot.phase, 4);
    expect(snapshot.model, 9);
    expect(snapshot.loopMode, 1);
    expect(snapshot.takeSection, 2);
    expect(snapshot.takeStartStep, 37);
    expect(snapshot.recordingColumn, 5);
    expect(snapshot.generation, 7);
    expect(snapshot.availableModels, 516);
    expect(snapshot.takePath, '/local/Mic_section_3.wav');
    expect(snapshot.error, isEmpty);
    pointer.ref
      ..version = 4
      ..phase = 8;
    expect(MicRecordingSnapshot.read(pointer)!.error, 'Input interrupted');
    expect(snapshot.phase, 4); // prior UI snapshot is immutable
  });

  test('busy writer and null state skip a frame with bounded retries', () {
    final pointer = calloc<NativeMicRecordingState>();
    addTearDown(() => calloc.free(pointer));
    pointer.ref.version = 3;
    expect(MicRecordingSnapshot.read(pointer), isNull);
    expect(MicRecordingSnapshot.read(ffi.nullptr), isNull);
  });
}
