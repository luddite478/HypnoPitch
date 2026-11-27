import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/ffi/mic_recording_bindings.dart';
import 'package:hypnopitch/ffi/table_bindings.dart';
import 'package:hypnopitch/state/sequencer/edit.dart';
import 'package:hypnopitch/state/sequencer/mic_recording.dart';
import 'package:hypnopitch/state/sequencer/playback.dart';
import 'package:hypnopitch/state/sequencer/sample_bank.dart';
import 'package:hypnopitch/state/sequencer/table.dart';

class _Bindings extends Fake implements MicRecordingBindings {
  int phase = 1, calls = 0, stops = 0, shutdowns = 0;
  int generation = 0;
  int loopMode = 0; // Existing cases exercise Overwrite explicitly.
  @override
  int Function() get routeAvailability => () => 3;
  @override
  int Function(int) get subtrackLap => (_) => 0;
  bool deferCancellation = false;
  bool deferReady = false;
  int acknowledgements = 0;
  @override
  int Function() get acknowledge => () {
        acknowledgements++;
        return phase = deferReady ? 7 : 1;
      };
  int? section, publishedPhase, publishedStep, publishedCol;
  int takeStartStep = -1;
  int targetColumn = -1;
  @override
  int Function(int) get setTargetColumn => (col) {
        targetColumn = col;
        return 0;
      };
  String takePath = '';
  String? publishedPath, publishedId;
  @override
  MicRecordingSnapshot readState() => MicRecordingSnapshot(
        phase: publishedPhase ?? phase,
        loopMode: loopMode,
        progress: 0,
        model: 2,
        input: 0,
        backingDb: 0,
        takeSection: -1,
        takeStartStep: takeStartStep,
        renderedFrames: 10000,
        inputFrames: 10000,
        availableModels: 516,
        generation: generation,
        level: 0,
        seconds: 0,
        calibrating: false,
        takePath: takePath,
        error: '',
      );
  @override
  int Function(ffi.Pointer<Utf8>) get start => (_) {
        calls++;
        phase = 2;
        return 0;
      };
  @override
  int Function(ffi.Pointer<Utf8>) get startLoop => start;
  @override
  void Function() get stop => () {
        stops++;
      };
  @override
  int Function(ffi.Pointer<Utf8>, int) get startSong => (_, value) {
        section = value;
        calls++;
        phase = 2;
        return 0;
      };
  @override
  int Function(int, int, int, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>)
      get publish => (_, step, col, path, id) {
            publishedStep = step;
            publishedCol = col;
            publishedPath = path.toDartString();
            publishedId = id.toDartString();
            phase = 5;
            return 0;
          };
  @override
  int Function() get cancel => () {
        phase = deferCancellation ? 9 : 1;
        publishedPhase = null;
        return ++generation;
      };
  @override
  int Function() get beginShutdown => cancel;
  @override
  void Function() get shutdown => () {
        shutdowns++;
        phase = 0;
      };
}

class _Playback extends Fake implements PlaybackState {
  @override
  final isPlayingNotifier = ValueNotifier(true);
  @override
  final currentStepNotifier = ValueNotifier(0);
  @override
  int get currentStep => currentStepNotifier.value;
  @override
  bool get isPlaying => isPlayingNotifier.value;
  @override
  bool songMode = false;
  @override
  int currentSection = 0;
  @override
  int get currentSectionLoop => 0;
  @override
  int get bpm => 120;
  @override
  int getSectionLoopsNum(int section) => 2;
  int starts = 0;
  @override
  void start() {
    starts++;
    isPlayingNotifier.value = true;
  }

  @override
  void stop() {
    isPlayingNotifier.value = false;
  }
}

class _Table extends Fake implements TableState {
  @override
  void syncTableState() {}
  final cell = calloc<Cell>();
  final otherCells = <int, ffi.Pointer<Cell>>{};
  _Table() {
    cell.ref.sample_slot = -1;
  }
  @override
  int uiSelectedSection = 0;
  @override
  int get sectionsCount => 3;
  @override
  int get maxCols => 4;
  @override
  int getLayerStartCol([int? layer]) => 0;
  @override
  List<int> getVisibleCols([int? layer]) => [0, 1, 2, 3];
  @override
  int getSectionStartStep([int? section]) => (section ?? 0) * 16;
  @override
  int getSectionStepCount([int? section]) => 16;
  @override
  ffi.Pointer<Cell> getCellPointer(int step, int col) {
    if (step == 0 && col == 0) return cell;
    return otherCells.putIfAbsent(step * 4 + col, () {
      final pointer = calloc<Cell>();
      pointer.ref.sample_slot = -1;
      return pointer;
    });
  }
}

class _Edit extends Fake with ChangeNotifier implements EditState {
  @override
  ({int column, int startRow, int endRow})? get micLaneSelection => null;
  int step = 7, col = 0;
  bool selected = true;
  void clear() {
    selected = false;
    notifyListeners();
  }

  @override
  Set<int> get selectedCells => selected ? {step * 4 + col} : {};
  @override
  List<({int step, int col})> getSelectedAbsoluteCells() =>
      selected ? [(step: step, col: col)] : [];
  @override
  void selectMicLane(int column, int startRow, int endRow,
      {List<({int startRow, int endRow})>? ranges, int? anchorRow}) {
    selectSingleCell(startRow * 4 + column);
  }

  @override
  void selectSingleCell(int index) {
    step = index ~/ 4;
    col = index % 4;
    selected = true;
    notifyListeners();
  }
}

class _Samples extends Fake implements SampleBankState {
  final loaded = <int>{};
  final reusable = <int>{};
  final released = <int>[];
  @override
  bool releaseUnusedMicSlot(int slot) {
    if (!reusable.contains(slot)) return false;
    loaded.remove(slot);
    released.add(slot);
    return true;
  }

  @override
  void syncSampleBankState() {}
  @override
  bool isSlotLoaded(int slot) => loaded.contains(slot);
}

void main() {
  late _Bindings bindings;
  late _Playback playback;
  late _Table table;
  late _Samples samples;
  late _Edit edit;
  late MicRecordingState mic;
  var micDisposed = false;
  var undoRecords = 0;
  Future<Directory> Function()? directory;
  setUp(() async {
    bindings = _Bindings();
    playback = _Playback();
    table = _Table();
    samples = _Samples();
    edit = _Edit();
    directory = null;
    micDisposed = false;
    undoRecords = 0;
  });
  Future<void> create() async {
    mic = MicRecordingState(
        table: table,
        playback: playback,
        samples: samples,
        edit: edit,
        bindings: bindings,
        recordUndo: () => undoRecords++,
        recordingPath: (folder) => Future.value('${folder.path}/mic_rec_0.wav'),
        documentsDirectory: () =>
            directory?.call() ?? Future.value(Directory('/tmp')));
    mic.syncFromNative();
    await mic.selectMicrophoneMode();
    addTearDown(() async {
      bindings.deferCancellation = false;
      if (bindings.phase == 9) bindings.phase = 1;
      await MicRecordingState.waitForShutdown();
      if (!micDisposed) {
        await mic.suspend();
        mic.dispose();
      }
      playback.isPlayingNotifier.dispose();
      playback.currentStepNotifier.dispose();
      calloc.free(table.cell);
      for (final pointer in table.otherCells.values) {
        calloc.free(pointer);
      }
      edit.dispose();
    });
  }

  test(
      'audio routes reject playback and recording edits and keep unavailable devices out',
      () async {
    await create();
    mic.phase = 0;
    await mic.refreshAudioRoutes();
    expect(mic.wiredInputAvailable, isTrue);
    expect(mic.wiredOutputAvailable, isTrue);
    await mic.setAudioRoute(input: true, output: true);
    expect(mic.wiredInput, isFalse); // Playback is running.
    playback.stop();
    mic.phase = 8;
    final shutdownsBeforeRetry = bindings.shutdowns;
    await mic.setAudioRoute(input: true, output: true);
    expect(bindings.shutdowns, greaterThan(shutdownsBeforeRetry));
    expect(mic.wiredInput, isTrue);
    expect(mic.wiredOutput, isTrue);
    mic.phase = 2;
    await mic.setAudioRoute(input: false, output: false);
    expect(mic.wiredInput, isTrue); // An active take keeps its devices.
    mic.phase = 0;
    await mic.setAudioRoute(input: false, output: false);
    mic.routeAvailability = 0;
    await mic.setAudioRoute(input: true, output: true);
    expect(mic.wiredInput, isFalse);
    expect(mic.wiredOutput, isFalse);
  });

  test('publication waits for callback release before consuming queued Play',
      () async {
    await create();
    playback.isPlayingNotifier.value = false;
    bindings.deferReady = true;
    mic.phase = 6;
    expect(await mic.startPlayback(), isFalse);
    final starts = playback.starts;
    bindings.phase = 7;
    mic.syncFromNative();
    expect(mic.phase, 7);
    expect(playback.starts, starts);
    mic.syncFromNative();
    expect(undoRecords, 1);
    expect(bindings.acknowledgements, 1);
    bindings.phase = 1;
    mic.syncFromNative();
    expect(mic.phase, 1);
    expect(playback.starts, starts + 1);
    mic.syncFromNative();
    expect(playback.starts, starts + 1);
  });

  test(
      'SAMPLE and MIC reuse the prepared graph until another recorder needs it',
      () async {
    await create();
    expect(mic.enabled, isTrue);
    playback.isPlayingNotifier.value = false;
    mic.selectSampleMode();
    expect(mic.microphoneMode, isFalse);
    expect(mic.enabled, isTrue);
    expect(bindings.shutdowns, 0);

    playback.isPlayingNotifier.value = true;
    playback.isPlayingNotifier.value = false;
    expect(bindings.shutdowns, 0);
    await mic.selectMicrophoneMode();
    expect(mic.microphoneMode, isTrue);
    expect(mic.armed, isFalse);
    expect(bindings.shutdowns, 0);

    expect(mic.releasePreparedGraph(), isTrue);
    expect(mic.microphoneMode, isFalse);
    expect(mic.enabled, isFalse);
    expect(bindings.shutdowns, 1);
  });
  test('background suspension releases a graph retained in SAMPLE mode',
      () async {
    await create();
    mic.selectSampleMode();
    await mic.suspend();
    expect(mic.enabled, isFalse);
    expect(bindings.shutdowns, 1);
  });

  test('suspension cancels asynchronously before shutting down native audio',
      () async {
    await create();
    bindings.phase = 3;
    mic.syncFromNative();
    bindings.deferCancellation = true;
    final pending = mic.suspend();
    expect(mic.busy, isTrue);
    expect(mic.transportBlocked, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(bindings.phase, 9);
    expect(bindings.shutdowns, 0);
    expect(identical(mic.suspend(), pending), isTrue);

    // Native acknowledges only after its model call and callbacks stop using
    // project data. Flutter's event loop remains free during that wait.
    bindings.phase = 1;
    await pending;
    expect(bindings.shutdowns, 1);
    expect(mic.phase, 0);
    expect(mic.busy, isFalse);
    expect(mic.microphoneMode, isTrue);
  });

  test('disposal retains the native worker until cancellation is acknowledged',
      () async {
    await create();
    bindings.phase = 3;
    mic.syncFromNative();
    bindings.deferCancellation = true;
    mic.dispose();
    micDisposed = true;
    final pending = MicRecordingState.waitForShutdown();
    var released = false;
    MicRecordingState.waitForShutdown().then((_) => released = true);
    await Future<void>.delayed(Duration.zero);
    expect(released, isFalse);
    expect(bindings.shutdowns, 0);
    bindings.phase = 1;
    await pending;
    await MicRecordingState.waitForShutdown();
    expect(released, isTrue);
    expect(bindings.shutdowns, 1);
  });

  test('Sub-tracks can start live with the new native default', () async {
    bindings.loopMode = 2;
    await create();
    expect(mic.loopMode, 2);
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    expect(bindings.calls, 1);
    expect(mic.gridFillForSection(0)!.isSubtracks, isTrue);
    expect(playback.starts, 0);
  });
  test(
      'REC during playback starts capture without starting or seeking transport',
      () async {
    await create();
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    expect(bindings.calls, 1);
    expect(mic.recording, isTrue);
    expect(mic.armed, isTrue);
    expect(playback.starts, 0);
    expect(mic.targetStep, 0);
  });
  test(
      'REC stays latched through capture, then turns off without stopping transport',
      () async {
    await create();
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    expect(mic.armed, isTrue);
    mic.toggleArmed();
    expect(mic.armed, isFalse);
    expect(bindings.stops, 1);
    expect(playback.isPlaying, isTrue);
    expect(playback.starts, 0);
  });
  test('native processing failure never leaves an empty status message',
      () async {
    await create();
    bindings.publishedPhase = 8;
    mic.syncFromNative();
    expect(mic.message, contains('Could not finish'));
    expect(mic.busy, isFalse);
  });
  test('grid fill follows the playhead and survives a delayed native prefix',
      () async {
    await create();
    expect(mic.gridFillForSection(0), isNull);
    bindings.publishedPhase = 1;
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    mic.syncFromNative();
    final fill = mic.gridFillForSection(0)!;
    expect(fill.startStep, 0);
    expect(fill.col, 0);
    expect(fill.sampleSlot, 0);
    playback.currentStepNotifier.value = 3;
    final advanced = mic.gridFillForSection(0)!;
    expect(advanced.isTrail(3, 0, 3), isTrue);
    expect(advanced.isTrail(4, 0, 3), isFalse);
    expect(mic.gridFillForSection(1), isNull);
    expect(table.cell.ref.sample_slot,
        -1); // preview does not create extra samples
    bindings.publishedPhase = null;
    mic.syncFromNative();
    expect(mic.armed, isTrue);
    mic.toggleArmed();
    expect(mic.gridFillForSection(0), isNull);
  });
  test('a full bank reuses an unused Mic cache slot for the next take',
      () async {
    samples.loaded.addAll(List.generate(SampleBankState.previewSlot, (i) => i));
    samples.reusable.add(1);
    await create();
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    expect(bindings.calls, 1);
    expect(samples.released, [1]);
    expect(mic.gridFillForSection(0)!.sampleSlot, 1);
    expect(table.cell.ref.sample_slot, -1);
  });
  test('live REC stays anchored and fills its circular path across a wrap',
      () async {
    playback.currentStepNotifier.value = 12;
    await create();
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    var fill = mic.gridFillForSection(0)!;
    expect(mic.targetStep, 12);
    expect(fill.startStep, 12);
    expect(fill.isStart(12, 0), isTrue);
    expect(fill.isTrail(8, 0, 12), isFalse);
    playback.currentStepNotifier.value = 13;
    fill = mic.gridFillForSection(0)!;
    expect(fill.isTrail(13, 0, 13), isTrue);
    expect(fill.isTrail(14, 0, 13), isFalse);
    playback.currentStepNotifier.value = 0;
    fill = mic.gridFillForSection(0)!;
    expect(mic.targetStep, 12);
    expect(fill.startStep, 12);
    expect(fill.isStart(12, 0), isTrue);
    expect(fill.isTrail(15, 0, 0), isTrue);
    expect(fill.isTrail(0, 0, 0), isTrue);
    expect(fill.isTrail(1, 0, 0), isFalse);
    playback.currentStepNotifier.value = 1;
    fill = mic.gridFillForSection(0)!;
    expect(fill.isTrail(1, 0, 1), isTrue);
    playback.currentStepNotifier.value = 12;
    playback.currentStepNotifier.value = 0;
    fill = mic.gridFillForSection(0)!;
    expect(fill.startStep, 12);
    expect(fill.isTrail(6, 0, 0), isTrue);
  });
  test(
      'completed audio is published as a private project asset without a take-library copy',
      () async {
    final folder = await Directory.systemTemp.createTemp('mic-project-test-');
    addTearDown(() => folder.delete(recursive: true));
    final audio = File('${folder.path}/Mic_123.wav');
    await audio.writeAsBytes([1, 2, 3]);
    await create();
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    bindings.takePath = audio.path;
    bindings.phase = 4;
    mic.syncFromNative();
    await Future<void>.delayed(Duration.zero);
    expect(bindings.publishedPath, audio.path);
    expect(bindings.publishedId, 'project_mic_Mic_123.wav');
    expect(await audio.readAsBytes(), [1, 2, 3]);
  });
  test('stopped REC still arms the next Play and records once', () async {
    playback.isPlayingNotifier.value = false;
    await create();
    mic.toggleArmed();
    expect(mic.armed, isTrue);
    expect(bindings.calls, 0);
    expect(await mic.startPlayback(), isTrue);
    expect(bindings.calls, 1);
    expect(playback.starts, 1);
    expect(mic.targetStep, 0); // tapped row 7 does not set the recording start
  });
  test(
      'turning REC off during stopped pre-roll cancels without starting playback',
      () async {
    playback.isPlayingNotifier.value = false;
    await create();
    mic.toggleArmed();
    final pending = mic.startPlayback();
    await Future<void>.delayed(Duration.zero);
    expect(mic.recording, isTrue);
    mic.toggleArmed();
    expect(await pending, isFalse);
    expect(mic.armed, isFalse);
    expect(playback.starts, 0);
  });
  test('Song live REC reserves from the current section after async setup',
      () async {
    final pending = Completer<Directory>();
    directory = () => pending.future;
    playback.songMode = true;
    await create();
    mic.toggleArmed();
    playback.currentSection = table.uiSelectedSection = 1;
    playback.currentStepNotifier.value = 21;
    pending.complete(Directory('/tmp'));
    await Future<void>.delayed(Duration.zero);
    expect(bindings.calls, 1);
    expect(bindings.section, 1);
    expect(mic.targetStep, 21);
    expect(mic.gridFillForSection(1)!.startStep, 21);
    expect(playback.starts, 0);
  });
  test('Stop during live REC setup never restarts playback or starts a take',
      () async {
    final pending = Completer<Directory>();
    directory = () => pending.future;
    await create();
    mic.toggleArmed();
    playback.isPlayingNotifier.value = false;
    pending.complete(Directory('/tmp'));
    await Future<void>.delayed(Duration.zero);
    expect(bindings.calls, 0);
    expect(playback.starts, 0);
    expect(mic.busy, isFalse);
    expect(mic.message, contains('Playback stopped'));
  });
  test('repeated REC taps while starting create only one capture', () async {
    final pending = Completer<Directory>();
    directory = () => pending.future;
    await create();
    mic.toggleArmed();
    mic.toggleArmed();
    mic.toggleArmed();
    pending.complete(Directory('/tmp'));
    await Future<void>.delayed(Duration.zero);
    expect(bindings.calls, 1);
    expect(playback.starts, 0);
  });
  test('column selection ignores the tapped row and live browsing section',
      () async {
    playback.currentStepNotifier.value = 10;
    table.uiSelectedSection = 2;
    await create();
    mic.selectColumn(2, row: 7);
    expect(edit.step, 0);
    expect(edit.col, 2);
    expect(mic.selectedColumn, 2);
    expect(mic.canRecord, isTrue);
    mic.toggleArmed();
    await Future<void>.delayed(Duration.zero);
    expect(mic.targetStep, 10);
    expect(mic.targetCol, 2);
    expect(bindings.targetColumn, 2);
    expect(mic.gridFillForSection(0)!.col, 2);
    mic.selectColumn(1); // capture keeps its destination locked
    expect(mic.selectedColumn, 2);
  });
  test(
      'MIC selection clears with editor selection and SAMPLE restores cell mode',
      () async {
    await create();
    expect(mic.selectedColumn, 0);
    edit.clear();
    expect(mic.selectedColumn, isNull);
    expect(mic.canRecord, isFalse);
    mic.selectColumn(3);
    expect(mic.selectedColumn, 3);
    mic.selectSampleMode();
    expect(mic.selectedColumn, isNull);
  });
  for (final savedStep in [12]) {
    test('native interval places saved audio at row $savedStep in its column',
        () async {
      playback.currentStepNotifier.value = 12;
      table.getCellPointer(0, 0).ref.sample_slot = 5;
      table.getCellPointer(12, 0).ref.sample_slot = 6;
      await create();
      mic.toggleArmed();
      await Future<void>.delayed(Duration.zero);
      bindings.takeStartStep = savedStep;
      bindings.takePath = '/tmp/Mic_interval_$savedStep.wav';
      bindings.phase = 4;
      mic.syncFromNative();
      await Future<void>.delayed(Duration.zero);
      expect(bindings.publishedStep, savedStep);
      expect(bindings.publishedCol, 0);
    });
  }
}
