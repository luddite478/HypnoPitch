import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../ffi/mic_recording_bindings.dart';
import '../../ffi/undo_redo_bindings.dart';
import 'edit.dart';
import 'playback.dart';
import 'sample_bank.dart';
import 'table.dart';
import 'mic_recording_transport.dart';
import 'mic_recording_plan.dart';
import 'mic_recording_grid_fill.dart';

int _prepareMicAudio() => MicRecordingBindings().prepare();

const _androidModelHashes = <String, String>{
  'dtln_aec_512_1.tflite':
      '569f7c3cfac96b1e093229c3ca10b5d892f5b1906105b644e457f8245b4f7383',
  'dtln_aec_512_2.tflite':
      'fb423d867ab25d5f4716bd369c7126b6c84926175c019b832e71bf21de0e9907',
  'localvqe14_frontend.f32':
      '876b2e08d9c49f7eb70083a370efedb7fca869e9dc9745486aaa90c4d31ca26c',
  'nkf_gain.onnx':
      '10561e902c86fbee6484a8260e0fe0d6dc67629dc1ea7b47ac0240a88d3f11e8',
  'UVR-MDX-NET-Voc_FT.onnx':
      '534b2070fcc7df514b13ef660dc8cbb328679c2374d04354a5c42bb14ecce111',
};

Future<Directory> _installAndroidMicModels() async {
  final path = await const MethodChannel('hypnopitch/microphone')
      .invokeMethod<String>('prepareModels', _androidModelHashes);
  if (path == null)
    throw StateError('Android microphone models are unavailable.');
  return Directory(path);
}

/// Microphone-to-cell capture. Native audio callbacks own cuts and publication.
class MicRecordingState extends ChangeNotifier {
  // The native recorder is shared across screen instances. A new project must
  // not replace its table/sample resources while the old worker is cancelling.
  static Future<void> _pendingShutdown = Future<void>.value();
  static Future<void> waitForShutdown() => _pendingShutdown;

  final TableState table;
  final PlaybackState playback;
  final SampleBankState samples;
  final EditState edit;
  final MicRecordingBindings _bindings;
  final Future<Directory> Function() _documentsDirectory;
  final Future<String> Function(Directory) _recordingPath;
  final void Function() _recordUndo;
  MicRecordingSnapshot? _nativeSnapshot;
  String? _lastPublishedPath;
  bool _acknowledged = false;
  bool _awaitingReadyAfterPublish = false;
  int _cancellationGeneration = 0;
  Future<void>? _suspending;
  Completer<void>? _preparationDone;
  final ValueNotifier<int> phaseNotifier = ValueNotifier(0);
  final ValueNotifier<double> levelNotifier = ValueNotifier(0);
  final ValueNotifier<double> secondsNotifier = ValueNotifier(0);

  int _state() => _bindings.readState()?.phase ?? phase;
  String get _nativeError {
    final error = _bindings.readState()?.error;
    return error == null || error.isEmpty
        ? 'Microphone operation failed.'
        : error;
  }

  bool _awaitingCapturePrefix = false;
  bool _disposed = false,
      _preparing = false,
      _publishing = false,
      _starting = false;
  int phase = 0, _generation = 0;
  int? _activeTakeLoopMode;
  int processingProgress = 0;
  double level = 0, seconds = 0;
  int backingDb = 0;
  bool wiredInput = false, wiredOutput = false;
  bool _routeChosen = false;
  int routeAvailability = 0;
  bool get wiredInputAvailable =>
      Platform.isIOS || (routeAvailability & 1) != 0;
  // iOS exposes only the active output, not all connected outputs. A speaker
  // override hides Lightning/USB headphones. Allow an explicit wired attempt;
  // native preparation clears the override and validates the actual port.
  bool get wiredOutputAvailable =>
      Platform.isIOS || (routeAvailability & 2) != 0;
  bool get canChangeRoute => !busy && !playback.isPlaying;

  Future<void> refreshAudioRoutes() async {
    try {
      routeAvailability = Platform.isAndroid
          ? ((await const MethodChannel('hypnopitch/microphone')
                  .invokeMapMethod<String, int>('audioRoutes'))?['mask'] ??
              0)
          : _bindings.routeAvailability();
    } catch (_) {
      routeAvailability = 0;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> setAudioRoute({bool? input, bool? output}) async {
    if (!canChangeRoute) return;
    final nextInput =
        Platform.isIOS && output == false ? false : input ?? wiredInput;
    final nextOutput =
        Platform.isIOS && input == true ? true : output ?? wiredOutput;
    if ((nextInput && !wiredInputAvailable) ||
        (nextOutput && !wiredOutputAvailable)) return;
    _routeChosen = true;
    // iOS speaker override always selects the built-in mic too.
    wiredOutput = nextOutput;
    wiredInput = nextInput;
    final wasEnabled = enabled || microphoneMode;
    final wasArmed = armed;
    if (wasEnabled) {
      _bindings.shutdown(); // Ready/stopped only; no worker inference to drain.
      phase = 0;
    }
    notifyListeners();
    if (wasEnabled) await prepare(arm: wasArmed);
  }

  int model = 2, loopMode = 2;
  String? message, _path;
  int? targetStep, targetCol, _slot;
  int _originalSample = -1;
  int? _fillSection, _lastFillPlayhead;
  int _fillRecordedSteps = 1;
  int _recordingInitialLap = 0;
  final Map<int, MicRecordingTarget> _recordingTargets = {};
  final Map<int, int> _originalColumnSamples = {};
  final _cycle = MicRecordingTransportCycle();
  bool get armed => _cycle.armed;
  bool get microphoneMode => _cycle.microphoneMode;
  int activeSubtrackForSection(int section) => playback.songMode
      ? playback.currentSectionLoop
      : _bindings.subtrackLap(section);
  bool isModelAvailable(int value) =>
      ((_nativeSnapshot?.availableModels ?? 0) & (1 << value)) != 0;

  MicRecordingState(
      {required this.table,
      required this.playback,
      required this.samples,
      required this.edit,
      MicRecordingBindings? bindings,
      void Function()? recordUndo,
      Future<Directory> Function()? documentsDirectory,
      Future<String> Function(Directory)? recordingPath})
      : _bindings = bindings ?? MicRecordingBindings(),
        _recordUndo = recordUndo ?? UndoRedoFfi.record,
        _recordingPath = recordingPath ?? _nextProjectMicPath,
        _documentsDirectory =
            documentsDirectory ?? getApplicationDocumentsDirectory {
    _nativeSnapshot = _bindings.readState();
    loopMode = _nativeSnapshot?.loopMode ?? 2;
    playback.isPlayingNotifier.addListener(_onPlaybackChanged);
    playback.currentStepNotifier.addListener(_onRecordingStepChanged);
    edit.addListener(_onSelectionChanged);
  }

  // The selected cell drives sample controls; its column is the independent
  // recording destination. Recording still starts at the playhead, not this row.
  int? get selectedColumn {
    if (!microphoneMode) return null;
    final cells = edit.getSelectedAbsoluteCells();
    if (cells.isEmpty) return null;
    final col = cells.first.col;
    return cells.every((cell) => cell.col == col) ? col : null;
  }

  void _onSelectionChanged() {
    if (microphoneMode) notifyListeners();
  }

  void selectColumn(int absoluteCol, {int row = 0}) {
    if (!microphoneMode || busy) return;
    final col = absoluteCol - table.getLayerStartCol();
    if (col < 0 || col >= table.getVisibleCols().length) return;
    if (row < 0 || row >= table.getSectionStepCount(table.uiSelectedSection))
      return;
    edit.selectMicLane(
        col, 0, table.getSectionStepCount(table.uiSelectedSection));
  }

  void _onRecordingStepChanged() {
    if (!recording || !armed || _fillSection == null) return;
    final step = playback.currentStepNotifier.value;
    for (final target in _recordingTargets.values) {
      final start = table.getSectionStartStep(target.section);
      final count = table.getSectionStepCount(target.section);
      if (step < start || step >= start + count) continue;
      final changedSection = _fillSection != target.section;
      if (changedSection) {
        _fillSection = target.section;
        _fillRecordedSteps = (step - target.step + 1).clamp(1, count);
      } else if (_lastFillPlayhead != null) {
        final advance = (step - _lastFillPlayhead!) % count;
        _fillRecordedSteps = (_fillRecordedSteps + advance).clamp(1, count);
      }
      _lastFillPlayhead = step;
      notifyListeners();
      return;
    }
  }

  void _onPlaybackChanged() {
    if (_disposed) return;
    if (recording) notifyListeners();
    if (microphoneMode && phase == 1 && !busy && !armed) {
      message = _readyMessage;
      notifyListeners();
    }
  }

  bool get preparing => _preparing;
  bool get enabled => phase != 0 && phase != 8;
  bool get calibrating => phase == 2 && (_nativeSnapshot?.calibrating ?? false);
  bool get recording => phase == 2;
  bool get busy =>
      _suspending != null ||
      _preparing ||
      _starting ||
      _publishing ||
      (phase >= 2 && phase <= 6) ||
      phase == 9;
  bool get lockEditor => busy;
  bool get transportBlocked =>
      _preparing || _starting || _suspending != null || phase == 9;
  bool get canRecord => phase == 1 && selectedColumn != null && !busy;

  MicRecordingGridFill? gridFillForSection(int section) {
    if (!recording ||
        !armed ||
        !playback.isPlaying ||
        section != playback.currentSection) return null;
    final target = _recordingTargets[section];
    if (target == null) return null;
    return MicRecordingGridFill(
        section: section,
        startStep: target.step,
        col: target.col,
        sampleSlot: target.slot,
        isSubtracks:
            playback.songMode || (_activeTakeLoopMode ?? loopMode) == 2,
        activePass: playback.songMode
            ? playback.currentSectionLoop
            : (_activeTakeLoopMode ?? loopMode) == 2
                ? (_bindings.subtrackLap(section) - _recordingInitialLap)
                    .clamp(0, 1 << 30)
                : 0,
        recordedSteps: section == _fillSection ? _fillRecordedSteps : 1,
        sectionStartStep: table.getSectionStartStep(section),
        sectionStepCount: table.getSectionStepCount(section));
  }

  String get _readyMessage => playback.isPlaying
      ? 'Press REC to record now'
      : 'Press REC to arm, then Play to record';

  Future<void> selectMicrophoneMode() async {
    if (busy) return;
    _cycle.selectMicrophoneMode();
    message = _readyMessage;
    notifyListeners();
    if (!enabled) await prepare(arm: false);
  }

  void selectSampleMode() {
    if (busy) return;
    _cycle.selectSampleMode();
    // Keep the prepared input/output graph across SAMPLE ↔ MIC switches.
    // REC is disarmed; ready callbacks can still meter input but cannot write a take.
    message = null;
    notifyListeners();
  }

  /// Hand the audio device back when another screen or recorder needs it.
  /// The full-mix recorder needs the ordinary playback callback on iOS.
  bool releasePreparedGraph() {
    if (_disposed || busy) return false;
    _cycle.selectSampleMode();
    if (phase != 0) {
      ++_generation;
      _bindings.shutdown();
      phase = 0;
    }
    message = null;
    notifyListeners();
    return true;
  }

  Future<void> prepare({bool arm = true}) async {
    if (_preparing || busy) return;
    _preparing = true;
    final preparationDone = Completer<void>();
    _preparationDone = preparationDone;
    final generation = ++_generation;
    message = 'Preparing microphone…';
    notifyListeners();
    try {
      await waitForShutdown();
      if (_disposed || generation != _generation) return;
      final permission = await Permission.microphone.request();
      if (!permission.isGranted) {
        throw StateError('Allow microphone access in Settings.');
      }
      if (_disposed || generation != _generation) return;
      if (Platform.isAndroid) {
        final devices = await const MethodChannel('hypnopitch/microphone')
            .invokeMapMethod<String, int>('selectDevices', {
          'wiredInput': wiredInput,
          'wiredOutput': wiredOutput,
        });
        if (_disposed || generation != _generation) return;
        if (devices == null ||
            _bindings.setAndroidBuiltinDevices(
                    devices['input'] ?? 0, devices['output'] ?? 0) !=
                0) {
          throw StateError(
              'Selected microphone or output is unavailable. Check microphone settings.');
        }
        final directory = await _installAndroidMicModels();
        if (_disposed || generation != _generation) return;
        final pointer = directory.path.toNativeUtf8();
        try {
          if (_bindings.setModelDirectory(pointer) != 0) {
            throw StateError('Android microphone models are not available.');
          }
        } finally {
          calloc.free(pointer);
        }
      }
      if (Platform.isIOS && !_routeChosen) {
        // Preserve an already-connected wired output on first entering MIC.
        // Bluetooth never contributes to this availability mask.
        routeAvailability = _bindings.routeAvailability();
        wiredOutput = (routeAvailability & 2) != 0;
        wiredInput = (routeAvailability & 1) != 0;
        if (wiredInput) wiredOutput = true;
      }
      if (_bindings.setOutput(wiredOutput ? 1 : 0) != 0 ||
          _bindings.setInput(Platform.isIOS
              ? (!_routeChosen ? 3 : wiredInput ? 2 : 0)
              : 0) != 0) {
        throw StateError('Microphone input is not available.');
      }
      final result = await Isolate.run(_prepareMicAudio);
      if (_disposed || generation != _generation) {
        _bindings.shutdown();
        return;
      }
      phase = _state();
      if (Platform.isIOS && !_routeChosen && result == 0) {
        wiredInput = _bindings.readState()?.input == 2;
      }
      if (result != 0) throw StateError(_nativeError);
      if (_bindings.setBackingDb(backingDb) != 0) {
        throw StateError('Microphone recording level is not available.');
      }
      if (_bindings.setModel(model) != 0) {
        throw StateError('Microphone model is not available.');
      }
      // Starting an input-only graph can succeed while playback is not pulled.
      // Check after the setup isolate exits, so Ready means the persistent
      // output path is alive, rather than merely AVAudioEngine.start succeeding.
      var previousFrames = _bindings.readState()?.renderedFrames ?? 0;
      var outputRunning = false;
      for (var attempt = 0; attempt < 20; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (_disposed || generation != _generation) {
          _bindings.shutdown();
          return;
        }
        final snapshot = _bindings.readState();
        final frames = snapshot?.renderedFrames ?? 0;
        if (frames > previousFrames && (snapshot?.inputFrames ?? 0) > 0) {
          outputRunning = true;
          break;
        }
        previousFrames = frames;
      }
      if (!outputRunning) {
        _bindings.shutdown();
        throw StateError(
            'Microphone did not start. Playback restored; press REC to retry.');
      }
      _nativeSnapshot = _bindings.readState();
      phase = _nativeSnapshot?.phase ?? phase;
      _cycle.enable(arm: arm && !playback.isPlaying);
      message = armed
          ? 'REC armed · press Play to record into the selected column'
          : _readyMessage;
    } catch (error) {
      if (!_disposed) {
        message = error.toString().replaceFirst('Bad state: ', '');
        phase = 8;
      }
    } finally {
      _preparing = false;
      preparationDone.complete();
      _preparationDone = null;
      if (!_disposed) notifyListeners();
    }
  }

  /// Armed REC begins capture with Play; live REC does not touch transport.
  Future<bool> startPlayback() async {
    if (busy) {
      if (!_preparing && !_starting && phase != 2 && phase != 9) {
        _cycle.queuePlayback();
        message = 'Saving voice · playback will start when ready';
        notifyListeners();
      }
      return false;
    }
    if (!enabled || _cycle.playIntent == MicRecordingPlayIntent.play) {
      playback.start();
      return true;
    }
    if (!canRecord) {
      message = 'Select a grid column, then press Play to record';
      notifyListeners();
      return false;
    }
    return _startTakeAndPlayback();
  }

  Future<bool> _startTakeAndPlayback({bool duringPlayback = false}) async {
    if (model == 7 && (playback.songMode || duringPlayback)) {
      message = 'Calibration needs stopped playback in Loop mode.';
      notifyListeners();
      return false;
    }
    final generation = ++_generation;
    _starting = true;
    notifyListeners();
    try {
      final directory = await _documentsDirectory();
      if (_disposed || generation != _generation) return false;
      if (duringPlayback && !playback.isPlaying) {
        throw StateError('Playback stopped · press REC to arm another take.');
      }
      final col = selectedColumn;
      if (col == null) {
        throw StateError('Select a grid column to record.');
      }
      final section =
          duringPlayback ? playback.currentSection : table.uiSelectedSection;
      final sectionStart = table.getSectionStartStep(section);
      final firstStep = duringPlayback
          ? playback.currentStep.clamp(sectionStart,
              sectionStart + table.getSectionStepCount(section) - 1)
          : sectionStart;
      // Empty-but-referenced slots are also reserved by the project.
      final referenced = <int>{};
      for (var section = 0; section < table.sectionsCount; section++) {
        final start = table.getSectionStartStep(section);
        final end = start + table.getSectionStepCount(section);
        for (var row = start; row < end; row++) {
          for (var col = 0; col < table.maxCols; col++) {
            final ptr = table.getCellPointer(row, col);
            if (ptr.address != 0 && ptr.ref.sample_slot >= 0) {
              referenced.add(ptr.ref.sample_slot);
            }
          }
        }
      }
      samples.syncSampleBankState();
      final freeSlots = <int>[];
      for (var i = 0; i < SampleBankState.previewSlot; i++) {
        if (!samples.isSlotLoaded(i) && !referenced.contains(i)) {
          freeSlots.add(i);
        }
      }
      final song = playback.songMode;
      const requiredSlots = 1;
      if (freeSlots.length < requiredSlots) {
        for (var slot = 0;
            slot < SampleBankState.previewSlot &&
                freeSlots.length < requiredSlots;
            ++slot) {
          if (!referenced.contains(slot) &&
              samples.isSlotLoaded(slot) &&
              samples.releaseUnusedMicSlot(slot)) freeSlots.add(slot);
        }
      }
      final targets = planMicRecording(
        col: col,
        bpm: playback.bpm,
        freeSlots: freeSlots,
        singleSongAsset: song,
        sections: [
          for (var s = section;
              s < (song ? table.sectionsCount : section + 1);
              s++)
            MicRecordingSection(
              section: s,
              step: s == section ? firstStep : table.getSectionStartStep(s),
              steps: table.getSectionStepCount(s),
              repeats: song ? playback.getSectionLoopsNum(s) : 1,
              originalSample: table
                  .getCellPointer(
                      s == section ? firstStep : table.getSectionStartStep(s),
                      col)
                  .ref
                  .sample_slot,
            ),
        ],
      );
      _recordingTargets
        ..clear()
        ..addEntries(targets.map((target) => MapEntry(target.section, target)));
      _originalColumnSamples.clear();
      for (final target in targets) {
        final start = table.getSectionStartStep(target.section);
        final end = start + table.getSectionStepCount(target.section);
        for (var step = start; step < end; step++) {
          _originalColumnSamples[step] =
              table.getCellPointer(step, col).ref.sample_slot;
        }
      }
      _fillSection = section;
      _fillRecordedSteps = 1;
      _lastFillPlayhead = firstStep;
      final takeLoopMode = song ? 2 : loopMode;
      _recordingInitialLap = duringPlayback && !song && takeLoopMode == 2
          ? _bindings.subtrackLap(section)
          : 0;
      targetStep = targets.first.step;
      targetCol = col;
      _slot = targets.first.slot;
      _originalSample = targets.first.originalSample;
      _path = await _recordingPath(directory);
      if (_disposed || generation != _generation) return false;
      final pointer = _path!.toNativeUtf8();
      try {
        if (_bindings.setTargetColumn(col) != 0) {
          throw StateError('Recording column is not available.');
        }
        _activeTakeLoopMode = takeLoopMode;
        if ((song
                ? _bindings.startSong(pointer, section)
                : model == 7
                    ? _bindings.start(pointer)
                    : _bindings.startLoop(pointer)) !=
            0) {
          throw StateError('Microphone is not ready. Press REC to retry.');
        }
      } finally {
        calloc.free(pointer);
      }
      _awaitingCapturePrefix = true;
      phase = 2;
      _cycle.captureStarted();
      seconds = 0;
      if (!duringPlayback) {
        // Prime the streams before starting stopped transport. A live take
        // already has running I/O and must never restart or seek playback.
        await Future<void>.delayed(const Duration(milliseconds: 120));
        if (_disposed || generation != _generation) return false;
        if (_state() != 2) throw StateError(_nativeError);
        playback.start();
      }
      message = model == 7
          ? 'Stay quiet for one loop · keep the phone still'
          : song
              ? 'REC on · sub-tracks across song sections'
              : takeLoopMode == 1
                  ? 'REC on · overdub · press REC again to stop'
                  : takeLoopMode == 2
                      ? 'REC on · sub-tracks · press REC again to stop'
                      : 'REC on · overwriting the loop · press REC again to stop';
      return true;
    } catch (error) {
      _activeTakeLoopMode = null;
      message = error.toString().replaceFirst('Bad state: ', '');
    } finally {
      _starting = false;
      if (!_disposed) notifyListeners();
    }
    return false;
  }

  Future<void> _recordDuringPlayback() async {
    if (!enabled) await prepare(arm: false);
    if (_disposed || !enabled || busy) return;
    if (!playback.isPlaying) {
      message = 'Playback stopped · press REC to arm another take.';
      notifyListeners();
      return;
    }
    if (!canRecord) {
      message = 'Select a grid column to record.';
      notifyListeners();
      return;
    }
    await _startTakeAndPlayback(duringPlayback: true);
  }

  void stop() {
    final wasCalibrating = calibrating;
    _cycle.captureStopped();
    _cycle.cancelPendingPlayback();
    if (_starting && !playback.isPlaying) {
      ++_generation;
      _awaitingCapturePrefix = false;
      _bindings.cancel();
      message = 'Recording cancelled before playback started';
      notifyListeners();
      return;
    }
    _bindings.stop();
    if (recording) {
      message = 'Processing mic sample...';
    }
    if (wasCalibrating) {
      _cycle.enable(arm: false);
      message = 'Calibration cancelled · press REC to arm again';
    }
    notifyListeners();
  }

  void setBackingDb(int db) {
    if (!enabled || busy || playback.isPlaying) return;
    if (_bindings.setBackingDb(db) != 0) return;
    backingDb = db;
    notifyListeners();
  }

  void setLoopMode(int value) {
    if (value < 0 ||
        value > 2 ||
        (busy && !recording) ||
        playback.songMode ||
        _bindings.setLoopMode(value) != 0) return;
    loopMode = value;
    notifyListeners();
  }

  void setModel(int value) {
    if (busy || playback.isPlaying || _bindings.setModel(value) != 0) return;
    model = value;
    notifyListeners();
  }

  void toggleArmed() {
    if (recording) {
      stop();
      return;
    }
    if (busy || !microphoneMode) return;
    if (playback.isPlaying) {
      unawaited(_recordDuringPlayback());
      return;
    }
    if (!enabled) {
      unawaited(prepare());
      return;
    }
    _cycle.armed = !armed;
    message = armed
        ? 'REC armed · press Play to record into the selected column'
        : _readyMessage;
    notifyListeners();
  }

  void cancel() {
    _awaitingReadyAfterPublish = false;
    ++_generation;
    _awaitingCapturePrefix = false;
    _cycle.disable();
    _cancellationGeneration = _bindings.cancel();
    message = 'Take cancelled';
  }

  Future<void> cancelAndWait() async {
    if (_suspending case final pending?) {
      await pending;
      return;
    }
    if (_preparationDone case final preparation?) {
      ++_generation;
      _cycle.disable();
      await preparation.future;
    }
    cancel();
    await _waitForCancellation(_cancellationGeneration);
  }

  Future<void> _waitForCancellation(int generation) async {
    while (true) {
      final snapshot = _bindings.readState();
      if (snapshot != null &&
          snapshot.generation >= generation &&
          (snapshot.phase == 0 || snapshot.phase == 1)) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  void disable() {
    if (playback.isPlaying || busy) {
      message = 'Stop playback before turning the microphone off.';
      notifyListeners();
      return;
    }
    ++_generation;
    _bindings.shutdown();
    _cycle.disable();
    phase = 0;
    message = null;
    notifyListeners();
  }

  Future<void> suspend() {
    _awaitingReadyAfterPublish = false;
    if (_suspending case final pending?) return pending;
    if (phase == 0 && !_preparing) return Future<void>.value();
    ++_generation;
    _cycle.disable();
    playback.stop();
    final preparation = _preparationDone?.future;
    final token = preparation == null ? _bindings.beginShutdown() : null;
    phase = 9;
    final pending = _finishSuspend(_pendingShutdown, preparation, token);
    _suspending = pending;
    _pendingShutdown = pending;
    if (!_disposed) notifyListeners();
    return pending;
  }

  Future<void> _finishSuspend(
      Future<void> previous, Future<void>? preparation, int? token) async {
    try {
      await previous;
      await preparation;
      await _waitForCancellation(token ?? _bindings.beginShutdown());
      // Native Ready acknowledges that processing and callbacks released the
      // take. Joining an idle worker no longer waits through model inference.
      _bindings.shutdown();
      phase = 0;
      message = 'Press REC to prepare the microphone again.';
    } finally {
      _suspending = null;
      if (!_disposed) notifyListeners();
    }
  }

  void syncFromNative() {
    if (_disposed || _preparing || _starting || _suspending != null) return;
    final snapshot = _bindings.readState();
    if (snapshot == null || (snapshot.phase == 7 && _acknowledged)) return;
    // The single native writer publishes asynchronously. An old Ready prefix
    // must not undo the REC latch or its grid preview just after Start succeeds.
    if (_awaitingCapturePrefix && snapshot.phase == 1) return;
    _awaitingCapturePrefix = false;
    if (snapshot.phase != 7) _acknowledged = false;
    final previous = (
      phase,
      model,
      loopMode,
      backingDb,
      calibrating,
      processingProgress,
      message
    );
    _nativeSnapshot = snapshot;
    final next = snapshot.phase;
    if (phase == 2 && next != 2) {
      _cycle.captureStopped();
      _activeTakeLoopMode = null;
    }
    phase = next;
    model = snapshot.model;
    loopMode = snapshot.loopMode;
    backingDb = snapshot.backingDb;
    level = snapshot.level;
    seconds = snapshot.seconds;
    processingProgress = snapshot.progress;
    if (levelNotifier.value != level) levelNotifier.value = level;
    if (secondsNotifier.value != seconds) secondsNotifier.value = seconds;
    if (next >= 3 && next <= 6) message = 'Processing mic sample...';
    if (next == 4 && !_publishing && snapshot.takePath != _lastPublishedPath) {
      _lastPublishedPath = snapshot.takePath;
      unawaited(_finish(snapshot));
    }
    if (next == 7) {
      samples.syncSampleBankState();
      table.syncTableState();
      _recordUndo();
      phase = _bindings.acknowledge();
      _acknowledged = true;
      _awaitingReadyAfterPublish = phase == 7;
      if (phase == 1) {
        message = playback.isPlaying
            ? 'Mic sample saved · press REC to record again'
            : 'Mic samples ready · press Play to hear them with the pattern';
        if (_cycle.sampleReady()) playback.start();
      } else if (phase == 7) {
        message = 'Processing mic sample...';
      } else {
        message = 'Section sample saved · preparing the next section';
      }
    } else if (next == 1 && _awaitingReadyAfterPublish) {
      _awaitingReadyAfterPublish = false;
      message = playback.isPlaying
          ? 'Mic sample saved · press REC to record again'
          : 'Mic samples ready · press Play to hear them with the pattern';
      if (_cycle.sampleReady()) playback.start();
    } else if (next == 8) {
      _awaitingReadyAfterPublish = false;
      _cycle.cancelPendingPlayback();
      message = snapshot.error.trim().isEmpty
          ? 'Could not finish the microphone recording. Please try again.'
          : snapshot.error;
      if (previous.$1 != 8) debugPrint('Microphone recording failed: $message');
    }
    if (phaseNotifier.value != phase) phaseNotifier.value = phase;
    if (previous !=
        (
          phase,
          model,
          loopMode,
          backingDb,
          calibrating,
          processingProgress,
          message
        )) notifyListeners();
  }

  Future<void> _finish(MicRecordingSnapshot snapshot) async {
    _publishing = true;
    final generation = _generation;
    try {
      message = 'Preparing voice sample…';
      final section = snapshot.takeSection;
      if (section >= 0) {
        final target = _recordingTargets[section];
        if (target == null) throw StateError('Recording destination changed.');
        targetStep = target.step;
        targetCol = target.col;
        _slot = target.slot;
        _originalSample = target.originalSample;
      }
      if (snapshot.takeStartStep >= 0) {
        final original = _originalColumnSamples[snapshot.takeStartStep];
        if (original == null)
          throw StateError('Recording destination changed.');
        targetStep = snapshot.takeStartStep;
        _originalSample = original;
      }
      _path = snapshot.takePath;
      if (_disposed || generation != _generation) return;
      final ptr = table.getCellPointer(targetStep!, targetCol!);
      if (ptr.address == 0 || ptr.ref.sample_slot != _originalSample) {
        throw StateError('Recording destination changed.');
      }
      // The recorder's final WAV is already in app Documents. Keep only this
      // project asset: no library registration, take history, or duplicate copy.
      final name = File(_path!).uri.pathSegments.last;
      final recordingName =
          name.replaceFirst(RegExp(r'\.wav$', caseSensitive: false), '');
      final recordingId = RegExp(r'^mic_rec_\d+$').hasMatch(recordingName)
          ? 'project_$recordingName'
          : 'project_mic_$name';
      final path = _path!.toNativeUtf8(), id = recordingId.toNativeUtf8();
      try {
        if (_bindings.publish(_slot!, targetStep!, targetCol!, path, id) != 0) {
          throw StateError(
              'Could not assign the recorded audio to the selected column.');
        }
      } finally {
        calloc.free(path);
        calloc.free(id);
      }
      // Project snapshots retain this private path for playback and reopening.
    } catch (error) {
      if (!_disposed && generation == _generation) {
        _bindings.cancel();
        message = '$error';
      }
    } finally {
      _publishing = false;
    }
  }

  static Future<String> _nextProjectMicPath(Directory directory) async {
    var maxIndex = -1;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final filename = entity.uri.pathSegments.last;
      final match = RegExp(r'^mic_rec_(\d+)\.wav$', caseSensitive: false)
          .firstMatch(filename);
      if (match != null) {
        final index = int.tryParse(match.group(1)!);
        if (index != null && index > maxIndex) maxIndex = index;
      }
    }
    return '${directory.path}/mic_rec_${maxIndex + 1}.wav';
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(suspend());
    ++_generation;
    phaseNotifier.dispose();
    levelNotifier.dispose();
    secondsNotifier.dispose();
    playback.isPlayingNotifier.removeListener(_onPlaybackChanged);
    playback.currentStepNotifier.removeListener(_onRecordingStepChanged);
    edit.removeListener(_onSelectionChanged);
    super.dispose();
  }
}
