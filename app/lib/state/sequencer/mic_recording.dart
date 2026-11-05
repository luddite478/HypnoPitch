import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../ffi/mic_recording_bindings.dart';
import '../../ffi/undo_redo_bindings.dart';
import '../library_samples_state.dart';
import 'edit.dart';
import 'playback.dart';
import 'sample_bank.dart';
import 'table.dart';
import 'mic_recording_transport.dart';
import 'mic_recording_plan.dart';

int _prepareMicAudio() => MicRecordingBindings().prepare();

/// iOS microphone-to-cell capture. Audio callbacks own cuts and publication.
class MicRecordingState extends ChangeNotifier {
  final TableState table;
  final PlaybackState playback;
  final SampleBankState samples;
  final EditState edit;
  final LibrarySamplesState library;
  final _bindings = MicRecordingBindings();
  MicRecordingSnapshot? _nativeSnapshot;
  String? _lastRegistrationPath;
  bool _acknowledged = false;
  int _cancellationGeneration = 0;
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

  bool _disposed = false,
      _preparing = false,
      _registering = false,
      _starting = false;
  int phase = 0, _generation = 0;
  double level = 0, seconds = 0;
  int backingDb = 0;
  int model = 2;
  String? message, _path;
  int? targetStep, targetCol, _slot;
  int _originalSample = -1;
  final Map<int, MicRecordingTarget> _recordingTargets = {};
  final _cycle = MicRecordingTransportCycle();
  bool get armed => _cycle.armed;
  bool get microphoneMode => _cycle.microphoneMode;
  bool isModelAvailable(int value) =>
      ((_nativeSnapshot?.availableModels ?? 0) & (1 << value)) != 0;

  MicRecordingState(
      {required this.table,
      required this.playback,
      required this.samples,
      required this.edit,
      required this.library}) {
    _nativeSnapshot = _bindings.readState();
    playback.isPlayingNotifier.addListener(_onPlaybackChanged);
  }

  void _onPlaybackChanged() {
    // SAMPLE may be selected while the pattern is playing. Release the input
    // graph once stopped so ordinary full-mix recording is available again.
    if (!playback.isPlaying && !microphoneMode && enabled && !busy) {
      disable();
    }
  }

  bool get preparing => _preparing;
  bool get enabled => phase != 0 && phase != 8;
  bool get calibrating => phase == 2 && (_nativeSnapshot?.calibrating ?? false);
  bool get recording => phase == 2;
  bool get busy =>
      _preparing ||
      _starting ||
      _registering ||
      (phase >= 2 && phase <= 6) ||
      phase == 9;
  bool get lockEditor => busy;
  bool get transportBlocked => _preparing || _starting || phase == 9;
  bool get canRecord =>
      phase == 1 &&
      edit.selectedCells.length == 1 &&
      (!playback.isPlaying ||
          table.uiSelectedSection == playback.currentSection) &&
      !busy;

  Future<void> selectMicrophoneMode() async {
    if (busy) return;
    _cycle.selectMicrophoneMode();
    message = 'Press REC to arm, then Play to record';
    notifyListeners();
    if (!enabled) await prepare(arm: false);
  }

  void selectSampleMode() {
    if (busy) return;
    _cycle.selectSampleMode();
    // Keep the current output graph alive during playback. Disarming is enough
    // to restore sample-only transport without interrupting the pattern.
    if (!playback.isPlaying) {
      ++_generation;
      _bindings.shutdown();
      phase = 0;
    }
    message = null;
    notifyListeners();
  }

  Future<void> prepare({bool arm = true}) async {
    if (_preparing || busy) return;
    if (playback.isPlaying) {
      message = 'Stop playback to prepare the microphone, then press REC.';
      notifyListeners();
      return;
    }
    _preparing = true;
    final generation = ++_generation;
    message = 'Preparing microphone…';
    notifyListeners();
    try {
      final permission = await Permission.microphone.request();
      if (!permission.isGranted) {
        throw StateError('Allow microphone access in Settings.');
      }
      if (_disposed || generation != _generation) return;
      if (_bindings.setInput(0) != 0) {
        throw StateError('Stop playback before choosing the microphone input.');
      }
      final result = await Isolate.run(_prepareMicAudio);
      if (_disposed || generation != _generation) {
        _bindings.shutdown();
        return;
      }
      phase = _state();
      if (result != 0) throw StateError(_nativeError);
      if (_bindings.setBackingDb(backingDb) != 0) {
        throw StateError('Stop playback before setting the recording level.');
      }
      if (_bindings.setModel(model) != 0) {
        throw StateError('Stop playback before choosing the microphone model.');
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
      _cycle.enable(arm: arm);
      message = arm
          ? 'REC armed · press Play to record into the selected cell'
          : 'Press REC to arm, then Play to record';
    } catch (error) {
      if (!_disposed) {
        message = error.toString().replaceFirst('Bad state: ', '');
        phase = 8;
      }
    } finally {
      _preparing = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// The main Play button records once when armed, then becomes normal playback.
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
      message = 'Select exactly one grid cell, then press Play to record';
      notifyListeners();
      return false;
    }
    return _startTakeAndPlayback();
  }

  Future<bool> _startTakeAndPlayback() async {
    if (model == 7 && playback.songMode) {
      message = 'Select Loop mode so the backing repeats for calibration.';
      notifyListeners();
      return false;
    }
    final cell = edit.getSelectedAbsoluteCells().single;
    final section = table.uiSelectedSection;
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
    final freeSlots = <int>[];
    for (var i = 0; i < SampleBankState.previewSlot; i++) {
      if (!samples.isSlotLoaded(i) && !referenced.contains(i)) {
        freeSlots.add(i);
      }
    }
    final song = playback.songMode;
    List<MicRecordingTarget> targets;
    try {
      targets = planMicRecording(
        col: cell.col,
        bpm: playback.bpm,
        freeSlots: freeSlots,
        sections: [
          for (var s = section;
              s < (song ? table.sectionsCount : section + 1);
              s++)
            MicRecordingSection(
              section: s,
              step: song ? table.getSectionStartStep(s) : cell.step,
              steps: table.getSectionStepCount(s),
              repeats: song ? playback.getSectionLoopsNum(s) : 1,
              originalSample: table
                  .getCellPointer(
                      song ? table.getSectionStartStep(s) : cell.step, cell.col)
                  .ref
                  .sample_slot,
            ),
        ],
      );
    } on StateError catch (error) {
      message = error.message;
      notifyListeners();
      return false;
    }
    _recordingTargets
      ..clear()
      ..addEntries(targets.map((target) => MapEntry(target.section, target)));
    final generation = ++_generation;
    targetStep = targets.first.step;
    targetCol = cell.col;
    _slot = targets.first.slot;
    _originalSample = targets.first.originalSample;
    _starting = true;
    notifyListeners();
    try {
      final directory = await getApplicationDocumentsDirectory();
      if (_disposed || generation != _generation) return false;
      _path =
          '${directory.path}/Mic_${DateTime.now().millisecondsSinceEpoch}.wav';
      final pointer = _path!.toNativeUtf8();
      try {
        if ((song
                ? _bindings.startSong(pointer, section)
                : _bindings.start(pointer)) !=
            0) {
          throw StateError('Microphone is not ready. Press REC to retry.');
        }
      } finally {
        calloc.free(pointer);
      }
      phase = 2;
      _cycle.captureStarted();
      seconds = 0;
      // Prime both raw streams before the first backing note. This also gives
      // them shared silent context despite different I/O callback scheduling.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (_disposed || generation != _generation) return false;
      if (_state() != 2) throw StateError(_nativeError);
      message = model == 7
          ? 'Stay quiet for one loop · keep the phone still'
          : song
              ? 'Recording song · one sample per section, including repeats'
              : 'Recording voice · Stop saves it into the selected cell';
      playback.start();
      return true;
    } catch (error) {
      message = '$error';
    } finally {
      _starting = false;
      if (!_disposed) notifyListeners();
    }
    return false;
  }

  void stop() {
    final wasCalibrating = calibrating;
    _bindings.stop();
    if (wasCalibrating) {
      _cycle.enable();
      message = 'Calibration cancelled · press Play to start again';
    }
  }

  void setBackingDb(int db) {
    if (!enabled || busy || playback.isPlaying) return;
    if (_bindings.setBackingDb(db) != 0) return;
    backingDb = db;
    notifyListeners();
  }

  void setModel(int value) {
    if (busy || playback.isPlaying || _bindings.setModel(value) != 0) return;
    model = value;
    notifyListeners();
  }

  void toggleArmed() {
    if (busy || !microphoneMode) return;
    if (!enabled) {
      unawaited(prepare());
      return;
    }
    _cycle.armed = !armed;
    message = armed
        ? 'REC armed · press Play to record into the selected cell'
        : 'Press REC to arm, then Play to record';
    notifyListeners();
  }

  void cancel() {
    ++_generation;
    _cycle.cancelPendingPlayback();
    _cancellationGeneration = _bindings.cancel();
    message = 'Take cancelled';
  }

  Future<void> cancelAndWait() async {
    cancel();
    while (!_disposed) {
      final snapshot = _bindings.readState();
      if (snapshot != null &&
          snapshot.generation >= _cancellationGeneration &&
          snapshot.phase != 9) break;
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

  void suspend() {
    if (phase == 0 && !_preparing) return;
    ++_generation;
    _cycle.disable();
    playback.stop();
    if (!_preparing) _bindings.shutdown();
    phase = 0;
    message = 'Press REC to prepare the microphone again.';
  }

  void syncFromNative() {
    if (_disposed || _preparing) return;
    final snapshot = _bindings.readState();
    if (snapshot == null || (snapshot.phase == 7 && _acknowledged)) return;
    if (snapshot.phase != 7) _acknowledged = false;
    final previous = (phase, model, backingDb, calibrating, message);
    _nativeSnapshot = snapshot;
    final next = snapshot.phase;
    phase = next;
    model = snapshot.model;
    backingDb = snapshot.backingDb;
    level = snapshot.level;
    seconds = snapshot.seconds;
    if (levelNotifier.value != level) levelNotifier.value = level;
    if (secondsNotifier.value != seconds) secondsNotifier.value = seconds;
    if (next == 3) {
      message = 'Cleaning voice on iPhone · ${snapshot.progress}%';
    }
    if (next == 4 &&
        !_registering &&
        snapshot.takePath != _lastRegistrationPath) {
      _lastRegistrationPath = snapshot.takePath;
      unawaited(_finish(snapshot));
    }
    if (next == 7) {
      samples.syncSampleBankState();
      table.syncTableState();
      UndoRedoFfi.record();
      phase = _bindings.acknowledge();
      _acknowledged = true;
      if (phase == 1) {
        message =
            'Mic samples ready · press Play to hear them with the pattern';
        if (_cycle.sampleReady()) playback.start();
      } else {
        message = 'Section sample saved · preparing the next section';
      }
    } else if (next == 8) {
      _cycle.cancelPendingPlayback();
      message = snapshot.error;
    }
    if (phaseNotifier.value != phase) phaseNotifier.value = phase;
    if (previous != (phase, model, backingDb, calibrating, message))
      notifyListeners();
  }

  Future<void> _finish(MicRecordingSnapshot snapshot) async {
    _registering = true;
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
      _path = snapshot.takePath;
      final result = await library.registerRecoveredCustomSample(
          sourcePath: _path!, folderName: 'Microphone');
      if (_disposed || generation != _generation) return;
      if (!result.success ||
          result.filePath == null ||
          result.sampleId == null) {
        throw StateError(
            result.errorMessage ?? 'Could not register the recorded sample.');
      }
      final ptr = table.getCellPointer(targetStep!, targetCol!);
      if (ptr.address == 0 || ptr.ref.sample_slot != _originalSample) {
        throw StateError(
            'Target cell changed. Take saved in Microphone samples.');
      }
      final path = result.filePath!.toNativeUtf8(),
          id = result.sampleId!.toNativeUtf8();
      try {
        if (_bindings.publish(_slot!, targetStep!, targetCol!, path, id) != 0) {
          throw StateError(
              'Could not assign the take. It is saved in Microphone samples.');
        }
      } finally {
        calloc.free(path);
        calloc.free(id);
      }
      // The durable, indexed copy is used by the sampler and project snapshot.
      await File(_path!).delete();
    } catch (error) {
      if (!_disposed && generation == _generation) {
        _bindings.cancel();
        message = '$error';
      }
    } finally {
      _registering = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    phaseNotifier.dispose();
    levelNotifier.dispose();
    secondsNotifier.dispose();
    playback.isPlayingNotifier.removeListener(_onPlaybackChanged);
    if (!_preparing) _bindings.shutdown();
    super.dispose();
  }
}
