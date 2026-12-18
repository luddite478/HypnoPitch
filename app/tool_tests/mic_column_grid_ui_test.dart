import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:ui' as ui;
import 'package:ffi/ffi.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hypnopitch/widgets/sequencer/v1/edit_buttons_widget.dart';
import 'package:hypnopitch/widgets/sequencer/v1/section_settings_widget.dart';
import 'package:hypnopitch/widgets/sequencer/v1/selection_outline.dart';
import 'package:hypnopitch/widgets/sequencer/v1/track_dialogs.dart';
import 'package:hypnopitch/widgets/sequencer/v1/sound_settings.dart';
import 'package:hypnopitch/widgets/sequencer/v1/generic_slider.dart';
import 'package:hypnopitch/state/sequencer/slider_overlay.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:provider/provider.dart';
import 'package:hypnopitch/ffi/table_bindings.dart';
import 'package:hypnopitch/ffi/sample_bank_bindings.dart';
import 'package:hypnopitch/state/app_state.dart';
import 'package:hypnopitch/state/app_theme_state.dart';
import 'package:hypnopitch/utils/app_colors.dart';
import 'package:hypnopitch/state/sequencer/edit.dart';
import 'package:hypnopitch/state/sequencer/mic_recording.dart';
import 'package:hypnopitch/state/sequencer/mic_recording_grid_fill.dart';
import 'package:hypnopitch/state/sequencer/multitask_panel.dart';
import 'package:hypnopitch/state/sequencer/playback.dart';
import 'package:hypnopitch/state/sequencer/sample_bank.dart';
import 'package:hypnopitch/state/sequencer/section_settings.dart';
import 'package:hypnopitch/state/sequencer/table.dart';
import 'package:hypnopitch/state/sequencer/undo_redo.dart';
import 'package:hypnopitch/state/sequencer/ui_selection.dart';
import 'package:hypnopitch/widgets/sequencer/v1/section_management_widget.dart';
import 'package:hypnopitch/widgets/sequencer/v1/sequencer_body.dart';
import 'package:hypnopitch/widgets/sequencer/v1/sound_grid_widget.dart';
import 'package:hypnopitch/widgets/sequencer/v1/subtrack_column_fill.dart';
import 'package:hypnopitch/widgets/sequencer/v1/select_settings_widget.dart';
import 'mic_lane_asset_fixture.dart';

class _Table extends Fake with ChangeNotifier implements TableState {
  int steps = 8;
  int recordedRow = 0;
  final extraCells = <int, ffi.Pointer<Cell>>{};
  final otherCells = <(int, int), ffi.Pointer<Cell>>{};
  final resizeActions = <SectionResizeAction>[];
  Completer<void>? resizeGate;
  @override
  Future<int> resizeSection(SectionResizeAction action) async {
    resizeActions.add(action);
    await resizeGate?.future;
    steps = switch (action) {
      SectionResizeAction.addRow => steps + 1,
      SectionResizeAction.removeRow => steps - 1,
      SectionResizeAction.doubleContents => steps * 2,
      SectionResizeAction.halveContents => (steps + 1) ~/ 2,
    };
    notifyListeners();
    return 0;
  }

  final cleared = <(int, int)>[];
  @override
  void runCellBatchEdit(void Function() edits, {bool recordUndo = true}) =>
      edits();
  @override
  void markBatchStepTouched(int step) {}
  @override
  void clearCell(int step, int col, {bool undoRecord = true}) {
    cleared.add((step, col));
    getCellPointer(step, col).ref.sample_slot = -1;
    nativeState.ref.content_epoch++;
  }

  @override
  void setCell(int step, int col, int slot, double volume, double pitch,
      {double pan = -1, bool undoRecord = true, bool? playOnce}) {
    final pointer = calloc<Cell>();
    addTearDown(() => calloc.free(pointer));
    pointer.ref.sample_slot = slot;
    pointer.ref.settings.volume = volume;
    pointer.ref.settings.pitch = pitch;
    pointer.ref.settings.pan = pan;
    pointer.ref.play_once = playOnce == true ? 1 : 0;
    otherCells[(step, col)] = pointer;
    nativeState.ref.content_epoch++;
  }

  @override
  bool setMicCellMetadata(int step, int col,
      {required int startFrame,
      required int passCount,
      required int sectionFrames}) {
    final c = getCellPointer(step, col);
    c.ref.mic_start_frame = startFrame;
    c.ref.mic_pass_count = passCount;
    c.ref.mic_section_frames = sectionFrames;
    return true;
  }

  bool muted = false, soloed = false;
  final nativeState = calloc<NativeTableState>();
  final nativeCell = calloc<Cell>();
  final recordedCell = calloc<Cell>();
  final recordedNotifier = ValueNotifier(CellData.fromPointer(ffi.nullptr));
  final int recordedSteps;
  final cell = ValueNotifier(CellData.fromPointer(ffi.nullptr));
  _Table({this.recordedSteps = 0, int recordedPasses = 16}) {
    nativeCell.ref.sample_slot = -1;
    recordedCell.ref.sample_slot = 0;
    recordedCell.ref.settings.volume = -1;
    recordedCell.ref.settings.pan = -1;
    recordedCell.ref.mic_pass_count = recordedPasses;
    recordedCell.ref.mic_section_frames = recordedSteps * 6000 * recordedPasses;
    recordedNotifier.value = CellData.fromPointer(recordedCell);
  }
  @override
  int get sectionsCount => sectionLengths?.length ?? 1;
  @override
  bool get hasCopiedSection => copiedSection != null;
  int? copiedSection;
  @override
  void copySectionToClipboard(int sectionIndex) {
    copiedSection = sectionIndex;
    notifyListeners();
  }
  @override
  bool canPasteSection(int targetSection) =>
      copiedSection != null &&
      targetSection >= 0 &&
      targetSection < sectionsCount &&
      targetSection != copiedSection;
  @override
  bool pasteSection(int targetSection) {
    if (!canPasteSection(targetSection)) return false;
    final lengths = sectionLengths!;
    lengths[targetSection] = lengths[copiedSection!];
    notifyListeners();
    return true;
  }
  @override
  bool pasteSectionAfter(int afterIndex) {
    final lengths = sectionLengths!;
    final position = afterIndex + 1;
    sectionLengths = [...lengths]..insert(position, lengths[copiedSection!]);
    setUiSelectedSection(position);
    return true;
  }
  List<int>? sectionLengths;
  int selectedSection = 0;
  @override
  ffi.Pointer<NativeTableState> getTableStatePtr() => nativeState;
  @override
  ffi.Pointer<Cell> getCellPointer(int step, int col) =>
      otherCells[(step, col)] ??
      (col != 1
          ? nativeCell
          : extraCells[step] ??
              (recordedSteps > 0 && step == recordedRow
                  ? recordedCell
                  : nativeCell));
  @override
  final uiSelectedLayerNotifier = ValueNotifier(0);
  @override
  final layerModeNotifier = ValueNotifier(LayerMode.sequence);
  @override
  int get uiSelectedSection => selectedSection;
  @override
  void setUiSelectedSection(int section) {
    selectedSection = section;
    notifyListeners();
  }
  @override
  void appendSection({int? copyFrom, bool undoRecord = true}) {
    final steps = copyFrom == null
        ? TableState.defaultSectionSteps
        : getSectionStepCount(copyFrom);
    sectionLengths = [...sectionLengths!, steps];
    setUiSelectedSection(sectionsCount - 1);
  }
  @override
  int get uiSelectedLayer => uiSelectedLayerNotifier.value;
  int layerCount = 1;
  @override
  int get totalLayers => layerCount;
  @override
  List<int> get uiSoundGridOrder => List.generate(layerCount, (i) => i);
  @override
  SoundGridViewMode get uiSoundGridViewMode => SoundGridViewMode.flat;
  @override
  LayerMode getLayerMode(int layer) => LayerMode.sequence;
  @override
  bool isLayerMuted(int layer) => false;
  @override
  bool isLayerSoloed(int layer) => false;
  @override
  bool isLayerColumnMuted(int layer, int col) => col == 1 && muted;
  @override
  bool isLayerColumnSoloed(int layer, int col) => col == 1 && soloed;
  @override
  List<int> getVisibleCols([int? layer]) => [0, 1, 2, 3];
  @override
  int getSectionStartStep([int? section]) =>
      sectionLengths
          ?.take(section ?? selectedSection)
          .fold<int>(0, (a, b) => a + b) ??
      0;
  @override
  int getSectionStepCount([int? section]) =>
      sectionLengths?[section ?? selectedSection] ?? steps;
  final _sectionFades = <int, ({int fadeIn, int fadeOut})>{};
  final _sectionVolumes = <int, int>{};
  @override
  int sectionVolume(int index) => _sectionVolumes[index] ?? 100;
  @override
  void setSectionVolume(int index, int percent, {bool undoRecord = true}) {
    _sectionVolumes[index] = percent;
    notifyListeners();
  }
  @override
  ({int fadeIn, int fadeOut}) sectionFades(int index) =>
      _sectionFades[index] ?? (fadeIn: 0, fadeOut: 0);
  @override
  void setSectionFades(int index, int fadeIn, int fadeOut, {bool undoRecord = true}) {
    _sectionFades[index] = (fadeIn: fadeIn, fadeOut: fadeOut);
    notifyListeners();
  }
  @override
  int get maxSteps => 256;
  @override
  int get maxCols => 20;
  @override
  int getLayerStartCol([int? layer]) => 0;
  @override
  ValueNotifier<CellData> getCellNotifier(int step, int col) {
    final pointer = getCellPointer(step, col);
    if (pointer == recordedCell) return recordedNotifier;
    return pointer.ref.sample_slot >= 0
        ? ValueNotifier(CellData.fromPointer(pointer))
        : cell;
  }
  @override
  void uiHandlePadPress(int index) {}
  @override
  void setUiSelectedLayer(int layer) => uiSelectedLayerNotifier.value = layer;
  @override
  void uiBringGridToFront(int layer) {}
  @override
  void dispose() {
    calloc.free(nativeState);
    calloc.free(nativeCell);
    calloc.free(recordedCell);
    recordedNotifier.dispose();
    cell.dispose();
    uiSelectedLayerNotifier.dispose();
    layerModeNotifier.dispose();
    super.dispose();
  }
}

class _Playback extends Fake with ChangeNotifier implements PlaybackState {
  final _Table table;
  _Playback(this.table);

  @override
  final voicePositionNotifier = ValueNotifier(0);
  final sourceFrames = <int, int>{};
  @override
  int getCellPlaybackFrame(int step, int col) =>
      playing ? sourceFrames[col] ?? 0 : -1;
  @override
  final currentStepNotifier = ValueNotifier(-1);
  double sectionPosition = -1;
  @override
  double sectionPlaybackPosition(int section) => sectionPosition;
  @override
  final currentSectionNotifier = ValueNotifier(0);
  @override
  final currentSectionLoopNotifier = ValueNotifier(0);
  @override
  final loopModePassNotifier = ValueNotifier(0);
  @override
  final currentSectionLoopsNumNotifier = ValueNotifier(4);
  @override
  final songModeNotifier = ValueNotifier(false);
  final sectionSeeks = <int>[];
  @override
  void switchToSection(int targetIndex) => sectionSeeks.add(targetIndex);
  @override
  void selectSection(int section) {
    switchToSection(section);
    table.setUiSelectedSection(section);
  }
  @override
  bool playing = false;
  @override
  bool get isPlaying => playing;
  @override
  final bpmNotifier = ValueNotifier(120);
  @override
  int get bpm => bpmNotifier.value;
  @override
  int get currentSection => section;
  int section = 0;
  @override
  int get currentSectionLoop => 0;
  bool song = false;
  @override
  bool get songMode => song;
  @override
  int getSectionLoopsNum(int section) => repeats;
  int repeats = 4;
  @override
  void setSectionLoopsNum(int section, int value) {
    repeats = value;
    currentSectionLoopsNumNotifier.value = value;
  }
  @override
  void dispose() {
    bpmNotifier.dispose();
    currentStepNotifier.dispose();
    currentSectionNotifier.dispose();
    currentSectionLoopNotifier.dispose();
    loopModePassNotifier.dispose();
    currentSectionLoopsNumNotifier.dispose();
    voicePositionNotifier.dispose();
    songModeNotifier.dispose();
    super.dispose();
  }
}

class _Samples extends Fake with ChangeNotifier implements SampleBankState {
  final nativeState = calloc<NativeSampleBankState>();
  final String? filePath;
  final int mode;
  final String? sampleId;
  final volume = ValueNotifier(1.0), pitch = ValueNotifier(1.0);
  @override
  ValueNotifier<double> getSampleVolumeNotifier(int slot) => volume;
  @override
  ValueNotifier<double> getSamplePitchNotifier(int slot) => pitch;
  _Samples({this.filePath, this.mode = 2, this.sampleId});
  @override
  SampleData getSampleData(int slot) => SampleData(
      loaded: true,
      volume: 1,
      pitch: 1,
      isProcessing: false,
      id: slot == 1 ? null : sampleId,
      micMode: slot == 1 ? -1 : mode,
      micPassCount: 16,
      filePath: filePath);
  @override
  ffi.Pointer<NativeSampleBankState> getSampleBankStatePtr() => nativeState;
  @override
  List<Color> get uiBankColors => [Colors.orange];
  @override
  void dispose() {
    volume.dispose();
    pitch.dispose();
    calloc.free(nativeState);
    super.dispose();
  }
}

class _App extends Fake with ChangeNotifier implements AppState {
  @override
  bool get isTutorialRunning => activeTutorialStep != TutorialStep.none;
  @override
  final sectionCreatePrimaryButtonTutorialKey = GlobalKey();
  @override
  final selectModeButtonTutorialKey = GlobalKey();
  @override
  final jumpButtonTutorialKey = GlobalKey();
  @override
  final deleteButtonTutorialKey = GlobalKey();
  @override
  final copyButtonTutorialKey = GlobalKey();
  @override
  final pasteButtonTutorialKey = GlobalKey();
  @override
  void completeSelectModeInfoStep() {}
  @override
  void markJumpAction() {}
  @override
  void markCopyAction() {}
  @override
  void markJumpValueCopyAction() {}
  @override
  void markPasteAction() {}
  @override
  void markJumpValuePasteAction() {}
  @override
  TutorialStep activeTutorialStep = TutorialStep.none;
  @override
  final sampleGridTutorialKey = GlobalKey();
  @override
  final firstCellTutorialKey = GlobalKey();
  @override
  final layersRowTutorialKey = GlobalKey();
  @override
  final layerTabTutorialKey = GlobalKey();
  @override
  final gridStepRowControlsTutorialKey = GlobalKey();
  @override
  final sectionStepsIncreaseTutorialKey = GlobalKey();
  @override
  bool get showSectionTwoStepsIncreasePointer => true;
  @override
  bool get showSectionTwoStepsDecreasePointer => false;

  void showTutorialStep(TutorialStep step) {
    activeTutorialStep = step;
    notifyListeners();
  }
  @override
  bool get isLayersTabDone => false;
  @override
  bool get isLayersMuteDone => false;
  @override
  bool get isLayersUnmuteDone => false;
  @override
  bool get showJumpValueTwoPointer => false;
  @override
  bool get showJumpCopyPointer => false;
  @override
  bool get showJumpPasteTargetCellPointer => false;
  @override
  bool get showJumpPasteButtonOnlyPointer => false;
  @override
  bool get showTutorialPromptThisSession => false;
  @override
  bool canInteractWithTutorialTarget(TutorialInteractionTarget target) => true;
}

class _Mic extends Fake with ChangeNotifier implements MicRecordingState {
  @override
  final EditState edit;
  final TableState table;
  _Mic(this.edit, this.table) {
    edit.addListener(_onEditSelection);
  }
  void _onEditSelection() {
    if (!edit.hasSelection) {
      selectedColumn = null;
      notifyListeners();
    }
  }

  @override
  bool microphoneMode = true;
  @override
  bool busy = false;
  @override
  bool get lockEditor => busy;
  @override
  int? selectedColumn = 1;
  int lap = 0;
  @override
  int activeSubtrackForSection(int section) => lap;
  MicRecordingGridFill? fill;
  void refresh() => notifyListeners();
  @override
  MicRecordingGridFill? gridFillForSection(int section) => fill;
  @override
  void selectColumn(int col, {int row = 0}) {
    selectedColumn = col;
    edit.selectMicLane(col, 0, table.getSectionStepCount(table.uiSelectedSection));
    notifyListeners();
  }

  @override
  void dispose() {
    edit.removeListener(_onEditSelection);
    super.dispose();
  }
}

void main() {
  setUp(() => dotenv.testLoad(fileInput: 'LOG_LEVEL=error'));
  final captureKey = GlobalKey();
  late _Mic mic;
  late _Playback playback;
  late EditState edit;
  late MultitaskPanelState panel;
  late _Samples samples;

  Future<_Table> pumpGrid(WidgetTester tester,
      {int steps = 8,
      int recordedSteps = 0,
      int recordedPasses = 16,
      String? filePath,
      int mode = 2,
      String? sampleId,
      bool selectPanel = false,
      List<int>? sectionLengths,
      _App? tutorialApp,
      ValueNotifier<ThemeData>? appearance,
      Size size = const Size(375, 400),
      double textScale = 1,
      bool disableAnimations = false,
      bool loopPanel = false,
      bool editPanel = false,
      bool masterPanel = false,
      int layers = 1,
      VoidCallback? onOpenNavMenu,
      ValueChanged<Rect>? onTrackMenu}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final table =
        _Table(recordedSteps: recordedSteps, recordedPasses: recordedPasses)
          ..steps = steps
          ..sectionLengths = sectionLengths
          ..layerCount = layers;
    final selection = UiSelectionState();
    edit = EditState(table, selection)..selectSingleCell(1);
    mic = _Mic(edit, table);
    playback = _Playback(table);
    samples = _Samples(filePath: filePath, mode: mode, sampleId: sampleId);
    final app = tutorialApp ?? _App();
    panel = MultitaskPanelState();
    final sectionSettings = SectionSettingsState();
    final undo = UndoRedoState();
    addTearDown(() {
      for (final state in [
        mic,
        edit,
        table,
        selection,
        playback,
        samples,
        app,
        panel,
        sectionSettings,
        undo,
      ]) {
        state.dispose();
      }
    });
    final theme = appearance ?? ValueNotifier(classicTheme);
    if (appearance == null) addTearDown(theme.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<TableState>.value(value: table),
        ChangeNotifierProvider<EditState>.value(value: edit),
        ChangeNotifierProvider<MicRecordingState>.value(value: mic),
        ChangeNotifierProvider<PlaybackState>.value(value: playback),
        if (masterPanel || loopPanel)
          ChangeNotifierProvider(create: (_) => SliderOverlayState()),
        ChangeNotifierProvider<SampleBankState>.value(value: samples),
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<UiSelectionState>.value(value: selection),
        ChangeNotifierProvider<MultitaskPanelState>.value(value: panel),
        ChangeNotifierProvider<SectionSettingsState>.value(
            value: sectionSettings),
        ChangeNotifierProvider<UndoRedoState>.value(value: undo),
      ],
      child: ValueListenableBuilder<ThemeData>(
        valueListenable: theme,
        builder: (context, theme, child) => MaterialApp(
          theme: theme,
          themeAnimationDuration: Duration.zero,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: disableAnimations,
            ),
            child: child!,
          ),
          home: child,
        ),
        child: Scaffold(
              body: RepaintBoundary(
                  key: captureKey,
                  child: Column(children: [
                    if (sectionLengths != null)
                      const SizedBox(
                          height: 70, child: SectionManagementWidget()),
                    Expanded(
                      child: sectionLengths == null
                          ? const SampleGridWidget()
                          : SequencerBody(
                              onOpenNavMenu: onOpenNavMenu,
                              onTrackMenu: onTrackMenu,
                            ),
                    ),
                    if (editPanel)
                      const SizedBox(height: 60, child: EditButtonsWidget()),
                    if (loopPanel)
                      SizedBox(
                        height: 104,
                        child: SectionSettingsWidget(closeAction: () {}),
                      ),
                    if (selectPanel)
                      const SizedBox(
                          height: 150, child: SelectSettingsWidget()),
                    if (masterPanel)
                      SizedBox(height: 104, child: SoundSettingsWidget.forMaster()),
                  ])))),
    ));
    expect(tester.takeException(), isNull);
    return table;
  }

  testWidgets('score rows retain the scroll anchor and four sample columns',
      (tester) async {
    final theme = ValueNotifier(classicTheme);
    addTearDown(theme.dispose);
    await pumpGrid(tester, steps: 48, appearance: theme);
    final list = find.byType(ListView);
    final controller = tester.widget<ListView>(list).controller!;
    controller.jumpTo(180);
    await tester.pump();
    final selected = edit.selectedCells.toSet();

    theme.value = charcoalScoreTheme;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<ListView>(list).controller, same(controller));
    expect(controller.offset, 240);
    expect(edit.selectedCells, selected);
    final dots = find.text('·').evaluate().where((element) {
      final box = element.renderObject! as RenderBox;
      return (box.localToGlobal(Offset.zero).dy -
          tester.getTopLeft(find.text('8')).dy).abs() < 10;
    });
    expect(dots.length, 4);

    theme.value = classicTheme;
    await tester.pumpAndSettle();
    expect(controller.offset, 180);
  });

  for (final width in [280.0, 320.0, 390.0]) {
    testWidgets('score fits grid padding, row numbers, and loop arrows at ${width.toInt()} dp',
        (tester) async {
      final theme = ValueNotifier(charcoalScoreTheme);
      addTearDown(theme.dispose);
      await pumpGrid(tester, steps: 140, appearance: theme,
          size: Size(width, 465), textScale: 2, loopPanel: true);
      playback.setSectionLoopsNum(0, 1);
      final list = find.byType(ListView);
      tester.widget<ListView>(list).controller!.jumpTo(99 * 40);
      await tester.pumpAndSettle();

      final number = find.text('100');
      final first = find.byKey(const ValueKey('grid-cell-0-99-0'));
      final next = find.byKey(const ValueKey('grid-cell-0-100-0'));
      final secondColumn = find.byKey(const ValueKey('grid-cell-0-99-1'));
      final last = find.byKey(const ValueKey('grid-cell-0-99-3'));
      final viewport = tester.getRect(list);
      expect(tester.getRect(number).right, lessThan(tester.getRect(first).left));
      expect(tester.getRect(next).top - tester.getRect(first).bottom, 8);
      expect(tester.getRect(first).left - viewport.left, closeTo(28 + 6, .01));
      expect(tester.getRect(secondColumn).left - tester.getRect(first).right,
          closeTo(4, .01));
      expect(viewport.right - tester.getRect(last).right, closeTo(6, .01));
      expect(tester.getSize(first).height, 32);

      final decrease = find.byIcon(Icons.chevron_left);
      final increase = find.byIcon(Icons.chevron_right);
      expect(tester.widget<Icon>(decrease).color, AppAppearance.score.sequencerLightText);
      await tester.tap(decrease);
      expect(playback.repeats, 1);
      await tester.tap(increase);
      expect(playback.repeats, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('active Score edit controls have a solid fill and readable text',
      (tester) async {
    final theme = ValueNotifier(charcoalScoreTheme);
    addTearDown(theme.dispose);
    await pumpGrid(tester, appearance: theme, size: const Size(280, 465),
        textScale: 2, editPanel: true);

    for (final label in ['SELECT', 'JUMP 0']) {
      final text = find.text(label);
      await tester.tap(text);
      await tester.pump();
      expect(tester.widget<Text>(text).style!.color,
          AppAppearance.score.filledActionText);
      final surfaces = find.ancestor(of: text, matching: find.byType(Container));
      final fills = surfaces.evaluate()
          .map((e) => (e.widget as Container).decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.color);
      expect(fills, contains(AppAppearance.score.sequencerAccent));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('score cells paint pan and volume and selection sends haptics',
      (tester) async {
    final theme = ValueNotifier(charcoalScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(tester, appearance: theme);
    table.setCell(0, 0, 1, -1, 1, pan: 0);
    table.setCell(0, 1, 1, .65, 1, pan: 1);
    table.setCell(0, 2, 1, .35, 1);
    table.notifyListeners();
    await tester.pump();
    final cell = find.byKey(const ValueKey('grid-cell-0-0-0'));
    BoxDecoration surface(Finder target) {
      final surfaces =
          find.descendant(of: target, matching: find.byType(Container));
      return surfaces.evaluate().map((element) => (element.widget as Container).decoration)
          .whereType<BoxDecoration>().firstWhere((decoration) => decoration.color != null);
    }
    final rightCell = find.byKey(const ValueKey('grid-cell-0-0-1'));
    final centerCell = find.byKey(const ValueKey('grid-cell-0-0-2'));
    final full = surface(cell).gradient! as LinearGradient;
    final right = surface(rightCell).gradient! as LinearGradient;
    expect(full.begin, Alignment.centerLeft);
    expect(right.begin, Alignment.centerRight);
    expect(surface(centerCell).gradient, isNull);

    samples.volume.value = .35;
    await tester.pump();
    final mid = surface(cell).gradient! as LinearGradient;
    expect(mid.colors.first.computeLuminance(),
        lessThan(full.colors.first.computeLuminance()));
    expect(mid.colors.last.computeLuminance(),
        lessThan(full.colors.last.computeLuminance()));
    expect(surface(rightCell).gradient, right);
    samples.volume.value = 0;
    await tester.pump();
    expect(surface(cell).gradient, isNull);
    expect(surface(cell).color, AppAppearance.score.sequencerCellEmpty);
    expect(find.textContaining('V35'), findsNothing);

    final haptics = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform, (call) async { haptics.add(call); return null; });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(cell);
    expect(haptics.any((call) => call.method == 'HapticFeedback.vibrate' &&
        call.arguments == 'HapticFeedbackType.selectionClick'), isTrue);
  });

  PageController sectionPager(WidgetTester tester) =>
      tester.widget<PageView>(find.byType(PageView)).controller!;

  testWidgets('tutorial keeps the top-left menu reachable', (tester) async {
    final app = _App()..showTutorialStep(TutorialStep.sequencerSelectSampleHint);
    var opened = 0;
    await pumpGrid(tester,
        sectionLengths: [8], tutorialApp: app, onOpenNavMenu: () => opened++);
    await tester.tap(find.byIcon(Icons.menu));
    expect(opened, 1);

    mic.busy = true;
    mic.refresh();
    await tester.pump();
    await tester.tap(find.byIcon(Icons.menu), warnIfMissed: false);
    expect(opened, 1);
  });

  testWidgets('loop counter wraps at the configured repeat count', (tester) async {
    await pumpGrid(tester, sectionLengths: [8]);
    playback.setSectionLoopsNum(0, 2);
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);
    playback.loopModePassNotifier.value = 1;
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
    playback.loopModePassNotifier.value = 2;
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);

    playback.songModeNotifier.value = true;
    playback.currentSectionLoopNotifier.value = 1;
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
  });

  testWidgets('blank red button fills its rail slot and accepts taps at the edge',
      (tester) async {
    Rect? anchor;
    await pumpGrid(tester,
        sectionLengths: [8], onTrackMenu: (rect) => anchor = rect);
    final button = find.byKey(const ValueKey('track-menu'));
    final loopButton = find.ancestor(
        of: find.byIcon(Icons.repeat), matching: find.byType(InkWell));
    final loopSurface = tester.element(loopButton)
        .findAncestorWidgetOfExactType<Container>()!;
    final bounds = tester.getRect(button);
    final loopSize = tester.getSize(find.byWidget(loopSurface));
    expect(bounds.width, closeTo(loopSize.width, .01));
    expect(bounds.height, closeTo(loopSize.height, .01));
    final decoration =
        tester.widget<Container>(button).decoration as BoxDecoration;
    expect(decoration.color, const Color(0xFF80454A));
    expect(find.descendant(of: button, matching: find.byType(Icon)), findsNothing);

    await tester.tapAt(bounds.topLeft + const Offset(3, 3));
    expect(anchor, bounds);
  });

  testWidgets('matte rail opens the anchored track menu',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    final impacts = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform, (call) async { impacts.add(call); return null; });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    int taps() => impacts.where((call) =>
        call.method == 'HapticFeedback.vibrate' &&
        call.arguments == 'HapticFeedbackType.lightImpact').length;
    TrackMenuAction? action;
    bool? didConfirmReset;
    const menuKey = ValueKey('track-menu');
    await pumpGrid(
      tester,
      appearance: theme,
      sectionLengths: [8],
      onTrackMenu: (anchor) async {
        final context = tester.element(find.byKey(menuKey));
        action = await showTrackActionMenu(context, anchor);
        if (action == TrackMenuAction.reset && context.mounted) {
          didConfirmReset = await confirmTrackReset(context);
        }
      },
    );
    final menu = find.byKey(menuKey);
    final menuRect = tester.getRect(menu);
    expect(find.descendant(of: menu, matching: find.byIcon(Icons.more_horiz)),
        findsOneWidget);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(taps(), 1);
    expect(tester.getRect(find.text('EXPORT')).left, greaterThan(menuRect.right));
    expect(tester.getRect(find.text('EXPORT')).top, lessThan(menuRect.bottom));
    expect(ModalRoute.of(tester.element(find.text('EXPORT')))?.barrierColor,
        Colors.transparent);
    await tester.tap(find.text('EXPORT'));
    await tester.pumpAndSettle();
    expect(taps(), 2);
    expect(action, TrackMenuAction.export);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(370, 370));
    await tester.pumpAndSettle();
    expect(action, isNull);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('RESET'));
    await tester.pumpAndSettle();
    expect(action, TrackMenuAction.reset);
    expect(find.text('Reset to defaults?'), findsOneWidget);
    expect(find.text('This clears the track and restores default settings.'),
        findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(didConfirmReset, isFalse);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('EXPORT'), findsOneWidget);
    expect(find.text('RESET'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('matte pads keep the gap between consecutive sample cells',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(tester, appearance: theme, editPanel: true);
    table.setCell(1, 1, 1, 1, 1);
    table.setCell(2, 1, 1, 1, 1);
    table.notifyListeners();
    await tester.pump();
    final first = tester.getRect(find.byKey(const ValueKey('grid-cell-0-1-1')));
    final second = tester.getRect(find.byKey(const ValueKey('grid-cell-0-2-1')));
    expect(first.height, 31);
    expect(second.top - first.bottom, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact render dialog shows actual progress and cancels',
      (tester) async {
    var cancelled = false;
    await tester.pumpWidget(MaterialApp(
      theme: softPadScoreTheme,
      home: TrackRenderDialog(
        title: 'Rendering audio…',
        percent: 42,
        onCancel: () => cancelled = true,
      ),
    ));
    expect(find.text('42%'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
        .42);
    await tester.tap(find.text('Cancel'));
    expect(cancelled, isTrue);
  });

  testWidgets('matte Master opens on BPM before VOL and DIST', (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    await pumpGrid(tester, appearance: theme, masterPanel: true);
    final bpm = find.text('BPM');
    final volume = find.text('VOL');
    final distortion = find.text('DIST');
    expect(tester.getCenter(bpm).dx, lessThan(tester.getCenter(volume).dx));
    expect(tester.getCenter(volume).dx, lessThan(tester.getCenter(distortion).dx));
    expect(tester.widget<GenericSlider>(find.byType(GenericSlider)).type,
        SliderType.bpm);
    final sliderTheme = SliderTheme.of(tester.element(find.byType(Slider)));
    expect(sliderTheme.thumbColor, AppAppearance.softPadScore.sequencerSelectedPad);
  });

  testWidgets('section header puts the volume slider before both fade wheels', (tester) async {
    final table = await pumpGrid(tester, loopPanel: true, size: const Size(280, 465));
    final loops = find.text('LOOPS');
    final volume = find.text('VOL');
    final fadeIn = find.text('FADE IN');
    final fadeOut = find.text('FADE OUT');
    final headerY = tester.getRect(loops).center.dy;
    expect(tester.getCenter(loops).dx, lessThan(tester.getCenter(volume).dx));
    expect(tester.getCenter(volume).dx, lessThan(tester.getCenter(fadeIn).dx));
    expect(tester.getRect(fadeIn).center.dy, closeTo(headerY, .01));
    expect(tester.getRect(fadeOut).center.dy, closeTo(headerY, .01));

    Future<void> selectDuration(Finder header, int index, String label) async {
      await tester.tap(header);
      await tester.pumpAndSettle();
      final wheel = tester.widget<ListWheelScrollView>(find.byType(ListWheelScrollView));
      final controller = wheel.controller! as FixedExtentScrollController;
      final movement = controller.animateToItem(index,
          duration: const Duration(milliseconds: 300), curve: Curves.linear);
      await tester.pumpAndSettle();
      await movement;
      expect(find.text(label), findsOneWidget);
    }

    await selectDuration(fadeIn, 11, '250 ms');
    expect(table.sectionFades(0), (fadeIn: 250, fadeOut: 0));
    await selectDuration(fadeOut, 13, '1 s');
    expect(table.sectionFades(0), (fadeIn: 250, fadeOut: 1000));
    await tester.tap(volume);
    await tester.pumpAndSettle();
    expect(find.byType(ListWheelScrollView), findsNothing);
    final slider = find.byType(GenericSlider);
    expect(tester.widget<GenericSlider>(slider).type, SliderType.volume);
    await tester.tapAt(tester.getCenter(find.byType(Slider)));
    await tester.pumpAndSettle();
    expect(table.sectionVolume(0), 50);
    expect(tester.widget<GenericSlider>(slider).value, .5);
    await tester.tap(loops);
    await tester.pumpAndSettle();
    expect(find.byType(ListWheelScrollView), findsNothing);
  });

  testWidgets('tutorial step changes keep the grid painted and scrolled',
      (tester) async {
    final app = _App();
    await pumpGrid(tester, steps: 32, tutorialApp: app);
    final list = find.byType(ListView);
    await tester.drag(list, const Offset(0, -180));
    await tester.pumpAndSettle();
    final position = tester.widget<ListView>(list).controller!.position;
    final offset = position.pixels;
    expect(offset, greaterThan(0));

    for (final step in [
      TutorialStep.sequencerFirstCellHint,
      TutorialStep.sequencerSelectSampleHint,
      TutorialStep.sequencerSelectModeHint,
      TutorialStep.sequencerRecordingHint,
      TutorialStep.sequencerLayersHint,
      TutorialStep.sequencerSectionsNavigateHint,
      TutorialStep.sequencerSectionsMenuHint,
      TutorialStep.none,
    ]) {
      app.showTutorialStep(step);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$step');
      expect(find.byType(ErrorWidget), findsNothing, reason: '$step');
      expect(tester.widget<ListView>(list).controller!.position, same(position));
      expect(position.pixels, offset);
      if (step == TutorialStep.sequencerSelectModeHint) {
        expect(tester.getRect(find.byKey(app.sampleGridTutorialKey)),
            tester.getRect(list));
      }
    }
  });

  testWidgets('only the active section anchors grid and layer tutorial hints',
      (tester) async {
    final app = _App()..showTutorialStep(TutorialStep.sequencerLayersHint);
    await pumpGrid(tester, sectionLengths: [8, 8], tutorialApp: app);
    final start =
        tester.getTopRight(find.byType(PageView)) + const Offset(-4, 125);
    final swipe = await tester.startGesture(start);
    await swipe.moveBy(const Offset(-130, 0));
    await tester.pump();
    expect(find.byType(SampleGridWidget), findsNWidgets(2));
    expect(find.byKey(app.sampleGridTutorialKey), findsOneWidget);
    expect(find.byKey(app.layersRowTutorialKey), findsOneWidget);
    expect(find.byKey(app.layerTabTutorialKey), findsOneWidget);
    expect(tester.takeException(), isNull);
    await swipe.up();
  });

  testWidgets('section length hint only anchors the active section footer',
      (tester) async {
    final app = _App()..showTutorialStep(TutorialStep.sequencerSectionTwoStepsHint);
    await pumpGrid(tester, sectionLengths: [4, 4], tutorialApp: app);
    final pageView = find.byType(PageView);
    final swipe = await tester.startGesture(
        tester.getTopRight(pageView) + const Offset(-4, 125));
    await swipe.moveBy(const Offset(-130, 0));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(SampleGridWidget), findsNWidgets(2));
    expect(find.byIcon(Icons.add), findsNWidgets(2));
    expect(find.byKey(app.sectionStepsIncreaseTutorialKey), findsOneWidget);
    expect(find.byType(ErrorWidget), findsNothing);
    await swipe.up();
  });

  testWidgets('section navigation from the section panel seeks once',
      (tester) async {
    final table = await pumpGrid(tester, sectionLengths: [8, 8, 8]);
    await tester.tap(find.descendant(
      of: find.byType(SectionManagementWidget),
      matching: find.text('3'),
    ));
    await tester.pumpAndSettle();

    expect(table.uiSelectedSection, 2);
    expect(sectionPager(tester).page, 2);
    expect(playback.sectionSeeks, [2]);
  });

  for (final position in [0, 1, 2]) {
    testWidgets('COPY inserts at section gap $position', (tester) async {
      final theme = ValueNotifier(softPadScoreTheme);
      addTearDown(theme.dispose);
      final table = await pumpGrid(tester, sectionLengths: [8, 12],
          editPanel: true, appearance: theme);
      final first = find.byKey(const ValueKey('section-card-0'));
      await tester.tap(first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('COPY'));
      await tester.pumpAndSettle();
      final gaps = find.descendant(
        of: find.byType(SectionManagementWidget),
        matching: find.byIcon(Icons.add_rounded),
      );
      expect(gaps, findsNWidgets(3));
      await tester.tap(find.byKey(ValueKey('section-gap-$position')));
      await tester.pumpAndSettle();
      expect(table.sectionLengths, [8, 12]..insert(position, 8));
      expect(table.uiSelectedSection, position);
      expect(gaps, findsNWidgets(4));
    });
  }

  testWidgets('PASTE replaces the selected pattern in place',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(tester, sectionLengths: [8, 12, 16],
        editPanel: true, appearance: theme);

    await tester.tap(find.byKey(const ValueKey('section-card-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('COPY'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('section-card-1')));
    await tester.pumpAndSettle();
    expect(find.text('Paste over'), findsNothing);
    await tester.tap(find.text('PASTE'));
    await tester.pumpAndSettle();
    expect(table.sectionLengths, [8, 8, 16]);
    expect(table.uiSelectedSection, 1);
    expect(playback.sectionSeeks, [0, 1]);
  });

  testWidgets('section envelope uses real fade time and section volume',
      (tester) async {
    final table = await pumpGrid(tester, sectionLengths: [8]);
    table.setSectionFades(0, 500, 1000);
    table.setSectionVolume(0, 50);
    await tester.pump();
    final plot = tester.widget<CustomPaint>(
      find.byKey(const ValueKey('section-envelope-0')),
    );
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      plot.painter!.paint(Canvas(recorder), const Size(160, 40));
      final picture = recorder.endRecording();
      final image = await picture.toImage(160, 40);
      try {
        final pixels = (await image.toByteData())!;
        int alpha(int x, int y) => pixels.getUint8((y * 160 + x) * 4 + 3);
        // Four one-second passes, with a half-second rise and one-second fall.
        expect(alpha(8, 26), 0);
        expect(alpha(26, 26), greaterThan(0));
        expect(alpha(115, 26), greaterThan(0));
        expect(alpha(150, 26), 0);
        expect(alpha(80, 10), 0);
      } finally {
        image.dispose();
        picture.dispose();
      }
    });
  });

  testWidgets('section navigation follows Song handoffs without seeking',
      (tester) async {
    final table = await pumpGrid(tester, sectionLengths: [8, 8]);
    playback
      ..playing = true
      ..song = true
      ..section = 1;
    table.setUiSelectedSection(1);
    await tester.pumpAndSettle();

    expect(table.uiSelectedSection, 1);
    expect(sectionPager(tester).page, 1);
    expect(playback.sectionSeeks, isEmpty);
  });

  testWidgets('section navigation seeks on release and ignores a reversed drag', (tester) async {
    final table = await pumpGrid(tester, sectionLengths: [8, 8]);
    final pageView = find.byType(PageView);
    final start = tester.getTopRight(pageView) + const Offset(-4, 125);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(-240, 0));
    await tester.pump();

    expect(sectionPager(tester).page, greaterThan(0.5));
    expect(table.uiSelectedSection, 0);
    expect(playback.sectionSeeks, isEmpty);

    await gesture.moveBy(const Offset(220, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sectionPager(tester).page, 0);
    expect(playback.sectionSeeks, isEmpty);

    await tester.dragFrom(start, const Offset(-280, 0));
    await tester.pump();
    expect(table.uiSelectedSection, 1);
    expect(sectionPager(tester).page, lessThan(1));
    await tester.pumpAndSettle();
    expect(sectionPager(tester).page, 1);
    expect(playback.sectionSeeks, [1]);
  });

  testWidgets('section navigation applies a newer selection after a swipe',
      (tester) async {
    final table = await pumpGrid(tester, sectionLengths: [8, 8, 8]);
    final start =
        tester.getTopRight(find.byType(PageView)) + const Offset(-4, 125);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(-240, 0));
    table.setUiSelectedSection(2);
    await tester.pump();
    expect(sectionPager(tester).page, inExclusiveRange(0.5, 1));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(table.uiSelectedSection, 2);
    expect(sectionPager(tester).page, 2);
    expect(playback.sectionSeeks, isEmpty);
  });

  testWidgets('section navigation shows a new section without a second seek',
      (tester) async {
    final table = await pumpGrid(tester, sectionLengths: [8]);
    final start =
        tester.getTopRight(find.byType(PageView)) + const Offset(-4, 125);
    await tester.dragFrom(start, const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(sectionPager(tester).page, 1);
    expect(table.uiSelectedSection, 0);

    await tester.tap(find.text('Create new section'));
    await tester.pumpAndSettle();
    expect(table.sectionsCount, 2);
    expect(table.uiSelectedSection, 1);
    expect(sectionPager(tester).page, 1);
    expect(playback.sectionSeeks, isEmpty);
  });

  Finder cell(int step, int col) =>
      find.byKey(ValueKey('grid-cell-0-$step-$col'));
  BoxDecoration decoration(WidgetTester tester, int step, int col) {
    final surface = find
        .descendant(
            of: cell(step, col),
            matching: find.byWidgetPredicate((widget) =>
                widget is Container && widget.decoration is BoxDecoration))
        .first;
    return tester.widget<Container>(surface).decoration! as BoxDecoration;
  }

  testWidgets('Pewter grid and five tabs alternate selection', (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(tester, appearance: theme, layers: 5);
    mic.microphoneMode = false;
    mic.refresh();
    table.setCell(2, 1, 1, .22, 1, pan: .9);
    table.notifyListeners();
    await tester.pump();

    final first = tester.getRect(cell(1, 0));
    final nextCol = tester.getRect(cell(1, 1));
    final nextRow = tester.getRect(cell(2, 0));
    expect(first.height, closeTo(31, .01));
    expect(nextCol.left - first.right, closeTo(3, .01));
    expect(nextRow.top - first.bottom, closeTo(5, .01));
    for (var i = 0; i < 5; i++) {
      expect(find.byKey(ValueKey('layer-tab-$i')), findsOneWidget);
    }

    Finder tabSurface(int index) => find.descendant(
          of: find.byKey(ValueKey('layer-tab-$index')),
          matching: find.byWidgetPredicate(
            (widget) => widget is Container && widget.decoration is BoxDecoration,
          ),
        ).first;
    BoxDecoration tabFace(int index) =>
        tester.widget<Container>(tabSurface(index)).decoration! as BoxDecoration;

    expect(tester.getRect(tabSurface(0)).left,
        lessThan(tester.getCenter(find.text('1')).dx));
    expect(tester.getRect(tabSurface(0)).height, 32);
    expect(tester.getRect(tabSurface(0)).width,
        closeTo(tester.getRect(tabSurface(4)).width, .01));
    expect(tabFace(0).color, const Color(0xFF3A3B36));
    expect(tabFace(1).color, const Color(0xFF222220));
    expect(tabFace(0).border, isNull);
    expect(tabFace(1).border, isNull);

    final tabLift = find.byKey(const ValueKey('selected-pewter-tab'));
    final noteLift = find.byKey(const ValueKey('selected-note-lift'));
    final rangeNoteLift = find.byKey(const ValueKey('selected-range-note-lift'));
    final note = decoration(tester, 2, 1).gradient! as LinearGradient;
    final emptyFill = decoration(tester, 2, 0).color;
    Finder emptyDot(int row, int col) =>
        find.descendant(of: cell(row, col), matching: find.text('·'));
    final emptyDotStyle = tester.widget<Text>(emptyDot(2, 0)).style;

    await tester.tap(find.byKey(const ValueKey('layer-tab-2')));
    await tester.pump();
    expect(edit.selectedCells, isEmpty);
    expect(table.uiSelectedLayer, 2);
    expect(tabLift, findsOneWidget);
    expect(tabFace(2).color, const Color(0xFF3A3B36));
    expect(tabFace(2).boxShadow, isNotEmpty);
    expect(tabFace(2).border, isNull);
    expect(tabFace(0).color, const Color(0xFF222220));

    await tester.tap(cell(2, 0));
    await tester.pump();
    expect(tabLift, findsNothing);
    expect(tabFace(2).color, const Color(0xFF3A3B36));
    expect(tabFace(2).boxShadow, isNull);
    expect(tabFace(2).border, isNull);
    expect(tester.widget<Text>(find.text('C')).style!.color,
        const Color(0xFFF0F0EC));
    expect(noteLift, findsNothing);
    expect(decoration(tester, 2, 0).color, emptyFill);
    final selectedDot = emptyDot(2, 0);
    expect(tester.getCenter(selectedDot).dx, closeTo(nextRow.center.dx, .01));
    expect(tester.widget<Text>(selectedDot).style, emptyDotStyle);

    await tester.tap(cell(2, 1));
    await tester.pump();
    expect(noteLift, findsOneWidget);
    expect(decoration(tester, 2, 1).gradient, note);

    edit.ensureSelectionMode();
    await tester.pump();
    final rangeEmptyFill = decoration(tester, 3, 2).color;
    final rangeEmptyDotStyle = tester.widget<Text>(emptyDot(3, 2)).style;
    final gesture = await tester.startGesture(tester.getCenter(cell(2, 1)));
    await gesture.moveTo(tester.getCenter(cell(4, 2)));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(find.byKey(const ValueKey('grid-cell-range-outline')), findsOneWidget);
    expect(noteLift, findsNothing);
    expect(rangeNoteLift, findsOneWidget);
    expect(decoration(tester, 3, 2).color, rangeEmptyFill);
    expect(tester.widget<Text>(emptyDot(3, 2)).style, rangeEmptyDotStyle);
    final bright = decoration(tester, 2, 1).gradient! as LinearGradient;
    expect(bright.colors.first.computeLuminance(),
        greaterThan(note.colors.first.computeLuminance()));

    await tester.tap(find.byKey(const ValueKey('layer-tab-4')));
    await tester.pump();
    expect(tabLift, findsOneWidget);
    expect(rangeNoteLift, findsNothing);
    expect(edit.selectedCells, isEmpty);
  });

  testWidgets('Section menu, layer tabs and cells take turns holding selection',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(
      tester,
      appearance: theme,
      sectionLengths: [8],
      layers: 5,
    );
    mic.microphoneMode = false;
    mic.refresh();
    await tester.pump();

    final section = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && widget.properties.label == 'Section menu',
    );
    final layerB = find.byKey(const ValueKey('layer-tab-1'));
    final layerOutline = find.byKey(const ValueKey('selected-pewter-tab'));
    final sectionOutline = find.descendant(
      of: section,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.foregroundPainter is PewterSelectionPainter,
      ),
    );
    final sectionInk = tester.widget<InkWell>(
      find.descendant(of: section, matching: find.byType(InkWell)),
    );
    expect(sectionInk.splashFactory, NoSplash.splashFactory);
    expect(sectionInk.overlayColor?.resolve({WidgetState.pressed}),
        Colors.transparent);
    final loop = find.byIcon(Icons.repeat);
    Color? fill(Finder box) =>
        (tester.widget<Container>(box).decoration! as BoxDecoration).color;
    final filledButton = find.byWidgetPredicate(
      (widget) => widget is Container && widget.decoration is BoxDecoration,
    );
    Color? loopFill() =>
        fill(find.ancestor(of: loop, matching: filledButton).first);
    Color? sectionFill() =>
        fill(find.descendant(of: section, matching: filledButton).first);
    bool? sectionSelected() =>
        tester.widget<Semantics>(section).properties.selected;
    final activeFill = AppAppearance.softPadScore.sequencerSelectedPad;
    expect(loopFill(), activeFill);

    await tester.tap(cell(2, 0));
    await tester.pump();
    expect(edit.selectedCells, isNotEmpty);
    await tester.tap(layerB);
    await tester.pump();
    expect(edit.selectedCells, isEmpty);
    expect(layerOutline, findsOneWidget);
    expect(sectionSelected(), isFalse);
    expect(sectionOutline, findsNothing);

    await tester.tap(section);
    await tester.pump();
    expect(panel.currentMode, MultitaskPanelMode.sectionSettings);
    expect(layerOutline, findsNothing);
    expect(table.uiSelectedLayer, 1);
    expect(sectionSelected(), isTrue);
    expect(sectionOutline, findsOneWidget);
    expect(sectionFill(), activeFill);
    expect(loopFill(), activeFill);

    await tester.tap(cell(2, 0));
    await tester.pump();
    expect(sectionSelected(), isFalse);
    expect(sectionOutline, findsNothing);
    expect(edit.selectedCells, isNotEmpty);
    expect(panel.currentMode, MultitaskPanelMode.cellSettings);

    await tester.tap(section);
    await tester.pump();
    expect(sectionSelected(), isTrue);
    expect(edit.selectedCells, isEmpty);

    await tester.tap(layerB);
    await tester.pump();
    expect(sectionSelected(), isFalse);
    expect(layerOutline, findsOneWidget);
  });

  Border foregroundBorder(WidgetTester tester, int step, int col) {
    final surface = find
        .descendant(
          of: cell(step, col),
          matching: find.byWidgetPredicate((widget) =>
              widget is Container && widget.foregroundDecoration != null),
        )
        .first;
    return (tester.widget<Container>(surface).foregroundDecoration!
            as BoxDecoration)
        .border! as Border;
  }

  testWidgets(
      'SELECT rectangle resolves a touched continuation to one recording',
      (tester) async {
    await pumpGrid(tester, steps: 12, recordedSteps: 6);
    mic.microphoneMode = false;
    mic.refresh();
    edit.toggleSelectionMode();
    edit.beginDragSelectionAt(2 * 4 + 1);
    edit.selectCell(5 * 4 + 1, extend: true);
    await tester.pump();
    expect(edit.getSelectedBatchForSettings()!.cells, [(step: 0, col: 1)]);
    expect(edit.micLaneSelection, isNull);
    expect(find.byKey(const ValueKey('mic-lane-selection')), findsOneWidget);
    for (var row = 0; row < 6; row++) {
      expect(
          find.descendant(
              of: cell(row, 1),
              matching: find.byWidgetPredicate(
                  (w) => w is Container && w.foregroundDecoration != null)),
          findsNothing);
    }
  });

  testWidgets(
      'mixed SELECT counts two recordings and one sample, excluding empty rows',
      (tester) async {
    final table = await pumpGrid(tester,
        steps: 8, recordedSteps: 3, recordedPasses: 1, mode: 0);
    final second = calloc<Cell>(), sample = calloc<Cell>();
    addTearDown(() {
      calloc.free(second);
      calloc.free(sample);
    });
    second.ref.sample_slot = 0;
    second.ref.mic_pass_count = 1;
    second.ref.mic_section_frames = 12000;
    sample.ref.sample_slot = 1;
    sample.ref.settings.pitch = 1;
    sample.ref.settings.volume = 1;
    table.extraCells[6] = second;
    table.otherCells[(2, 2)] = sample;
    table.nativeState.ref.content_epoch++;
    mic.microphoneMode = false;
    mic.refresh();
    table.notifyListeners();
    edit.toggleSelectionMode();
    edit.beginDragSelectionAt(1);
    edit.selectCell(7 * 4 + 2, extend: true);
    await tester.pump();
    expect(edit.getSelectedBatchForSettings()!.cells,
        containsAll([(step: 0, col: 1), (step: 6, col: 1), (step: 2, col: 2)]));
    expect(edit.getSelectedBatchForSettings()!.cells.length, 3);
    expect(
        find.byWidgetPredicate((w) =>
            w is DecoratedBox &&
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('mic-lane-selection')),
        findsNWidgets(2));
    expect(find.byKey(const ValueKey('grid-cell-range-outline')), findsOneWidget);
  });

  testWidgets(
      'continuous take arrows and open edges follow first, middle and final sections',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('continuation-grid-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}/take.wav')
      ..writeAsBytesSync(fixture(withMap: false, framesPerStep: 3000));
    final table = await pumpGrid(tester,
        steps: 4, recordedSteps: 4, recordedPasses: 1, filePath: wav.path);
    table.sectionLengths = [4, 4, 4];
    for (final row in [4, 8]) {
      final anchor = calloc<Cell>();
      addTearDown(() => calloc.free(anchor));
      anchor.ref.sample_slot = 0;
      anchor.ref.mic_start_frame = row * 6000;
      anchor.ref.mic_pass_count = 1;
      anchor.ref.mic_section_frames = 24000;
      table.extraCells[row] = anchor;
    }
    mic.microphoneMode = false;
    mic.refresh();
    playback.song = true;
    playback.repeats = 1;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    for (var section = 0; section < 3; section++) {
      table.selectedSection = section;
      playback.section = section;
      edit.selectSingleCell(1);
      table.notifyListeners();
      await tester.pump();
      expect(find.byKey(ValueKey('mic-continuation-$section-1-true')),
          section > 0 ? findsOneWidget : findsNothing);
      expect(find.byKey(ValueKey('mic-continuation-$section-1-false')),
          section < 2 ? findsOneWidget : findsNothing);
      final box = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('mic-lane-selection')));
      final border = (box.decoration as BoxDecoration).border! as Border;
      expect(
          border.top.style, section > 0 ? BorderStyle.none : BorderStyle.solid);
      expect(border.bottom.style,
          section < 2 ? BorderStyle.none : BorderStyle.solid);
    }
    playback.repeats = 2;
    playback.notifyListeners();
    await tester.pump();
    expect(
        find.byKey(const ValueKey('mic-continuation-2-1-true')), findsNothing);
  });

  testWidgets('matte footer uses the same size for all four resize controls',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    await pumpGrid(tester, appearance: theme);

    final buttons = ['−', '+', '/2', '2×']
        .map((label) => find.widgetWithText(FilledButton, label));
    final first = tester.getSize(buttons.first);
    final style = tester.widget<Text>(find.text('−')).style;
    for (final button in buttons) {
      final size = tester.getSize(button);
      expect(size.width, closeTo(first.width, .01));
      expect(size.height, first.height);
      expect(tester.widget<FilledButton>(button).child, isA<Center>());
      expect(tester.widget<Text>(find.descendant(
          of: button, matching: find.byType(Text))).style, style);
    }
  });

  testWidgets(
      'round footer has separate 48 point targets and applies ordinary doubling once',
      (tester) async {
    final table = await pumpGrid(tester, steps: 4);
    final buttons = find.byType(FilledButton);
    expect(buttons, findsNWidgets(4));
    for (final button in buttons.evaluate()) {
      expect(tester.getSize(find.byWidget(button.widget)), const Size(48, 48));
    }
    final plus = tester.getRect(find.widgetWithIcon(FilledButton, Icons.add));
    final minus =
        tester.getRect(find.widgetWithIcon(FilledButton, Icons.remove));
    final half = tester.getRect(find.widgetWithText(FilledButton, '/2'));
    expect(plus.left - minus.right, 16);
    expect(half.left - plus.right, 40);
    if (const bool.fromEnvironment('MIC_GRID_CAPTURE')) {
      await tester.runAsync(() async {
        final boundary = captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('/private/tmp/hp-resize-footer.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    await tester.tap(find.text('2×'));
    await tester.pumpAndSettle();
    expect(table.resizeActions, [SectionResizeAction.doubleContents]);
    expect(table.steps, 8);
  });

  testWidgets('holding plus repeats across moving footer and stops on release',
      (tester) async {
    final table = await pumpGrid(tester, steps: 4);
    final gesture = await tester.startGesture(
        tester.getCenter(find.widgetWithIcon(FilledButton, Icons.add)));
    await tester.pump(const Duration(milliseconds: 350));
    for (var i = 0; i < 7; ++i)
      await tester.pump(const Duration(milliseconds: 90));
    expect(table.resizeActions.length, greaterThanOrEqualTo(6));
    expect(table.resizeActions.every((a) => a == SectionResizeAction.addRow),
        isTrue);
    final count = table.resizeActions.length;
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(table.resizeActions.length, count);
    expect(tester.takeException(), isNull);
  });

  testWidgets('holding minus repeats to four rows and respects the minimum',
      (tester) async {
    final table = await pumpGrid(tester, steps: 8);
    final gesture = await tester.startGesture(
        tester.getCenter(find.widgetWithIcon(FilledButton, Icons.remove)));
    await tester.pump(const Duration(milliseconds: 350));
    for (var i = 0; i < 7; ++i)
      await tester.pump(const Duration(milliseconds: 90));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(table.steps, 4);
    expect(table.resizeActions.length, 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('release during pending row edit never queues another edit',
      (tester) async {
    final table = await pumpGrid(tester, steps: 4, recordedSteps: 4);
    final gate = Completer<void>();
    table.resizeGate = gate;
    final gesture = await tester.startGesture(
        tester.getCenter(find.widgetWithIcon(FilledButton, Icons.add)));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(seconds: 1));
    expect(table.resizeActions.length, 1);
    await gesture.up();
    await tester.pump();
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(table.resizeActions.length, 1);
    expect(table.steps, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sliding off a held row button cancels repetition',
      (tester) async {
    final table = await pumpGrid(tester, steps: 4);
    final start =
        tester.getCenter(find.widgetWithIcon(FilledButton, Icons.add));
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 350));
    await gesture.moveTo(start + const Offset(80, 0));
    await tester.pump();
    final count = table.resizeActions.length;
    await tester.pump(const Duration(seconds: 1));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(table.resizeActions.length, count);
    expect(tester.takeException(), isNull);
  });

  testWidgets('holding a multiplier still applies once on release',
      (tester) async {
    final table = await pumpGrid(tester, steps: 4);
    final gesture =
        await tester.startGesture(tester.getCenter(find.text('2×')));
    await tester.pump(const Duration(seconds: 1));
    expect(table.resizeActions, isEmpty);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(table.resizeActions, [SectionResizeAction.doubleContents]);
  });

  testWidgets('Sub-tracks multipliers apply once per tap without a dialog',
      (tester) async {
    final table =
        await pumpGrid(tester, steps: 4, recordedSteps: 4, recordedPasses: 4);
    await tester.tap(find.text('2×'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(table.resizeActions, [SectionResizeAction.doubleContents]);
    await tester.tap(find.text('/2'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(table.resizeActions, [
      SectionResizeAction.doubleContents,
      SectionResizeAction.halveContents
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'MIC stays prepared while finger selection mixes cells and recordings in both directions',
      (tester) async {
    final table = await pumpGrid(tester, steps: 8, recordedSteps: 6);
    final sample = calloc<Cell>();
    addTearDown(() => calloc.free(sample));
    sample.ref.sample_slot = 1;
    sample.ref.settings.pitch = 1;
    sample.ref.settings.volume = 1;
    table.otherCells[(2, 2)] = sample;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    edit.ensureSelectionMode();
    await tester.pump();
    expect(mic.microphoneMode, isTrue);
    final from = tester.getCenter(cell(2, 2)),
        to = tester.getCenter(cell(4, 1));
    for (final reverse in [false, true]) {
      final gesture = await tester.startGesture(reverse ? to : from);
      await gesture.moveTo(reverse ? from : to);
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(edit.micLaneSelection, isNull);
      expect(edit.getSelectedBatchForSettings()!.cells,
          containsAll([(step: 0, col: 1), (step: 2, col: 2)]));
      expect(edit.getSelectedBatchForSettings()!.cells.length, 2);
      expect(mic.microphoneMode, isTrue);
    }
  });

  testWidgets(
      'drag rectangle keeps empty cells outlined when entering a sample and recording',
      (tester) async {
    final table = await pumpGrid(tester, steps: 8, recordedSteps: 6);
    final sample = calloc<Cell>();
    addTearDown(() => calloc.free(sample));
    sample.ref.sample_slot = 1;
    sample.ref.settings.pitch = 1;
    sample.ref.settings.volume = 1;
    table.otherCells[(2, 2)] = sample;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    edit.ensureSelectionMode();
    await tester.pump();
    final outline = find.byKey(const ValueKey('grid-cell-range-outline'));
    for (final micMode in [false, true]) {
      mic.microphoneMode = micMode;
      mic.refresh();
      await tester.pump();
      final gesture = await tester.startGesture(tester.getCenter(cell(0, 3)));
      await gesture.moveTo(tester.getCenter(cell(1, 3)));
      await tester.pump();
      expect(outline, findsOneWidget);
      await gesture.moveTo(tester.getCenter(cell(2, 2)));
      await tester.pump();
      expect(edit.selectedCells.length, 6);
      expect(outline, findsOneWidget);
      await gesture.moveTo(tester.getCenter(cell(4, 1)));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(edit.selectedCells.length, 15);
      expect(edit.getSelectedBatchForSettings()!.cells.length, 2);
      expect(outline, findsOneWidget);
      expect(find.byKey(const ValueKey('mic-lane-selection')), findsOneWidget);
    }
  });

  testWidgets('Score selection outlines the entire range across grid gaps',
      (tester) async {
    final theme = ValueNotifier(charcoalScoreTheme);
    addTearDown(theme.dispose);
    await pumpGrid(tester, steps: 8, appearance: theme);
    mic.microphoneMode = false;
    mic.refresh();
    edit.ensureSelectionMode();
    await tester.pump();
    expect(foregroundBorder(tester, 0, 1).left.width, 3.25);
    final boundary = captureKey.currentContext!.findRenderObject()!
        as RenderRepaintBoundary;
    final origin = boundary.localToGlobal(Offset.zero);
    Rect bounds(int row, int col) =>
        tester.getRect(cell(row, col)).shift(-origin);
    final first = bounds(1, 1);
    final left = (bounds(1, 0).right + first.left) / 2;
    final top = (bounds(0, 1).bottom + first.top) / 2;
    final bottom = (bounds(2, 1).bottom + bounds(3, 1).top) / 2;
    final colGap = (first.right + bounds(1, 2).left) / 2;
    final rowGap = (first.bottom + bounds(2, 1).top) / 2;
    final probes = [
      Offset(left + 1, rowGap),
      Offset(colGap, bottom - 1),
      Offset(colGap, top),
      Offset(colGap, top + 1),
      Offset(colGap, rowGap),
      Offset(first.center.dx, rowGap),
    ];

    Future<List<int>> readPixels() async => (await tester.runAsync(() async {
      const pixelRatio = 4.0;
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      try {
        final pixels =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return [
          for (final point in probes)
            pixels.getUint8(((point.dy * pixelRatio).floor() * image.width +
                    (point.dx * pixelRatio).floor()) * 4),
        ];
      } finally {
        image.dispose();
      }
    }))!;

    final unselected = await readPixels();
    edit.beginDragSelectionAt(5);
    edit.selectCell(10, extend: true);
    await tester.pump();
    final selected = await readPixels();
    for (var i = 0; i < 3; i++) {
      expect(selected[i], greaterThan(unselected[i] + 35));
    }
    expect(selected.skip(3), orderedEquals(unselected.skip(3)));
  });

  testWidgets(
      'custom select labels recordings REC and selects identical copied anchors',
      (tester) async {
    final table = await pumpGrid(tester,
        steps: 12, recordedSteps: 3, recordedPasses: 1, selectPanel: true);
    expect(find.text('REC'), findsOneWidget);
    expect(find.text('REC 1'), findsNothing);
    final copy = calloc<Cell>();
    addTearDown(() => calloc.free(copy));
    copy.ref.sample_slot = 0;
    copy.ref.mic_pass_count = 1;
    copy.ref.mic_section_frames = 18000;
    table.extraCells[8] = copy;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.pump();
    expect(find.text('REC'), findsNothing);
    expect(find.text('REC 2'), findsOneWidget);
    await tester.tap(find.text('REC 2'));
    await tester.pump();
    expect(edit.getSelectedBatchForSettings()!.cells,
        [(step: 0, col: 1), (step: 8, col: 1)]);
    expect(tester.takeException(), isNull);
  });

  for (final mode in [0, 1, 2]) {
    testWidgets('all resize buttons are automatic for mic mode $mode',
        (tester) async {
      final table = await pumpGrid(tester,
          steps: 4, recordedSteps: 4, recordedPasses: 4, mode: mode);
      await tester.tap(find.widgetWithIcon(FilledButton, Icons.add));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithIcon(FilledButton, Icons.remove));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2×'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('/2'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(table.resizeActions, [
        SectionResizeAction.addRow,
        SectionResizeAction.removeRow,
        SectionResizeAction.doubleContents,
        SectionResizeAction.halveContents
      ]);
    });
  }

  testWidgets('footer stays centered and wraps pairs on narrow devices',
      (tester) async {
    await pumpGrid(tester, steps: 4);
    for (final width in [230.0, 320.0, 430.0, 768.0]) {
      tester.view.physicalSize = Size(width, 400);
      await tester.pump();
      final buttons = find.byType(FilledButton);
      expect(buttons, findsNWidgets(4));
      for (final element in buttons.evaluate()) {
        final button = find.byWidget(element.widget),
            rect = tester.getRect(button);
        expect(rect.width, greaterThanOrEqualTo(48));
        expect(rect.height, rect.width);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        final icon = find.descendant(of: button, matching: find.byType(Icon));
        final content = icon.evaluate().isNotEmpty
            ? icon
            : find.descendant(of: button, matching: find.byType(Text));
        expect(
            (tester.getCenter(content) - rect.center).distance, lessThan(.01));
      }
      final plus = tester.getRect(find.widgetWithIcon(FilledButton, Icons.add));
      final half = tester.getRect(find.widgetWithText(FilledButton, '/2'));
      expect(half.top > plus.top, width < 280);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
      'recording copy keeps mic metadata and delete touches its anchor once',
      (tester) async {
    final table =
        await pumpGrid(tester, steps: 12, recordedSteps: 6, recordedPasses: 2);
    table.recordedCell.ref.play_once = 1;
    mic.microphoneMode = false;
    mic.refresh();
    edit.toggleSelectionMode();
    edit.beginDragSelectionAt(2 * 4 + 1);
    edit.selectCell(4 * 4 + 1, extend: true);
    edit.copyCells();
    edit.selectSingleCell(6 * 4 + 2);
    edit.pasteCells();
    final copy = table.getCellPointer(6, 2).ref;
    expect(copy.sample_slot, 0);
    expect(copy.mic_pass_count, 2);
    expect(copy.mic_section_frames, 72000);
    expect(copy.play_once, 1);
    edit.beginDragSelectionAt(2 * 4 + 1);
    edit.selectCell(4 * 4 + 1, extend: true);
    edit.deleteCells();
    expect(table.cleared, [(0, 1)]);
    expect(table.getCellPointer(6, 2).ref.sample_slot, 0);
  });

  testWidgets(
      'delete includes a populated sample covered by a recording waveform',
      (tester) async {
    final table = await pumpGrid(tester,
        steps: 8, recordedSteps: 8, recordedPasses: 1, mode: 0);
    final sample = table.otherCells[(2, 1)] = calloc<Cell>();
    sample.ref.sample_slot = 1;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    mic.microphoneMode = false;
    mic.refresh();
    await tester.pump();
    edit.toggleSelectionMode();
    edit.beginDragSelectionAt(1 * 4 + 1);
    edit.selectCell(3 * 4 + 1, extend: true);
    edit.deleteCells();
    expect(table.cleared.toSet(), {(0, 1), (2, 1)});
  });

  testWidgets('delete removes both overlapping wrapped recording anchors',
      (tester) async {
    final table = await pumpGrid(tester,
        steps: 8, recordedSteps: 8, recordedPasses: 1, mode: 0);
    final copy = table.otherCells[(2, 1)] = calloc<Cell>();
    copy.ref.sample_slot = 0;
    copy.ref.play_once = 1;
    copy.ref.mic_pass_count = 1;
    copy.ref.mic_section_frames = 48000;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    mic.microphoneMode = false;
    mic.refresh();
    await tester.pump();
    edit.toggleSelectionMode();
    edit.beginDragSelectionAt(1);
    edit.selectCell(7 * 4 + 1, extend: true);
    edit.deleteCells();
    expect(table.cleared.toSet(), {(0, 1), (2, 1)});
  });

  for (final id in ['project_mic_legacy', 'recording_old_song']) {
    testWidgets('$id stays visibly marked REC without mic mode metadata',
        (tester) async {
      await pumpGrid(tester,
          steps: 8, recordedSteps: 8, mode: -1, sampleId: id);
      expect(find.descendant(of: cell(0, 1), matching: find.text('REC')),
          findsOneWidget);
    });
  }

  testWidgets('layer tab clears the MIC column highlight',
      (tester) async {
    await pumpGrid(tester, layers: 5);
    final tab = find.byKey(const ValueKey('layer-tab-0'));
    final tabSize = tester.getSize(tab);
    final micHighlight = find.byKey(const ValueKey('mic-column-selection-0-1'));
    expect(micHighlight, findsOneWidget);
    expect(edit.selectedCells, {1});
    expect(mic.selectedColumn, 1);

    await tester.tap(find.text('A'));
    await tester.pump();
    expect(panel.currentMode, MultitaskPanelMode.layerSettings);
    expect(edit.selectedCells, isEmpty);
    expect(mic.selectedColumn, isNull);
    expect(micHighlight, findsNothing);
    expect(tester.getSize(tab), tabSize);
    final selectedTab = find.byKey(const ValueKey('selected-pewter-tab'));
    expect(selectedTab, findsOneWidget);
    final boundary =
        captureKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final paintedFace = find.descendant(
      of: selectedTab,
      matching: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.foregroundPainter != null,
      ),
    );
    final face =
        tester.getRect(paintedFace).shift(-boundary.localToGlobal(Offset.zero));
    final samples = await tester.runAsync(() async {
      const scale = 4.0;
      final image = await boundary.toImage(pixelRatio: scale);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int redAt(double x, double y) => bytes.getUint8(
              ((y * scale).floor() * image.width + (x * scale).floor()) * 4,
            );
        return [
          redAt(face.left + 1, face.center.dy),
          redAt(face.center.dx, face.bottom - 1),
          redAt(face.right - .5, face.center.dy),
          redAt(face.center.dx, face.top + .5),
        ];
      } finally {
        image.dispose();
      }
    });
    expect(samples, [
      greaterThan(90),
      greaterThan(90),
      inExclusiveRange(0x3A, 90),
      inExclusiveRange(0x3A, 90),
    ]);
    expect(tester.widget<Semantics>(cell(0, 1)).properties.selected, isFalse);

    await tester.tap(cell(2, 3));
    await tester.pump();
    expect(panel.currentMode, MultitaskPanelMode.cellSettings);
    expect(edit.selectedCells, {for (var row = 0; row < 8; row++) row * 4 + 3});
    expect(mic.selectedColumn, 3);
    expect(
      find.descendant(
        of: tab,
        matching: find.byWidgetPredicate((widget) =>
            widget is Container && widget.foregroundDecoration != null),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('MIC selects one bounded lane without cell outlines',
      (tester) async {
    await pumpGrid(tester, steps: 12, recordedSteps: 6);
    await tester.tap(cell(3, 1));
    await tester.pump();
    expect(edit.selectedCells, {for (var row = 0; row < 6; row++) row * 4 + 1});
    expect(edit.micLaneSelection, (column: 1, startRow: 0, endRow: 6));
    expect(find.byKey(const ValueKey('mic-lane-selection')), findsNothing);
    final highlight = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('mic-column-selection-0-1')));
    expect((highlight.decoration as BoxDecoration).border, isNull);
    for (var row = 0; row < 6; row++) {
      expect(
          find.descendant(
              of: cell(row, 1),
              matching: find.byWidgetPredicate((widget) =>
                  widget is Container && widget.foregroundDecoration != null)),
          findsNothing);
    }
    expect(tester.widget<Semantics>(cell(7, 1)).properties.selected, isFalse);
    expect(edit.getSelectedBatchForSettings()!.sampleSlot, 0);
    expect(edit.getSelectedBatchForSettings()!.cells, [(step: 0, col: 1)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Score waveform background covers grid gaps and dividers',
      (tester) async {
    final theme = ValueNotifier(charcoalScoreTheme);
    addTearDown(theme.dispose);
    await pumpGrid(tester, steps: 16, recordedSteps: 8, appearance: theme);
    final wave = find.byType(SubtrackColumnFill);
    final boundary = captureKey.currentContext!.findRenderObject()!
        as RenderRepaintBoundary;
    final origin = boundary.localToGlobal(Offset.zero);
    final x = tester.getRect(wave).left - origin.dx + 3;
    final row = tester.getRect(cell(4, 1)).shift(-origin);
    final previous = tester.getRect(cell(3, 1)).shift(-origin);

    await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final bytes =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int pixelAt(double y) =>
            bytes.getUint32((y.floor() * image.width + x.floor()) * 4);
        expect(pixelAt((previous.bottom + row.top) / 2), pixelAt(row.center.dy));
      } finally {
        image.dispose();
      }
    });
  });

  Future<_Table> overwriteGrid(WidgetTester tester, {bool full = false}) async {
    final dir = Directory.systemTemp.createTempSync('overwrite-grid-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}/take.wav')
      ..writeAsBytesSync(
          fixture(withMap: false, framesPerStep: full ? 4000 : 1000));
    final table = await pumpGrid(tester,
        steps: 16,
        recordedSteps: 4,
        recordedPasses: 1,
        filePath: wav.path,
        mode: 0);
    table.recordedRow = 14;
    table.recordedCell.ref.mic_section_frames = 0;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    return table;
  }

  testWidgets('Overwrite from step 15 wraps its waveform without compression',
      (tester) async {
    await overwriteGrid(tester, full: true);
    final waves = tester
        .widgetList<SubtrackColumnFill>(find.byType(SubtrackColumnFill))
        .toList();
    // Only the top piece is visible until the grid scrolls to the anchor.
    expect(waves.single.sourceStart, closeTo(2 / 16, 1e-9));
    expect(waves.single.sourceEnd, 1);
    await tester.tap(cell(0, 1));
    await tester.pump();
    expect(
        edit.selectedCells, {for (var row = 0; row < 16; row++) row * 4 + 1});
    expect(edit.getSelectedBatchForSettings()!.selectedStep, 14);
    expect(edit.getSelectedBatchForSettings()!.cells, [(step: 14, col: 1)]);
    tester.view.physicalSize = const Size(375, 1600);
    await tester.pumpAndSettle();
    final pieces = tester
        .widgetList<SubtrackColumnFill>(find.byType(SubtrackColumnFill))
        .toList();
    expect(pieces.length, 2);
    final bottom = find.byKey(const ValueKey('mic-lane-0-1-14-0'));
    final top = find.byKey(const ValueKey('mic-lane-0-1-14-1'));
    expect(tester.getSize(top).height / tester.getSize(bottom).height,
        closeTo(7, .001));
    if (const bool.fromEnvironment('MIC_GRID_CAPTURE')) {
      await tester.runAsync(() async {
        final boundary = captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('/private/tmp/hp-overwrite-wrap.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'partial wrapped Overwrite selects both ends and keeps its empty middle',
      (tester) async {
    await overwriteGrid(tester);
    mic.microphoneMode = false;
    mic.refresh();
    await tester.pump();
    await tester.tap(cell(0, 1));
    await tester.pump();
    expect(edit.selectedCells, {14 * 4 + 1, 15 * 4 + 1, 1, 5});
    expect(edit.getSelectedBatchForSettings()!.selectedStep, 14);
    await tester.tap(cell(4, 1));
    await tester.pump();
    expect(edit.selectedCells, {4 * 4 + 1});
    expect(edit.micLaneSelection, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'separate Overwrite takes in one column stay visible and selectable',
      (tester) async {
    final table = await overwriteGrid(tester);
    final other = calloc<Cell>();
    addTearDown(() => calloc.free(other));
    other.ref.sample_slot = 0;
    other.ref.settings.pitch = 1;
    table.extraCells[4] = other;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.pump();
    await tester.tap(cell(4, 1));
    await tester.pump();
    expect(edit.selectedCells, {for (var row = 4; row < 8; row++) row * 4 + 1});
    expect(edit.getSelectedBatchForSettings()!.selectedStep, 4);
    await tester.tap(cell(0, 1));
    await tester.pump();
    expect(edit.selectedCells, {14 * 4 + 1, 15 * 4 + 1, 1, 5});
    expect(tester.takeException(), isNull);
  });

  testWidgets('Overwrite waveform duration follows playback pitch',
      (tester) async {
    final table = await overwriteGrid(tester);
    table.recordedCell.ref.settings.pitch = 2;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    mic.microphoneMode = false;
    mic.refresh();
    await tester.pump();
    // Four original steps become two: from row 15 to the section end.
    // There is no wrapped waveform at row zero now.
    expect(find.byType(SubtrackColumnFill), findsNothing);
    await tester.tap(cell(0, 1));
    await tester.pump();
    expect(edit.selectedCells, {1});
    expect(edit.micLaneSelection, isNull);
  });

  testWidgets('Score shows MIC, mute and solo as full column treatments',
      (tester) async {
    final theme = ValueNotifier(charcoalScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(tester,
        steps: 12, recordedSteps: 3, appearance: theme);

    await tester.tap(cell(1, 1));
    await tester.pump();
    expect(edit.selectedCells, {for (var row = 0; row < 12; row++) row * 4 + 1});
    final column = find.byKey(const ValueKey('score-column-0-1'));
    expect(tester.getRect(column).top, tester.getTopLeft(cell(0, 1)).dy - 4);
    expect(tester.getRect(column).bottom,
        greaterThan(tester.getRect(cell(4, 1)).bottom));
    BoxDecoration decoration() =>
        tester.widget<DecoratedBox>(column).decoration as BoxDecoration;
    expect(decoration().border, isNull);

    table.muted = true;
    table.notifyListeners();
    await tester.pump();
    expect(decoration().color, Colors.black.withValues(alpha: 0.16));
    table.muted = false;
    table.soloed = true;
    table.notifyListeners();
    await tester.pump();
    expect(decoration().color,
        const Color(0xFFF4D35E).withValues(alpha: 0.13));
  });

  testWidgets('mic waveform overlay reflects mute and solo immediately',
      (tester) async {
    final table = await pumpGrid(tester, steps: 12, recordedSteps: 6);
    table.muted = true;
    table.notifyListeners();
    await tester.pump();
    expect(find.byKey(const ValueKey('mic-lane-muted')), findsOneWidget);
    table.muted = false;
    table.soloed = true;
    table.notifyListeners();
    await tester.pump();
    expect(find.byKey(const ValueKey('mic-lane-muted')), findsNothing);
    expect(find.byKey(const ValueKey('mic-lane-soloed')), findsOneWidget);
    table.soloed = false;
    table.notifyListeners();
    await tester.pump();
    expect(find.byKey(const ValueKey('mic-lane-soloed')), findsNothing);
  });

  testWidgets('counter stays at visible top and changes pages every four parts',
      (tester) async {
    await pumpGrid(tester, steps: 56, recordedSteps: 32);
    playback.playing = true;
    mic.refresh();
    await tester.pump();
    final counter = find.byKey(const ValueKey('mic-counter-0-1'));
    final initialTop = tester.getTopLeft(counter).dy;
    expect(find.descendant(of: counter, matching: find.text('1/16')),
        findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(counter).dy, closeTo(initialTop, 0.1));
    mic.lap = 4;
    playback.sourceFrames[1] = 4 * 32 * 6000;
    mic.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.descendant(of: counter, matching: find.text('5/16')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(SubtrackColumnFill),
            matching: find.byKey(const ValueKey(1))),
        findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -1500));
    await tester.pumpAndSettle();
    expect(counter, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'pitched Sub-tracks resize and follow the actual cursor rather than transport laps',
      (tester) async {
    final table = await pumpGrid(tester, steps: 16, recordedSteps: 16);
    final waveform = find.byType(SubtrackColumnFill).first;
    final originalHeight = tester.getSize(waveform).height;
    table.recordedCell.ref.settings.pitch = 2;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.pump();
    expect(tester.getSize(waveform).height, closeTo(originalHeight / 2, .1));
    playback.playing = true;
    playback.sourceFrames[1] = 120000; // Part 2, one quarter through its audio.
    playback.voicePositionNotifier.value++;
    await tester.pump();
    var fill = tester.widget<SubtrackColumnFill>(waveform);
    expect(fill.activePass, 1);
    expect(fill.playbackProgress, closeTo(.25, .001));
    mic.lap = 9;
    mic.refresh();
    await tester.pump();
    expect(tester.widget<SubtrackColumnFill>(waveform).activePass, 1);
    playback.sourceFrames[1] = -2; // Busy snapshots retain the accepted cursor.
    playback.voicePositionNotifier.value++;
    await tester.pump();
    expect(tester.widget<SubtrackColumnFill>(waveform).activePass, 1);
    playback.sourceFrames[1] = -1;
    playback.voicePositionNotifier.value++;
    await tester.pump();
    fill = tester.widget<SubtrackColumnFill>(waveform);
    expect(fill.activePass, -1);
    expect(fill.playbackProgress, isNull);
  });

  testWidgets(
      'one Song take keeps its scale and source across selected sections',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('whole-song-take-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}/take.wav')
      ..writeAsBytesSync(fixture(framesPerStep: 6000));
    final table = await pumpGrid(tester,
        steps: 12, recordedSteps: 12, recordedPasses: 1, filePath: wav.path);
    table.sectionLengths = [12, 12];
    final second = calloc<Cell>();
    addTearDown(() => calloc.free(second));
    second.ref.sample_slot = 0;
    second.ref.settings.pitch = .5;
    second.ref.mic_start_frame = 72000;
    second.ref.mic_section_frames = 72000;
    second.ref.mic_pass_count = 1;
    table.extraCells[12] = second;
    table.recordedCell.ref.settings.pitch = .5;
    playback.song = true;
    playback.repeats = 1;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    var fill = tester
        .widget<SubtrackColumnFill>(find.byType(SubtrackColumnFill).first);
    expect(fill.songProjection, isNotNull);
    expect(fill.songProjection!.slices.single.part, 0);
    expect(fill.songProjection!.slices.single.sourceEnd, .75);
    table.selectedSection = 1;
    playback.section = 1;
    table.notifyListeners();
    await tester.pump();
    fill = tester
        .widget<SubtrackColumnFill>(find.byType(SubtrackColumnFill).first);
    final continuation = fill.songProjection!.slices.single;
    expect(continuation.part, 0);
    expect(continuation.sourceStart, .75);
    expect(continuation.sourceEnd, 1);
    expect(continuation.steps, 4);
    expect(fill.parts.first.startFrame, 0);
    await tester.tap(find.byKey(const ValueKey('grid-cell-1-14-1')));
    await tester.pump();
    expect(edit.micLaneSelection, (column: 1, startRow: 0, endRow: 4));
    expect(edit.selectedCells.length, 4);
    table.recordedCell.ref.settings.pitch = 2;
    second.ref.settings.pitch = 2;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.pump();
    expect(find.byType(SubtrackColumnFill), findsNothing);
    table.selectedSection = 0;
    table.notifyListeners();
    await tester.pump();
    fill = tester
        .widget<SubtrackColumnFill>(find.byType(SubtrackColumnFill).first);
    expect(fill.songProjection!.slices.map((s) => s.part), [0, 1]);
    expect(fill.songProjection!.slices.map((s) => s.row), [0, 6]);
    expect(fill.songProjection!.slices.map((s) => s.steps), [4, 4]);
    playback.repeats = 2; // This edit breaks native cross-section continuity.
    playback.notifyListeners();
    await tester.pump();
    fill = tester
        .widget<SubtrackColumnFill>(find.byType(SubtrackColumnFill).first);
    expect(fill.songProjection, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Song pitch drift outside the section shows the actual source part',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('pitch-song-grid-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}/take.wav')
      ..writeAsBytesSync(fixture(framesPerStep: 6000));
    final table = await pumpGrid(tester,
        steps: 16, recordedSteps: 12, recordedPasses: 1, filePath: wav.path);
    table.recordedCell.ref.mic_start_frame =
        72000; // This section plans part 2.
    table.recordedCell.ref.settings.pitch = .5;
    table.nativeState.ref.content_epoch++;
    playback.song = true;
    playback.playing = true;
    playback.sourceFrames[1] =
        24000; // Slow voice is still halfway through part 1.
    table.notifyListeners();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    final wave = tester
        .widget<SubtrackColumnFill>(find.byType(SubtrackColumnFill).first);
    expect(wave.passCount, 2);
    expect(wave.activePass, 0);
    expect(wave.parts.first.startFrame, 0);
    expect(wave.playbackProgress, closeTo(.5, .001));
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('mic-counter-0-1')),
            matching: find.text('1/2')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved waveform map cuts padded rows after further expansion',
      (tester) async {
    final directory = Directory.systemTemp.createTempSync('mic-grid-map-');
    addTearDown(() => directory.deleteSync(recursive: true));
    // Match the actual source clock: at 120 BPM one step is 6000 frames.
    final wav = File('${directory.path}/edited.wav')
      ..writeAsBytesSync(fixture(framesPerStep: 6000));
    final table = await pumpGrid(tester,
        steps: 16, recordedSteps: 12, recordedPasses: 2, filePath: wav.path);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.tap(cell(4, 1));
    await tester.pump();
    expect(edit.micLaneSelection, (column: 1, startRow: 0, endRow: 8));
    final waveform =
        tester.widget<SubtrackColumnFill>(find.byType(SubtrackColumnFill));
    expect(waveform.parts.length, 2);
    expect(waveform.parts.first.peaks.any((peak) => peak > 0), isTrue);
    expect(waveform.laneSteps, 8);
    table.steps = 20;
    table.nativeState.ref.content_epoch++;
    table.notifyListeners();
    await tester.pump();
    expect(
        tester
            .widget<SubtrackColumnFill>(find.byType(SubtrackColumnFill))
            .laneSteps,
        8);
    expect(tester.widget<Semantics>(cell(9, 1)).properties.selected, isFalse);
    if (const bool.fromEnvironment('MIC_GRID_CAPTURE')) {
      await tester.runAsync(() async {
        final boundary = captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final screenshot = await boundary.toImage();
        final bytes =
            await screenshot.toByteData(format: ui.ImageByteFormat.png);
        await File('/tmp/hypnopitch-mic-waveform-grid.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        screenshot.dispose();
      });
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('SAMPLE taps also select the whole recorded piece',
      (tester) async {
    await pumpGrid(tester, steps: 12, recordedSteps: 6);
    mic.microphoneMode = false;
    mic.refresh();
    await tester.pump();
    await tester.tap(cell(4, 1));
    await tester.pump();
    expect(edit.selectedCells.length, 6);
    expect(edit.micLaneSelection, (column: 1, startRow: 0, endRow: 6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('recordings use the same Pewter outline in SAMPLE and MIC',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    await pumpGrid(tester, steps: 12, recordedSteps: 6, appearance: theme);
    final outline = find.byKey(const ValueKey('mic-lane-selection'));
    final destination = find.byKey(const ValueKey('score-column-0-1'));
    Rect? sampleBounds;
    for (final micMode in [false, true]) {
      mic.microphoneMode = micMode;
      mic.refresh();
      edit.clearSelection();
      await tester.pump();
      await tester.tap(cell(4, 1));
      await tester.pump();

      expect(outline, findsOneWidget);
      expect(tester.widget(outline), isA<CustomPaint>());
      expect(destination, findsNothing);
      final bounds = tester.getRect(outline);
      sampleBounds ??= bounds;
      expect(bounds, sampleBounds);
      expect(bounds.height, greaterThan(
        tester.getRect(cell(5, 1)).bottom - tester.getRect(cell(0, 1)).top,
      ));
      expect(edit.getSelectedBatchForSettings()!.cells, [(step: 0, col: 1)]);
      expect(edit.selectedCells.length, micMode ? 12 : 6);
    }

    await tester.tap(cell(4, 2));
    await tester.pump();
    expect(outline, findsNothing);
    expect(find.byKey(const ValueKey('score-column-0-2')), findsOneWidget);
  });

  testWidgets('recording volume and pan recolor the playing and idle strips',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(tester, steps: 12, recordedSteps: 6,
        recordedPasses: 4, appearance: theme);
    playback.playing = true;
    playback.notifyListeners();
    await tester.pump();
    final waveform = find.byType(SubtrackColumnFill).first;
    expect(tester.widget<SubtrackColumnFill>(waveform).activePass, 0);

    Future<List<double>> readStrips() async {
      final boundary = captureKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final bounds = tester.getRect(waveform)
          .shift(-boundary.localToGlobal(Offset.zero));
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          double luminanceAt(double fraction) {
            final x = (bounds.left + fraction * bounds.width).floor();
            final pixel = (bounds.center.dy.floor() * image.width + x) * 4;
            return Color.fromARGB(255, pixels.getUint8(pixel),
                pixels.getUint8(pixel + 1), pixels.getUint8(pixel + 2))
              .computeLuminance();
          }
          return [.125, .375, .875].map(luminanceAt).toList();
        } finally {
          image.dispose();
        }
      }))!;
    }

    final full = await readStrips();
    expect(full[0], greaterThan(full[1]));
    samples.volume.value = .25;
    await tester.pump();
    final quiet = await readStrips();
    expect(quiet[0], lessThan(full[0]));
    expect(quiet[1], lessThan(full[1]));
    expect(quiet[0], greaterThan(quiet[1]));

    Future<List<double>> setPan(double pan) async {
      table.recordedCell.ref.settings.volume = .8;
      table.recordedCell.ref.settings.pan = pan;
      table.recordedNotifier.value = CellData.fromPointer(table.recordedCell);
      await tester.pump();
      expect(tester.widget<SubtrackColumnFill>(waveform).volume, closeTo(.8, 1e-6));
      return readStrips();
    }

    final left = await setPan(0);
    final right = await setPan(1);
    expect(left[0], greaterThan(right[0]));
    expect(right[2], greaterThan(left[2]));
    expect(right[0], greaterThan(right[2]));
  });

  testWidgets('recording uses a uniform lane with a single live part number',
      (tester) async {
    await pumpGrid(tester);
    mic.selectedColumn = 2;
    mic.fill = const MicRecordingGridFill(
        section: 0,
        startStep: 4,
        col: 2,
        sampleSlot: 0,
        isSubtracks: true,
        activePass: 3);
    playback.currentStepNotifier.value = 6;
    mic.refresh();
    await tester.pump();
    final start = decoration(tester, 4, 2).color!;
    expect(start.a, 1.0);
    expect(decoration(tester, 5, 2).color, start);
    expect(decoration(tester, 6, 2).color, start);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('mic-counter-0-2')),
            matching: find.text('4')),
        findsOneWidget);
    expect(decoration(tester, 3, 2).color, isNot(start));
    expect(decoration(tester, 6, 2).border, isNull);
    final pulse = find.byKey(const ValueKey('mic-lane-recording-pulse'));
    expect(pulse, findsOneWidget);
    final firstOpacity = tester.widget<Opacity>(pulse).opacity;
    await tester.pump(const Duration(milliseconds: 450));
    expect(tester.widget<Opacity>(pulse).opacity, isNot(firstOpacity));
    expect(find.descendant(of: cell(4, 2), matching: find.byIcon(Icons.mic)),
        findsNothing);
    if (const bool.fromEnvironment('MIC_GRID_CAPTURE')) {
      await tester.runAsync(() async {
        final boundary = captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('/tmp/hypnopitch-mic-column-grid.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    mic.fill = null;
    mic.refresh();
    await tester.pump();
    expect(pulse, findsNothing);
  });

  testWidgets('single-part recording also pulses', (tester) async {
    await pumpGrid(tester);
    mic.fill = const MicRecordingGridFill(
        section: 0, startStep: 2, col: 2, sampleSlot: 0);
    mic.refresh();
    await tester.pump();
    expect(
        find.byKey(const ValueKey('mic-lane-recording-pulse')), findsOneWidget);
  });

  testWidgets('cell playhead brightens empty cells and preserves note pan',
      (tester) async {
    final theme = ValueNotifier(softPadScoreTheme);
    addTearDown(theme.dispose);
    final table = await pumpGrid(tester, appearance: theme);
    table.setCell(2, 1, 1, .16, 1, pan: .9);
    table.notifyListeners();
    await tester.pump();
    final empty = decoration(tester, 2, 0);
    final note = decoration(tester, 2, 1);
    final gradient = note.gradient! as LinearGradient;

    playback.playing = true;
    playback.sectionPosition = 2;
    playback.currentStepNotifier.value = 2;
    await tester.pump();
    expect(find.byKey(const ValueKey('current-step-overlay')), findsNothing);
    final litEmpty = decoration(tester, 2, 0);
    final litNote = decoration(tester, 2, 1);
    final litGradient = litNote.gradient! as LinearGradient;
    expect(litEmpty.color!.computeLuminance(),
        greaterThan(empty.color!.computeLuminance()));
    expect(litEmpty.border, empty.border);
    expect(litNote.border, note.border);
    expect(litEmpty.borderRadius, litNote.borderRadius);
    expect(litEmpty.borderRadius, isNot(BorderRadius.zero));
    expect(litGradient.begin, gradient.begin);
    expect(litGradient.stops, gradient.stops);
    expect(litGradient.colors.first.computeLuminance(),
        greaterThan(litGradient.colors.last.computeLuminance()));
    for (var i = 0; i < gradient.colors.length; i++) {
      expect(litGradient.colors[i].computeLuminance(),
          greaterThan(gradient.colors[i].computeLuminance()));
    }

    await tester.pump(const Duration(milliseconds: 16));
    playback.sectionPosition = 3;
    await tester.pump(const Duration(milliseconds: 16));
    expect(playback.currentStepNotifier.value, 2);
    expect(decoration(tester, 3, 0).color, litEmpty.color);
    final unlit = empty.color!.computeLuminance();
    final activeLift = litEmpty.color!.computeLuminance() - unlit;
    final previousLift =
        decoration(tester, 2, 0).color!.computeLuminance() - unlit;
    expect(previousLift, inInclusiveRange(0, activeLift / 30));
    final previousGradient = decoration(tester, 2, 1).gradient! as LinearGradient;
    for (var i = 0; i < gradient.colors.length; i++) {
      final base = gradient.colors[i].computeLuminance();
      final active = litGradient.colors[i].computeLuminance();
      final previous = previousGradient.colors[i].computeLuminance();
      expect(previous - base, inInclusiveRange(0, (active - base) / 30));
    }

    playback.playing = false;
    playback.notifyListeners();
    await tester.pump();
    expect(decoration(tester, 2, 0).color, empty.color);
  });

  testWidgets('cell playhead respects reduced motion', (tester) async {
    await pumpGrid(tester, disableAnimations: true);
    final unlit = decoration(tester, 3, 1).color!;
    playback.playing = true;
    playback.currentStepNotifier.value = 2;
    await tester.pump();
    final active = decoration(tester, 2, 1).color!;
    expect(active.computeLuminance(), greaterThan(unlit.computeLuminance()));

    playback.currentStepNotifier.value = 3;
    await tester.pump();
    expect(decoration(tester, 3, 1).color, active);
    expect(decoration(tester, 2, 1).color, isNot(active));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('SAMPLE returns to ordinary row-specific cell selection',
      (tester) async {
    await pumpGrid(tester);
    mic.microphoneMode = false;
    mic.selectedColumn = null;
    mic.refresh();
    await tester.pump();
    await tester.tap(cell(6, 3));
    await tester.pump();
    expect(edit.selectedCells, {6 * 4 + 3});
    expect(decoration(tester, 6, 3).border, isNotNull);
    expect(tester.widget<Semantics>(cell(0, 3)).properties.selected, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'grid scrolls during REC while cell and layer edits remain locked',
      (tester) async {
    await pumpGrid(tester, steps: 32);
    mic.busy = true;
    mic.refresh();
    await tester.pump();
    await tester.tap(cell(2, 3));
    await tester.pump();
    expect(edit.selectedCells, {1});
    expect(mic.selectedColumn, 1);
    final scrollable = find
        .descendant(
            of: find.byType(ListView), matching: find.byType(Scrollable))
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.pixels, 0);
    await tester.drag(find.byType(ListView), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(100));
    expect(edit.selectedCells, {1});
    await tester
        .tap(find.text('A')); // Layer callback would throw if not locked.
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
