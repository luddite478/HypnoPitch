import 'dart:ffi' as ffi;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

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
import 'package:hypnopitch/widgets/sequencer/v1/microphone_sample_settings_overlay.dart';
import 'package:hypnopitch/widgets/sequencer/v1/sound_settings.dart';
import 'package:hypnopitch/widgets/sequencer/v1/wheel_select_widget.dart';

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
  Set<int> get selectedCells => {0};
  @override
  bool get isInSelectionMode => false;
}

class _Samples extends Fake with ChangeNotifier implements SampleBankState {}

class _Playback extends Fake with ChangeNotifier implements PlaybackState {
  bool playing = false;
  @override
  bool get isPlaying => playing;
}

class _App extends Fake with ChangeNotifier implements AppState {
  @override
  TutorialStep get activeTutorialStep => TutorialStep.none;
}

class _Mic extends Fake with ChangeNotifier implements MicRecordingState {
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
  bool get armed => cycle.armed;
  @override
  bool get busy => false;
  @override
  bool get recording => false;
  @override
  bool get calibrating => false;
  @override
  int get phase => 1;
  @override
  double get level => 0;
  @override
  String? get message => armed ? 'REC armed' : 'Press REC to arm';
  @override
  int model = 2;
  @override
  bool isModelAvailable(int value) => value == 2 || value == 9;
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
  Future<(_Mic, _Playback)> pumpPanel(WidgetTester tester,
      {bool includeMic = true}) async {
    final mic = _Mic();
    final playback = _Playback();
    final table = _Table();
    final edit = _Edit();
    final samples = _Samples();
    final app = _App();
    final slider = SliderOverlayState();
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
        if (includeMic) ChangeNotifierProvider<MicRecordingState>.value(value: mic),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(height: 105, child: SoundSettingsWidget.forCell()),
          ),
        ),
      ),
    ));
    return (mic, playback);
  }

  Future<void> tapHeader(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('cell switches MIC / SAMPLE and REC arms independently',
      (tester) async {
    final (mic, _) = await pumpPanel(tester);
    expect(find.text('SELECT SAMPLE'), findsOneWidget);
    expect(find.text('MIC'), findsOneWidget);
    await tapHeader(tester, 'MIC');
    expect(mic.microphoneMode, isTrue);
    expect(mic.armed, isFalse);
    expect(find.text('SAMPLE'), findsOneWidget);
    expect(find.text('SELECT SAMPLE'), findsNothing);
    expect(find.byType(MicrophoneRecordingStatus), findsOneWidget);
    await tapHeader(tester, 'REC');
    expect(mic.armed, isTrue);
    await tapHeader(tester, 'REC');
    expect(mic.armed, isFalse);
    await tapHeader(tester, 'REC');
    await tapHeader(tester, 'SAMPLE');
    expect(mic.microphoneMode, isFalse);
    expect(mic.armed, isFalse);
    expect(find.text('SELECT SAMPLE'), findsOneWidget);
    expect(find.byType(GenericSlider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MIC keeps VOL, PITCH and PAN in the controller row',
      (tester) async {
    await pumpPanel(tester);
    await tapHeader(tester, 'MIC');
    await tapHeader(tester, 'VOL');
    expect(find.byType(GenericSlider), findsOneWidget);
    await tapHeader(tester, 'PITCH');
    expect(find.byType(SemitoneWheelWidget), findsOneWidget);
    await tapHeader(tester, 'PAN');
    expect(find.byType(PanWheelWidget), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings changes bundled models and shows only built-in routes',
      (tester) async {
    final (mic, playback) = await pumpPanel(tester);
    await tapHeader(tester, 'MIC');
    await tapHeader(tester, 'SETTINGS');
    expect(find.text('DTLN 512'), findsOneWidget);
    expect(find.text('NKF → Vocals'), findsOneWidget);
    expect(find.text('Enhanced'), findsNothing);
    expect(find.text('Built-in microphone'), findsOneWidget);
    expect(find.text('Phone speakers'), findsOneWidget);
    expect(find.textContaining('earphone'), findsNothing);
    await tester.tap(find.text('NKF → Vocals'));
    await tester.pump();
    expect(mic.model, 9);
    playback.playing = true;
    playback.notifyListeners();
    await tester.pump();
    await tester.tap(find.text('DTLN 512'));
    await tester.pump();
    expect(mic.model, 9);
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
}
