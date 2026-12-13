import 'dart:ffi' as ffi;
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:provider/provider.dart';
import 'package:hypnopitch/ffi/sample_bank_bindings.dart';
import 'package:hypnopitch/ffi/table_bindings.dart';
import 'package:hypnopitch/state/app_state.dart';
import 'package:hypnopitch/state/sequencer/edit.dart';
import 'package:hypnopitch/state/sequencer/playback.dart';
import 'package:hypnopitch/state/sequencer/sample_bank.dart';
import 'package:hypnopitch/state/sequencer/slider_overlay.dart';
import 'package:hypnopitch/state/sequencer/table.dart';
import 'package:hypnopitch/state/sequencer/ui_selection.dart';
import 'package:hypnopitch/widgets/sequencer/v1/generic_slider.dart';
import 'package:hypnopitch/widgets/sequencer/v1/sound_settings.dart';
import 'package:hypnopitch/widgets/sequencer/v1/wheel_select_widget.dart';

class _Table extends Fake with ChangeNotifier implements TableState {
  final empty = calloc<Cell>();
  final recording = calloc<Cell>();
  late final cell = ValueNotifier(CellData.fromPointer(recording));
  final writes = <({
    List<({int step, int col})> cells,
    double? volume,
    double? pitch,
    bool undo
  })>[];
  _Table() {
    empty.ref.sample_slot = -1;
    recording.ref.sample_slot = 0;
    recording.ref.settings.volume = 1;
    recording.ref.settings.pitch = 1;
    recording.ref.settings.pan = .5;
  }
  @override
  int get sectionsCount => sectionCount;
  int sectionCount = 1;
  bool singleRecording = false;
  final extraCells = <(int, int), ffi.Pointer<Cell>>{};
  @override
  int get uiSelectedSection => 0;
  @override
  int get uiSelectedLayer => 0;
  @override
  List<int> getVisibleCols([int? layer]) => [0, 1, 2, 3];
  @override
  int getSectionStartStep([int? section]) => (section ?? 0) * 8;
  @override
  int getLayerStartCol([int? layer]) => 0;
  @override
  int getSectionStepCount([int? section]) => 8;
  @override
  ffi.Pointer<Cell> getCellPointer(int step, int col) =>
      extraCells[(step, col)] ??
      (col == 0 && (step == 2 || (!singleRecording && step == 6))
          ? recording
          : empty);
  @override
  ValueNotifier<CellData> getCellNotifier(int step, int col) => cell;
  @override
  void setCellSettingsForCells(List<({int step, int col})> cells,
      {double? volume, double? pitch, double? pan, bool undoRecord = true}) {
    writes.add((
      cells: List.of(cells),
      volume: volume,
      pitch: pitch,
      undo: undoRecord
    ));
    if (volume != null) recording.ref.settings.volume = volume;
    if (pitch != null) recording.ref.settings.pitch = pitch;
    cell.value = CellData.fromPointer(recording);
  }

  @override
  void dispose() {
    cell.dispose();
    calloc.free(empty);
    calloc.free(recording);
    super.dispose();
  }
}

class _Samples extends Fake with ChangeNotifier implements SampleBankState {
  final volume = ValueNotifier(1.0);
  final pitch = ValueNotifier(1.0);
  final pitchWrites = <({double value, bool undo})>[];
  final writes = <double>[];
  @override
  int get activeSlot => 0;
  @override
  bool isSlotLoaded(int slot) => true;
  @override
  ValueNotifier<double> getSampleVolumeNotifier(int slot) => volume;
  @override
  ValueNotifier<double> getSamplePitchNotifier(int slot) => pitch;
  @override
  void setSampleSettings(int slot,
      {double? volume, double? pitch, bool undoRecord = true}) {
    if (volume != null) {
      writes.add(volume);
      this.volume.value = volume;
    }
    if (pitch != null) {
      pitchWrites.add((value: pitch, undo: undoRecord));
      this.pitch.value = pitch;
    }
  }

  @override
  List<Color> get uiBankColors => [Colors.blue];
  @override
  SampleData getSampleData(int slot) => const SampleData(
      loaded: true, volume: 1, pitch: 1, isProcessing: false, micMode: 2);
  @override
  String? getSlotName(int slot) => 'Recording';
  @override
  void dispose() {
    volume.dispose();
    pitch.dispose();
    super.dispose();
  }
}

class _Playback extends Fake with ChangeNotifier implements PlaybackState {
  final bool playing;
  bool active = false;
  int previews = 0, stops = 0;
  _Playback(this.playing);
  @override
  bool get isPlaying => playing;
  @override
  bool isCellSoundActive(int step, int col) => playing && active;
  @override
  bool isSampleSoundActive(int slot) => playing && active;
  @override
  void previewCell(
      {required int step,
      required int colAbs,
      required double pitchRatio,
      required double volume01,
      double pan01 = -1,
      bool stopWhenActive = false,
      List<({int step, int col})>? activeCells}) {
    previews++;
  }

  @override
  void stopPreview() => stops++;
  @override
  void previewSampleSlot(int slot,
          {required double pitchRatio,
          required double volume01,
          bool stopWhenActive = false}) =>
      previews++;
}

class _App extends Fake with ChangeNotifier implements AppState {
  @override
  TutorialStep get activeTutorialStep => TutorialStep.none;
  @override
  void markCellVolumeAdjusted(double value) {}
  @override
  void markSelectModeVolumeChanged(double value) {}
  @override
  void markCellPitchAdjusted(num value) {}
}

Future<(_Table, _Samples, _Playback)> _pitchPanel(WidgetTester tester,
    {required bool playing,
    required bool active,
    required bool samplePanel}) async {
  final table = _Table();
  final selection = UiSelectionState();
  final edit = EditState(table, selection)
    ..selectMicLane(0, 0, 8, anchorRow: 2);
  final samples = _Samples();
  final playback = _Playback(playing)..active = active;
  final app = _App();
  final overlay = SliderOverlayState();
  addTearDown(() {
    for (final state in [
      edit,
      selection,
      table,
      samples,
      playback,
      app,
      overlay
    ]) {
      state.dispose();
    }
  });
  await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<TableState>.value(value: table),
        ChangeNotifierProvider<EditState>.value(value: edit),
        ChangeNotifierProvider<SampleBankState>.value(value: samples),
        ChangeNotifierProvider<PlaybackState>.value(value: playback),
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<SliderOverlayState>.value(value: overlay),
      ],
      child: MaterialApp(
          home: Scaffold(
              body: Center(
                  child: SizedBox(
                      width: 375,
                      height: 105,
                      child: samplePanel
                          ? SoundSettingsWidget.forSample()
                          : SoundSettingsWidget.forCell()))))));
  final pitchControl = find.text(samplePanel ? 'PITCH' : 'KEY');
  await tester.ensureVisible(pitchControl);
  await tester.tap(pitchControl);
  await tester.pump();
  return (table, samples, playback);
}

void main() {
  setUpAll(() => dotenv.testLoad(fileInput: 'LOG_LEVEL=error'));
  testWidgets(
      'pitch edits follow the linked take across sections with one undo',
      (tester) async {
    final (table, _, playback) = await _pitchPanel(tester,
        playing: true, active: true, samplePanel: false);
    table.sectionCount = 3;
    table.singleRecording = true;
    table.recording.ref.mic_pass_count = 1;
    table.recording.ref.mic_section_frames = 48000;
    final linked = calloc<Cell>(), unrelated = calloc<Cell>();
    addTearDown(() {
      calloc.free(linked);
      calloc.free(unrelated);
    });
    for (final p in [linked, unrelated]) {
      p.ref.sample_slot = 0;
      p.ref.mic_pass_count = 1;
      p.ref.mic_section_frames = 48000;
    }
    linked.ref.mic_start_frame = 48000;
    unrelated.ref.mic_start_frame = 200000; // Same slot, separate source range.
    table.extraCells[(8, 0)] = linked;
    table.extraCells[(16, 0)] = unrelated;
    table.extraCells[(8, 1)] = linked; // Another column remains independent.
    table.notifyListeners();
    await tester.pump();
    final wheel =
        tester.widget<SemitoneWheelWidget>(find.byType(SemitoneWheelWidget));
    wheel.onChangeStart!();
    wheel.onSemitonesChanged(-12);
    expect(table.writes.single.cells, [(step: 2, col: 0), (step: 8, col: 0)]);
    expect(table.writes.single.pitch, .5);
    expect(table.writes.single.undo, false);
    wheel.onChangeEnd!();
    expect(table.writes.last.cells, table.writes.first.cells);
    expect(table.writes.where((w) => w.undo).length, 1);
    await tester.pump(const Duration(milliseconds: 60));
    expect(playback.previews, 0);
    expect(tester.takeException(), isNull);
  });
  for (final playing in [true, false]) {
    for (final samplePanel in [false, true]) {
      testWidgets(
          '${samplePanel ? "sample" : "recording"} volume ${playing ? "playing" : "stopped"}: no preview, final value saved',
          (tester) async {
        final table = _Table();
        final selection = UiSelectionState();
        final edit = EditState(table, selection);
        // A wrapped/multi-take waveform includes empty visual rows. Its actual
        // audio anchors are 2 and 6, even outside SELECT mode.
        edit.selectMicLane(0, 0, 8, anchorRow: 2);
        final samples = _Samples();
        final playback = _Playback(playing);
        final app = _App();
        final overlay = SliderOverlayState();
        addTearDown(() {
          for (final state in [
            edit,
            selection,
            table,
            samples,
            playback,
            app,
            overlay
          ]) {
            state.dispose();
          }
        });
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider<TableState>.value(value: table),
            ChangeNotifierProvider<EditState>.value(value: edit),
            ChangeNotifierProvider<SampleBankState>.value(value: samples),
            ChangeNotifierProvider<PlaybackState>.value(value: playback),
            ChangeNotifierProvider<AppState>.value(value: app),
            ChangeNotifierProvider<SliderOverlayState>.value(value: overlay),
          ],
          child: MaterialApp(
              home: Scaffold(
                  body: Center(
                      child: SizedBox(
                          width: 375,
                          height: 105,
                          child: samplePanel
                              ? SoundSettingsWidget.forSample()
                              : SoundSettingsWidget.forCell())))),
        ));
        expect(edit.isInSelectionMode, false);
        final slider = tester.widget<GenericSlider>(find.byType(GenericSlider));
        slider.onChangeStart!(1);
        slider.onChanged(.5);
        // No debounce: canonical edits occur before time advances or release.
        if (!samplePanel) {
          expect(table.writes.single.volume, .5);
          expect(table.writes.single.undo, false);
          expect(table.writes.single.cells,
              [(step: 2, col: 0), (step: 6, col: 0)]);
        }
        await tester.pump(const Duration(milliseconds: 50));
        expect(playback.previews, 0);
        slider.onChanged(0);
        if (!samplePanel) expect(table.writes.last.volume, 0);
        slider.onChangeEnd!(0);
        if (samplePanel) {
          expect(samples.writes.single, 0);
        } else {
          expect(table.writes.where((write) => write.undo).length, 1);
        }
        await tester.pump(const Duration(milliseconds: 200));
        expect(playback.previews, 0);
        expect(samplePanel ? samples.writes.length : table.writes.length,
            samplePanel ? 1 : 3);
        expect(tester.takeException(), isNull);
      });
    }
  }
  for (final samplePanel in [false, true]) {
    for (final phase in ['stopped', 'active', 'inactive']) {
      testWidgets(
          '${samplePanel ? "sample" : "recording"} pitch $phase: immediate edit, activity-aware preview, one undo',
          (tester) async {
        final (table, samples, playback) = await _pitchPanel(tester,
            playing: phase != 'stopped',
            active: phase == 'active',
            samplePanel: samplePanel);
        final wheel = tester
            .widget<SemitoneWheelWidget>(find.byType(SemitoneWheelWidget));
        wheel.onChangeStart!();
        wheel.onSemitonesChanged(12);
        expect(
            samplePanel
                ? samples.pitchWrites.single.value
                : table.writes.single.pitch,
            2);
        expect(
            samplePanel
                ? samples.pitchWrites.single.undo
                : table.writes.single.undo,
            false);
        await tester.pump(const Duration(milliseconds: 60));
        expect(playback.previews, phase == 'active' ? 0 : 1);
        wheel.onChangeEnd!();
        expect(
            samplePanel
                ? samples.pitchWrites.where((w) => w.undo).length
                : table.writes.where((w) => w.undo).length,
            1);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
            samplePanel ? samples.pitchWrites.length : table.writes.length, 2);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
