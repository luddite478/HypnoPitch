import 'dart:ffi' as ffi;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:hypnopitch/ffi/sample_bank_bindings.dart';
import 'package:hypnopitch/ffi/table_bindings.dart';
import 'package:hypnopitch/state/app_state.dart';
import 'package:hypnopitch/state/sequencer/edit.dart';
import 'package:hypnopitch/state/sequencer/mic_recording.dart';
import 'package:hypnopitch/state/sequencer/mic_recording_transport.dart';
import 'package:hypnopitch/state/sequencer/playback.dart';
import 'package:hypnopitch/state/sequencer/sample_bank.dart';
import 'package:hypnopitch/state/sequencer/slider_overlay.dart';
import 'package:hypnopitch/state/sequencer/table.dart';
import 'package:hypnopitch/widgets/sequencer/v1/generic_slider.dart';
import 'package:hypnopitch/widgets/sequencer/v1/microphone_recording_status.dart';
import 'package:hypnopitch/widgets/sequencer/v1/microphone_editor_lock.dart';
import 'package:hypnopitch/widgets/sequencer/v1/microphone_sample_settings_overlay.dart';
import 'package:hypnopitch/widgets/sequencer/v1/sound_settings.dart';
import 'package:hypnopitch/widgets/sequencer/v1/wheel_select_widget.dart';
import 'package:hypnopitch/utils/app_colors.dart';

// Keep native audio out of widget tests while exercising the real cell panel.
class _Table extends Fake with ChangeNotifier implements TableState {
  final cell = ValueNotifier(CellData.fromPointer(ffi.nullptr));
  @override
  int get uiSelectedSection => 0;
  @override
  int get uiSelectedLayer => 0;
  @override
  List<int> getVisibleCols([int? layer]) => [0, 1, 2, 3];
  @override
  int getSectionStartStep([int? section]) => 0;
  @override
  int getLayerStartCol([int? layer]) => 0;
  @override
  ffi.Pointer<Cell> getCellPointer(int step, int col) => ffi.nullptr;
  @override
  ValueNotifier<CellData> getCellNotifier(int step, int col) => cell;
  @override
  void dispose() {
    cell.dispose();
    super.dispose();
  }
}

class _Edit extends Fake with ChangeNotifier implements EditState {
  @override
  ({int column, int startRow, int endRow})? get micLaneSelection => null;
  @override
  Set<int> get selectedCells => {0};
  @override
  bool get isInSelectionMode => false;
}

class _Samples extends Fake with ChangeNotifier implements SampleBankState {
  _Samples(this.name, this.id);

  final String? name;
  final String? id;

  @override
  String? getSlotName(int slot) => name;

  @override
  SampleData getSampleData(int slot) => SampleData(
      loaded: true, volume: 1, pitch: 1, isProcessing: false, id: id);
}

class _Playback extends Fake with ChangeNotifier implements PlaybackState {
  @override
  bool song = false;
  bool get songMode => song;
  bool playing = false;
  @override
  bool get isPlaying => playing;
  void setPlaying(bool value) {
    playing = value;
    notifyListeners();
  }
}

class _App extends Fake with ChangeNotifier implements AppState {
  @override
  TutorialStep get activeTutorialStep => TutorialStep.none;
}

class _Mic extends Fake with ChangeNotifier implements MicRecordingState {
  @override
  int loopMode = 2;
  @override
  bool get wiredInput => false;
  @override
  bool get wiredOutput => false;
  @override
  bool get wiredInputAvailable => true;
  @override
  bool get wiredOutputAvailable => true;
  @override
  bool get canChangeRoute => !busy;
  @override
  Future<void> refreshAudioRoutes() async {}
  @override
  Future<void> setAudioRoute({bool? input, bool? output}) async {}

  @override
  void setLoopMode(int value) {
    loopMode = value;
    notifyListeners();
  }

  @override
  final levelNotifier = ValueNotifier<double>(0);
  @override
  final secondsNotifier = ValueNotifier<double>(0);
  @override
  void dispose() {
    levelNotifier.dispose();
    secondsNotifier.dispose();
    super.dispose();
  }

  final cycle = MicRecordingTransportCycle();
  @override
  bool get microphoneMode => cycle.microphoneMode;
  @override
  int? get selectedColumn => microphoneMode ? 0 : null;
  @override
  bool get armed => cycle.armed;
  bool capturing = false;
  int currentPhase = 1;
  int progressValue = 0;
  void beginCapture() {
    capturing = true;
    notifyListeners();
  }

  void finishIntoProcessing(int progress) {
    capturing = false;
    currentPhase = 3;
    progressValue = progress;
    notifyListeners();
  }

  @override
  bool get busy => capturing || (currentPhase >= 3 && currentPhase <= 6);
  @override
  bool get lockEditor => busy;
  @override
  bool get recording => capturing;
  @override
  bool get calibrating => false;
  @override
  int get phase => currentPhase;
  @override
  int get processingProgress => progressValue;
  @override
  double get level => 0;
  @override
  double get seconds => secondsNotifier.value;
  @override
  String? get message => currentPhase == 3
      ? 'Processing mic sample...'
      : armed
          ? 'REC armed'
          : 'Press REC to arm';
  @override
  int model = 2;
  @override
  bool isModelAvailable(int value) => value == 2 || value == 9 || value == 10;
  @override
  Future<void> selectMicrophoneMode() async {
    cycle.enable(arm: false);
    notifyListeners();
  }

  @override
  void selectSampleMode() {
    cycle.selectSampleMode();
    notifyListeners();
  }

  @override
  void toggleArmed() {
    capturing = false;
    cycle.armed = !cycle.armed;
    notifyListeners();
  }

  @override
  void setModel(int value) {
    model = value;
    notifyListeners();
  }
}

void main() {
  int editorTaps = 0;
  Future<(_Mic, _Playback)> pumpPanel(WidgetTester tester,
      {bool includeMic = true,
      bool startInMic = false,
      String? selectedSampleName,
      String? selectedSampleId}) async {
    final mic = _Mic();
    if (startInMic) mic.cycle.enable(arm: false);
    final playback = _Playback();
    final table = _Table();
    if (selectedSampleName != null) {
      table.cell.value = const CellData(
          sampleSlot: 0, volume: 1, pitch: 1, pan: 0.5, isProcessing: false);
    }
    final edit = _Edit();
    final samples = _Samples(selectedSampleName, selectedSampleId);
    final app = _App();
    final slider = SliderOverlayState();
    editorTaps = 0;
    addTearDown(() {
      for (final state in [mic, playback, table, edit, samples, app, slider]) {
        state.dispose();
      }
    });
    tester.view.physicalSize = const Size(375, 667);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<TableState>.value(value: table),
        ChangeNotifierProvider<EditState>.value(value: edit),
        ChangeNotifierProvider<SampleBankState>.value(value: samples),
        ChangeNotifierProvider<PlaybackState>.value(value: playback),
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<SliderOverlayState>.value(value: slider),
        if (includeMic)
          ChangeNotifierProvider<MicRecordingState>.value(value: mic),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                  child: MicrophoneEditorLock(
                      child: Center(
                child: TextButton(
                    onPressed: () => editorTaps++,
                    child: const Text('EDIT GRID')),
              ))),
              SizedBox(height: 105, child: SoundSettingsWidget.forCell()),
            ],
          ),
        ),
      ),
    ));
    return (mic, playback);
  }

  testWidgets('selected built-in sample shows spaces in the cell header',
      (tester) async {
    await pumpPanel(tester,
        selectedSampleName: 'sample_178%20BD2.flac',
        selectedSampleId: 'builtin.noise.clicks.178_bd2');
    expect(find.text('178 BD2'), findsOneWidget);
  });

  testWidgets('selected local sample keeps literal percent characters',
      (tester) async {
    await pumpPanel(tester,
        selectedSampleName: 'Hit%20.v2.AIFF', selectedSampleId: 'local_hit');
    expect(find.text('Hit%20.v2'), findsOneWidget);
  });

  Future<void> tapHeader(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Color headerFill(WidgetTester tester, String label) {
    final container = find
        .ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((widget) =>
              widget is Container && widget.decoration is BoxDecoration),
        )
        .first;
    return (tester.widget<Container>(container).decoration! as BoxDecoration)
        .color!;
  }

  testWidgets('cell switches MIC / SAMPLE and REC arms independently',
      (tester) async {
    final (mic, _) = await pumpPanel(tester);
    expect(find.text('SELECT SAMPLE'), findsOneWidget);
    expect(find.text('MIC'), findsOneWidget);
    final sampleIdleFill = headerFill(tester, 'SELECT SAMPLE');
    await tapHeader(tester, 'MIC');
    expect(headerFill(tester, 'MIC'), sampleIdleFill);
    expect(find.text('1-1'), findsOneWidget);
    expect(find.textContaining('Column'), findsNothing);
    expect(mic.microphoneMode, isTrue);
    expect(mic.armed, isFalse);
    expect(find.text('SAMPLE'), findsOneWidget);
    expect(find.text('SELECT SAMPLE'), findsNothing);
    expect(find.byType(MicrophoneRecordingStatus), findsOneWidget);
    expect(headerFill(tester, 'VOL'), AppColors.sequencerSurfaceRaised);
    expect(headerFill(tester, 'REC'), headerFill(tester, 'VOL'));
    await tapHeader(tester, 'REC');
    expect(mic.armed, isTrue);
    expect(headerFill(tester, 'REC'), AppColors.sequencerRecordArmed);
    await tapHeader(tester, 'REC');
    expect(mic.armed, isFalse);
    expect(headerFill(tester, 'REC'), headerFill(tester, 'VOL'));
    await tapHeader(tester, 'REC');
    await tapHeader(tester, 'SAMPLE');
    expect(mic.microphoneMode, isFalse);
    expect(mic.armed, isFalse);
    expect(find.text('SELECT SAMPLE'), findsOneWidget);
    expect(find.byType(GenericSlider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('live REC stops through the editor lock while playback continues',
      (tester) async {
    final (mic, playback) = await pumpPanel(tester);
    playback.setPlaying(true);
    await tester.tap(find.text('EDIT GRID'));
    expect(editorTaps, 1);
    await tapHeader(tester, 'MIC');
    await tapHeader(tester, 'REC');
    mic.beginCapture();
    await tester.pump();
    expect(headerFill(tester, 'REC'), AppColors.sequencerRecordActive);
    await tester.tap(find.text('EDIT GRID'), warnIfMissed: false);
    expect(editorTaps, 1);
    await tapHeader(tester, 'REC');
    expect(mic.armed, isFalse);
    expect(mic.capturing, isFalse);
    expect(playback.isPlaying, isTrue);
    await tester.tap(find.text('EDIT GRID'));
    expect(editorTaps, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MIC tile shows cleanup progress after REC stops',
      (tester) async {
    final (mic, _) = await pumpPanel(tester);
    await tapHeader(tester, 'MIC');
    mic.finishIntoProcessing(42);
    await tester.pump();
    expect(find.text('Processing mic sample...'), findsOneWidget);
    final status = tester.widget<MicrophoneRecordingStatus>(
        find.byType(MicrophoneRecordingStatus));
    expect(status.processing, isTrue);
    expect(status.processingProgress, .42);
    final bar = tester.widget<LinearProgressIndicator>(find.descendant(
        of: find.byType(MicrophoneRecordingStatus),
        matching: find.byType(LinearProgressIndicator)));
    expect(bar.value, .42);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MIC keeps VOL, KEY and PAN in the controller row',
      (tester) async {
    await pumpPanel(tester);
    await tapHeader(tester, 'MIC');
    await tapHeader(tester, 'VOL');
    expect(find.byType(GenericSlider), findsOneWidget);
    await tapHeader(tester, 'KEY');
    expect(find.byType(SemitoneWheelWidget), findsOneWidget);
    await tapHeader(tester, 'PAN');
    expect(find.byType(PanWheelWidget), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reopened MIC panel starts on mic status without selecting VOL',
      (tester) async {
    await pumpPanel(tester, startInMic: true);
    expect(find.byType(MicrophoneRecordingStatus), findsOneWidget);
    expect(headerFill(tester, 'MIC'), AppColors.sequencerActionIdle);
    expect(headerFill(tester, 'VOL'), AppColors.sequencerSurfaceRaised);
    await tapHeader(tester, 'VOL');
    expect(headerFill(tester, 'VOL'), AppColors.sequencerAccent);
    expect(find.byType(GenericSlider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('external MIC release restores the SAMPLE volume control',
      (tester) async {
    final (mic, _) = await pumpPanel(tester);
    await tapHeader(tester, 'MIC');
    mic.selectSampleMode();
    await tester.pump();
    expect(headerFill(tester, 'VOL'), AppColors.sequencerAccent);
    expect(find.byType(GenericSlider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings changes bundled models and exposes wired routes',
      (tester) async {
    final (mic, playback) = await pumpPanel(tester);
    await tapHeader(tester, 'MIC');
    await tapHeader(tester, 'SETTINGS');
    expect(find.text('Echo canceling'), findsOneWidget);
    expect(find.text('Vocal separation'), findsOneWidget);
    final selectedRow = tester.widget<Material>(
      find.ancestor(
        of: find.text('Echo canceling'),
        matching: find.byType(Material),
      ).first,
    );
    expect((selectedRow.shape as RoundedRectangleBorder).side, BorderSide.none);
    expect(find.text('No processing'), findsOneWidget);
    await tester.tap(find.byTooltip('About voice isolation'));
    await tester.pumpAndSettle();
    expect(find.textContaining('other vocals playing'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Enhanced'), findsNothing);
    expect(find.text('Overwrite'), findsNothing);
    expect(find.text('Overdub'), findsNothing);
    expect(find.text('Sub-tracks'), findsNothing);
    expect(find.text('Built-in microphone'), findsOneWidget);
    expect(find.textContaining('earphone'), findsNothing);
    await tester.tap(find.text('Vocal separation'));
    await tester.pump();
    expect(mic.model, 9);
    playback.setPlaying(true);
    await tester.pump();
    await tester.tap(find.text('Echo canceling'));
    await tester.pump();
    expect(mic.model, 9);
    await tester.scrollUntilVisible(find.text('Speaker'), 80,
        scrollable: find
            .descendant(
                of: find.byType(MicrophoneSampleSettingsOverlay),
                matching: find.byType(Scrollable))
            .first);
    expect(find.text('Speaker'), findsOneWidget);
    await tester.tap(find.byTooltip('Close microphone settings'));
    await tester.pumpAndSettle();
    expect(find.byType(MicrophoneSampleSettingsOverlay), findsNothing);
    expect(mic.microphoneMode, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sample controls still work without an iOS microphone provider',
      (tester) async {
    await pumpPanel(tester, includeMic: false);
    expect(find.text('SELECT SAMPLE'), findsOneWidget);
    expect(find.text('MIC'), findsNothing);
    expect(find.byType(GenericSlider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android and iPhone show the same microphone choices',
      (tester) async {
    int? choice;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MicrophoneSampleSettingsOverlay(
          model: 2,
          availableModels: const [2, 9, 10],
          canChangeModel: true,
          onModelChanged: (value) => choice = value,
        ),
      ),
    ));
    expect(find.text('No processing'), findsOneWidget);
    expect(find.text('Echo canceling'), findsOneWidget);
    expect(find.text('Filter only'), findsNothing);
    expect(find.text('Vocal separation'), findsOneWidget);
    await tester.tap(find.text('Vocal separation'));
    expect(choice, 9);
    expect(find.text('Built-in microphone'), findsOneWidget);
    expect(find.textContaining('Experimental'), findsNothing);
    await tester.tap(find.text('No processing'));
    expect(choice, 10);
    await tester.scrollUntilVisible(find.text('Speaker'), 80);
    expect(find.text('Speaker'), findsOneWidget);
    await tester.scrollUntilVisible(
        find.text('Bluetooth headphones are not supported currently.'), 80);
    expect(find.text('Refresh connected devices'), findsNothing);
    expect(find.textContaining('Stop playback before changing'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'wired routes are selectable and locked during a take on compact screens',
      (tester) async {
    for (final width in [230.0, 430.0, 768.0]) {
      tester.view.physicalSize = Size(width, 667);
      tester.view.devicePixelRatio = 1;
      bool? input, output;
      Future<void> show({bool enabled = true}) => tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: MicrophoneSampleSettingsOverlay(
              key: ValueKey('$width/$enabled'),
              model: 10,
              availableModels: const [10],
              canChangeModel: enabled,
              onModelChanged: (_) {},
              wiredInputAvailable: true,
              wiredOutputAvailable: true,
              canChangeRoute: enabled,
              onInputChanged: (value) => input = value,
              onOutputChanged: (value) => output = value,
            )),
          ));
      await show();
      await tester.ensureVisible(find.text('Wired microphone'));
      await tester.tap(find.text('Wired microphone'));
      expect(input, isTrue);
      await tester.scrollUntilVisible(find.text('Wired headphones'), 80);
      await tester.pump();
      await tester.tap(find.text('Wired headphones'));
      expect(output, isTrue);
      input = null;
      output = null;
      await show(enabled: false);
      await tester.ensureVisible(find.text('Wired microphone'));
      await tester.tap(find.text('Wired microphone'));
      await tester.scrollUntilVisible(find.text('Wired headphones'), 80);
      await tester.pump();
      await tester.tap(find.text('Wired headphones'));
      expect(input, isNull);
      expect(output, isNull);
      expect(tester.takeException(), isNull);
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('MODE choices fit compact and wide control panels',
      (tester) async {
    final (mic, _) = await pumpPanel(tester, startInMic: true);
    await tapHeader(tester, 'MODE');
    for (final width in [230.0, 320.0, 430.0, 768.0]) {
      tester.view.physicalSize = Size(width, 667);
      await tester.pump();
      for (final label in ['Overwrite', 'Overdub', 'Sub-tracks']) {
        final rect = tester.getRect(find.text(label));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        final button = find
            .ancestor(
                of: find.text(label),
                matching: find.byWidgetPredicate(
                    (w) => w is Container && w.decoration is BoxDecoration))
            .first;
        final bounds = tester.getRect(button);
        expect(bounds.height, lessThanOrEqualTo(32));
        expect(bounds.width, lessThanOrEqualTo(100));
        await tester.tap(find.text(label));
        await tester.pump();
      }
      expect(mic.loopMode, 2);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('MODE sits after REC and opens three choices below the header',
      (tester) async {
    final (mic, playback) = await pumpPanel(tester);
    await tapHeader(tester, 'MIC');
    await tapHeader(tester, 'MODE');
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Sub-tracks'), findsOneWidget);
    expect(find.text('Overwrite'), findsOneWidget);
    expect(find.text('Overdub'), findsOneWidget);
    expect(mic.loopMode, 2);
    expect(headerFill(tester, 'Sub-tracks'), AppColors.sequencerAccent);
    expect(tester.getTopLeft(find.text('REC')).dx,
        lessThan(tester.getTopLeft(find.text('MODE')).dx));
    expect(tester.getTopLeft(find.text('MODE')).dx,
        lessThan(tester.getTopLeft(find.text('VOL')).dx));
    expect(tester.getTopLeft(find.text('Sub-tracks')).dy,
        greaterThan(tester.getBottomLeft(find.text('MODE')).dy));
    await tester.tap(find.text('Overdub'));
    await tester.pump();
    expect(mic.loopMode, 1);
    playback.setPlaying(true);
    await tester.pump();
    await tester.tap(find.text('Overwrite'));
    expect(mic.loopMode, 0);
    playback.setPlaying(false);
    playback.song = true;
    playback.notifyListeners();
    await tester.pump();
    expect(find.text('Tap ↻ for Overwrite or Overdub'), findsOneWidget);
    expect(headerFill(tester, 'Sub-tracks'), AppColors.sequencerAccent);
    await tester.tap(find.text('Overdub'));
    expect(mic.loopMode, 0);
    playback.song = false;
    playback.notifyListeners();
    await tester.pump();
    expect(find.text('Tap ↻ for Overwrite or Overdub'), findsNothing);
    await tester.tap(find.text('Overdub'));
    expect(mic.loopMode, 1);
    expect(tester.takeException(), isNull);
  });
}
