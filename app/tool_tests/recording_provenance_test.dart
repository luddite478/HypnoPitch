import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/conversion_library.dart';
import 'package:hypnopitch/ffi/playback_bindings.dart';
import 'package:hypnopitch/ffi/sample_bank_bindings.dart';
import 'package:hypnopitch/state/sequencer/recording.dart';

class _Bindings extends Fake implements PlaybackBindings {
  int starts = 0, stops = 0;
  @override
  int Function(ffi.Pointer<ffi.Char>) get recordingStart => (_) {
        starts++;
        return 0;
      };
  @override
  void Function() get recordingStop => () => stops++;
}

class _NoConversion extends Fake implements ConversionLibrary {
  @override
  bool get isLoaded => false;
  @override
  void initialize() {}
  @override
  String get loadError => 'Conversion disabled in this capture-lifecycle test';
}

class _Table {
  int get totalLayers => 5;
  final edits = <String>[];
  int getSectionStartStep(int section) => section * 64;
  List<int> getVisibleCols(int layer) => [16, 17, 18, 19];
  int findFirstFreeColInLayerAtStep(int step, int layer) => 16;
  void clearCell(int row, int col, {bool undoRecord = true}) =>
      edits.add('clear:$row:$col');
  void setCell(int row, int col, int slot, double volume, double pitch,
          {bool undoRecord = true}) =>
      edits.add('place:$row:$col:$slot');
}

class _Playback {
  int get currentSection => 1;
}

class _Bank {
  int loads = 0;
  Future<bool> loadRecordedAudio(int slot, String path,
      {String? displayName}) async {
    loads++;
    return true;
  }
}

void main() {
  test(
      'recording identity survives absent mode metadata without tagging normal samples',
      () {
    SampleData sample({String? id, String? path, int mode = -1}) => SampleData(
        loaded: true,
        volume: 1,
        pitch: 1,
        isProcessing: false,
        id: id,
        filePath: path,
        micMode: mode);
    expect(sample(mode: 2).isRecording, isTrue);
    expect(sample(id: 'project_mic_mic_rec_25').isRecording, isTrue);
    expect(sample(id: 'recording_1794611683295').isRecording, isTrue);
    expect(sample(path: '/project/Microphone/take.wav').isRecording, isTrue);
    expect(
        sample(path: '/app/Documents/recordings/song.mp3').isRecording, isTrue);
    expect(
        sample(id: 'builtin.drums.kick', path: '/cache/kick.wav').isRecording,
        isFalse);
    expect(
        sample(id: 'custom.sample', path: '/project/imported.wav').isRecording,
        isFalse);
  });

  test(
      'stopping a full-song recording saves it without loading or editing layer E',
      () async {
    final directory = Directory.systemTemp.createTempSync('fullmix-list-only-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/song.wav')
      ..writeAsBytesSync([1, 2, 3]);
    final bindings = _Bindings(), bank = _Bank(), table = _Table();
    final state =
        RecordingState(playback: bindings, conversion: _NoConversion());
    addTearDown(state.dispose);
    state.setDependencies(
        playbackState: _Playback(), tableState: table, sampleBankState: bank);
    var saves = 0;
    state.setOnRecordingComplete(() async {
      saves++;
    });
    expect(await state.startRecording(outputPath: file.path), isTrue);
    expect(await state.stopRecording(), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(bindings.starts, 1);
    expect(bindings.stops, 1);
    expect(saves, 1);
    expect(state.localRecordings, [file.path]);
    expect(table.edits, isEmpty);
    expect(bank.loads, 0);
    expect(file.existsSync(), isTrue);
  });
}
