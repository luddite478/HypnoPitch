import '../../../config/feature_flags.dart';
import '../../../utils/musical_notes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior, kPrimaryButton;
import '../../../state/sequencer/undo_redo.dart';
import '../../../utils/log.dart';
import 'package:provider/provider.dart';
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:math' as math;
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/sample_bank.dart';
import '../../../state/sequencer/playback.dart';
import '../../../state/sequencer/mic_recording.dart';
import '../../../state/sequencer/mic_recording_grid_fill.dart';
import '../../../state/sequencer/mic_lane_asset.dart';
import '../../../state/sequencer/recording.dart';
import '../../../state/sequencer/recording_waveform.dart';
import '../../../state/sequencer/microphone.dart';
import '../../../state/sequencer/edit.dart';
import '../../../state/sequencer/multitask_panel.dart';
import '../../../ffi/table_bindings.dart';
import '../../../utils/app_colors.dart';
import '../../stacked_cards_widget.dart';
import '../../../state/sequencer/ui_selection.dart';
import '../../../state/app_state.dart';
import '../../../config/debug_flags.dart';
import 'line_mic_waveform_widget.dart';
import '../../tutorial_pulse_widget.dart';
import 'sequencer_layer_label.dart';
import 'selection_outline.dart';
import 'microphone_editor_lock.dart';
import 'subtrack_column_fill.dart';
import '../../../state/sequencer/mic_lane_layout.dart';
import '../../../state/sequencer/mic_take.dart';

class _MicLaneVisual {
  final int anchorStep, slot, mode, passes, steps;
  final List<MicLanePart> parts;
  final MicLaneLayout layout;
  final int sectionStart;
  final int firstFrame, periodFrames;
  final MicLaneSongProjection? songProjection;
  final bool continuesBefore, continuesAfter;
  const _MicLaneVisual(
      this.anchorStep,
      this.slot,
      this.mode,
      this.passes,
      this.steps,
      this.parts,
      this.layout,
      this.sectionStart,
      this.firstFrame,
      this.periodFrames,
      {this.songProjection,
      this.continuesBefore = false,
      this.continuesAfter = false});
  List<MicLaneSpan> get selectionSpans {
    final projection = songProjection;
    if (projection == null) return layout.spans;
    final ranges = projection.slices
        .map((s) => (start: s.row, end: s.row + s.steps))
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final merged = <({double start, double end})>[];
    for (final range in ranges) {
      if (merged.isNotEmpty && range.start <= merged.last.end) {
        final last = merged.removeLast();
        merged.add((start: last.start, end: math.max(last.end, range.end)));
      } else {
        merged.add(range);
      }
    }
    return merged
        .map((r) => (
              startRow: r.start,
              steps: r.end - r.start,
              sourceStart: 0.0,
              sourceEnd: 1.0
            ))
        .toList();
  }

  bool contains(int step) =>
      songProjection?.contains(step - sectionStart) ??
      layout.contains(step - sectionStart);
}

// Custom ScrollPhysics to retain position when content changes
class PositionRetainedScrollPhysics extends ScrollPhysics {
  final bool shouldRetain;
  const PositionRetainedScrollPhysics({super.parent, this.shouldRetain = true});

  @override
  PositionRetainedScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return PositionRetainedScrollPhysics(
      parent: buildParent(ancestor),
      shouldRetain: shouldRetain,
    );
  }

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final position = super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );

    final diff = newPosition.maxScrollExtent - oldPosition.maxScrollExtent;

    // Always retain position when content is added (diff > 0), regardless of scroll position
    if (diff > 0 && shouldRetain) {
      return position + diff;
    } else {
      return position;
    }
  }
}

class SampleGridWidget extends StatefulWidget {
  final int? sectionIndexOverride;

  const SampleGridWidget({
    super.key,
    this.sectionIndexOverride,
  });

  @override
  State<SampleGridWidget> createState() => _SampleGridWidgetState();
}

/// Payload for moving a placed sample from one grid cell to another (long-press drag).
class GridCellDragData {
  final int sourceAbsoluteStep;
  final int sourceAbsoluteCol;
  final int sampleSlot;
  final double volume;
  final double pitch;
  final double pan;

  const GridCellDragData({
    required this.sourceAbsoluteStep,
    required this.sourceAbsoluteCol,
    required this.sampleSlot,
    required this.volume,
    required this.pitch,
    required this.pan,
  });
}

enum GestureMode { undetermined, scrolling, selecting }

String _commandText(CellCommand command) {
  if (!simpleSequencerUi) return command.symbol;
  return command == CellCommand.noteOff ? 'OFF' : 'FADE';
}

const _pewterRowHeight = 31.0;
const _pewterRowGap = 5.0;
const _pewterColumnGap = 3.0;

/// Grid geometry shared by row layout, hit testing and overlays. The width
/// comes from the grid's [LayoutBuilder] constraints.
class _SoundGridRowLayoutMetrics {
  const _SoundGridRowLayoutMetrics({
    required this.actualRowHeight,
    required this.actualRowSpacing,
    required this.rowBlock,
    required this.actualRowNumberColumnWidth,
    required this.actualCellSpacing,
    required this.actualCellWidth,
    required this.cellBlock,
    this.sidePadding = 0,
  });

  final double actualRowHeight;
  final double actualRowSpacing;
  final double rowBlock;
  final double actualRowNumberColumnWidth;
  final double actualCellSpacing;
  final double actualCellWidth;
  final double cellBlock;
  final double sidePadding;

  double get firstCellLeft => actualRowNumberColumnWidth +
      (sidePadding > 0 ? sidePadding : actualCellSpacing / 2);

  /// [viewportWidth] must be [LayoutBuilder.constraints.maxWidth] for this grid.
  static _SoundGridRowLayoutMetrics fromViewportWidth(
    double viewportWidth,
    int gridCols, {
    required AppAppearance appearance,
    required bool compact,
    required double cellWidthPercent,
    required double cellHeightPercent,
    required double cellSpacingPercent,
    required double rowSpacingPercent,
    required double rowNumberColumnWidthPercent,
  }) {
    const baseRowHeight = 50.0;
    final actualRowHeight = appearance.isScore
        ? (compact ? _pewterRowHeight : appearance.scoreRowHeight)
        : baseRowHeight * (cellHeightPercent / 100.0);
    final actualRowSpacing = appearance.isScore
        ? (compact ? _pewterRowGap : appearance.scoreRowGap)
        : baseRowHeight * (rowSpacingPercent / 100.0);
    final rowBlock = actualRowHeight + actualRowSpacing;
    if (rowBlock <= 0 || viewportWidth <= 0) {
      return _SoundGridRowLayoutMetrics(
        actualRowHeight: actualRowHeight,
        actualRowSpacing: actualRowSpacing,
        rowBlock: rowBlock,
        actualRowNumberColumnWidth: 0,
        actualCellSpacing: 0,
        actualCellWidth: 0,
        cellBlock: 0,
      );
    }

    if (appearance.isScore) {
      final gutter = math.min(compact ? 24.0 : appearance.scoreGutterWidth, viewportWidth);
      final available = viewportWidth - gutter;
      final sidePadding =
          math.min(appearance.scoreGridSidePadding, available / 4);
      final laneWidth = available - 2 * sidePadding;
      final gapCount = math.max(0, gridCols - 1);
      final spacing = gapCount == 0
          ? 0.0
          : math.min(compact ? _pewterColumnGap : appearance.scoreColumnGap,
              laneWidth / (2 * gapCount));
      final cellWidth =
          gridCols == 0 ? 0.0 : (laneWidth - gapCount * spacing) / gridCols;
      return _SoundGridRowLayoutMetrics(
        actualRowHeight: actualRowHeight,
        actualRowSpacing: actualRowSpacing,
        rowBlock: rowBlock,
        actualRowNumberColumnWidth: gutter,
        actualCellSpacing: spacing,
        actualCellWidth: cellWidth,
        cellBlock: cellWidth + spacing,
        sidePadding: sidePadding,
      );
    }

    final w = viewportWidth;
    // Round down (guide: avoid float overflow in Rows).
    final actualRowNumberColumnWidth =
        (w * (rowNumberColumnWidthPercent / 100.0)).floorToDouble();
    final actualCellSpacing =
        (w * (cellSpacingPercent / 100.0)).floorToDouble();
    final availableWidthForGrid =
        (w - actualRowNumberColumnWidth).clamp(0.0, w).floorToDouble();
    final totalHorizontalSpacing = actualCellSpacing * (gridCols - 1);
    var availableWidthForCells = availableWidthForGrid - totalHorizontalSpacing;
    if (availableWidthForCells < 0) availableWidthForCells = 0;
    final fullCellWidth = gridCols > 0
        ? (availableWidthForCells / gridCols).floorToDouble()
        : 0.0;
    var actualCellWidth =
        (fullCellWidth * (cellWidthPercent / 100.0)).floorToDouble();
    if (gridCols > 0) {
      var rowSum = gridCols * actualCellWidth + totalHorizontalSpacing;
      if (rowSum > availableWidthForGrid) {
        final over = rowSum - availableWidthForGrid;
        actualCellWidth = ((gridCols * actualCellWidth - over) / gridCols)
            .floorToDouble()
            .clamp(0.0, double.infinity);
      }
    }
    final cellBlock = actualCellWidth + actualCellSpacing;

    assert(() {
      if (gridCols <= 0) return true;
      final rowSum = gridCols * actualCellWidth + totalHorizontalSpacing;
      return rowSum <= availableWidthForGrid + 1.0;
    }());

    return _SoundGridRowLayoutMetrics(
      actualRowHeight: actualRowHeight,
      actualRowSpacing: actualRowSpacing,
      rowBlock: rowBlock,
      actualRowNumberColumnWidth: actualRowNumberColumnWidth,
      actualCellSpacing: actualCellSpacing,
      actualCellWidth: actualCellWidth,
      cellBlock: cellBlock,
    );
  }
}

class _CurrentStepIndicator extends StatefulWidget {
  const _CurrentStepIndicator({
    required this.playback,
    required this.section,
    required this.row,
    required this.rowCount,
    required this.firstStep,
    required this.child,
  });

  final PlaybackState playback;
  final int section;
  final int? row;
  final int rowCount;
  final int firstStep;
  final Widget child;

  @override
  State<_CurrentStepIndicator> createState() => _CurrentStepIndicatorState();
}

class _CurrentStepIndicatorState extends State<_CurrentStepIndicator>
    with SingleTickerProviderStateMixin {
  late final _displayRow = ValueNotifier<int?>(widget.row);
  late double _position = widget.row?.toDouble() ?? 0;
  late final _ticker = createTicker(_tick);
  Duration? _previousFrame;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _CurrentStepIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    final row = widget.row;
    if (widget.section != oldWidget.section ||
        widget.firstStep != oldWidget.firstStep ||
        widget.rowCount != oldWidget.rowCount ||
        (row != oldWidget.row &&
            (!_ticker.isActive || row == null ||
                oldWidget.row == null || row != oldWidget.row! + 1))) {
      _snapToRow();
    }
    _syncTicker();
  }

  void _syncTicker() {
    if (widget.row == null ||
        MediaQuery.disableAnimationsOf(context) ||
        widget.rowCount <= 1) {
      _ticker.stop();
      _snapToRow();
    } else if (!_ticker.isActive) {
      _ticker.start();
    }
  }

  void _snapToRow() {
    _position = widget.row?.toDouble() ?? 0;
    _displayRow.value = widget.row;
    _previousFrame = null;
  }

  void _tick(Duration elapsed) {
    final row = widget.row!;
    final displayed = _displayRow.value!;
    final previousFrame = _previousFrame;
    _previousFrame = elapsed;
    final observed = widget.playback.sectionPlaybackPosition(widget.section);
    final hasPosition = observed >= 0 &&
        observed < widget.rowCount &&
        observed >= row - 1 &&
        observed < row + 2;
    if (previousFrame == null) {
      // The first history sample can still be on the previous row after a seek.
      if (hasPosition && observed.floor() == row) {
        _position = observed;
      }
      return;
    }

    final seconds = (elapsed - previousFrame).inMicroseconds /
        Duration.microsecondsPerSecond;
    final advance = seconds * widget.playback.bpm / 15;
    if (advance >= 1) {
      _position = hasPosition ? observed : row.toDouble();
      _displayRow.value = math.max(displayed, _position.floor());
      return;
    }
    final predicted = _position + advance;
    // Keep timing between audio samples, but only paint whole rows. An
    // observed step boundary can move the highlight immediately.
    final correction = hasPosition
        ? (1 + (observed - predicted) * 3).clamp(0.7, 1.3)
        : 1.0;
    _position = (_position + advance * correction)
        .clamp(math.max(0, row - 1).toDouble(),
            math.min(widget.rowCount.toDouble(), row + 1.25));
    final confirmedRow = hasPosition ? observed.floor() : row;
    _displayRow.value = math.max(displayed,
        math.max(confirmedRow, _position.floor()).clamp(0, widget.rowCount - 1));
  }

  @override
  void dispose() {
    _ticker.dispose();
    _displayRow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ChangeNotifierProvider<ValueNotifier<int?>>.value(
        value: _displayRow,
        child: widget.child,
      );
}

class _SampleGridWidgetState extends State<SampleGridWidget> {
  bool get _usesPewter => AppColors.of(context).usesSoftPads;
  static const _pewterGridSurface = Color(0xFF1E1E1E);
  double get _gridTopInset => _usesPewter ? 2.0 : 0.0;

  int _laneSection = -1,
      _laneEpoch = -1,
      _laneBankVersion = -1,
      _laneBpm = -1,
      _laneLayer = -1;
  bool? _laneSongMode;
  final Map<int, List<_MicLaneVisual>> _laneByColumn = {};
  final Map<String, MicLaneAsset?> _laneAssets = {};
  final Set<String> _loadingLaneAssets = {};
  final Map<(int, int), int> _acceptedLaneFrames = {};
  int _laneSongSignature = -1;

  void _loadLaneAsset(String path) {
    if (_laneAssets.containsKey(path) || !_loadingLaneAssets.add(path)) return;
    MicLaneAsset.load(path).then((asset) {
      if (!mounted) return;
      setState(() {
        _loadingLaneAssets.remove(path);
        _laneAssets[path] = asset;
        if (_laneAssets.length > 12) _laneAssets.remove(_laneAssets.keys.first);
        _laneEpoch = -1;
      });
    });
  }

  List<_MicLaneVisual> _micLanesFor(
      TableState table, SampleBankState bank, int section, int column) {
    final epoch = table.getTableStatePtr().ref.content_epoch;
    final bankVersion = bank.getSampleBankStatePtr().ref.version;
    final playback = context.read<PlaybackState>();
    final bpm = playback.bpm;
    final songSignature = playback.songMode
        ? Object.hashAll([
            table.sectionsCount,
            for (var s = 0; s < table.sectionsCount; s++)
              Object.hash(
                  table.getSectionStepCount(s), playback.getSectionLoopsNum(s)),
          ])
        : 0;
    if (_laneSongSignature != songSignature ||
        _laneSection != section ||
        _laneEpoch != epoch ||
        _laneBankVersion != bankVersion ||
        _laneBpm != bpm ||
        _laneLayer != table.uiSelectedLayer ||
        _laneSongMode != playback.songMode) {
      if (_laneSection != section || _laneBankVersion != bankVersion) {
        _acceptedLaneFrames.clear();
      }
      _laneSongSignature = songSignature;
      _laneSection = section;
      _laneEpoch = epoch;
      _laneBankVersion = bankVersion;
      _laneBpm = bpm;
      _laneLayer = table.uiSelectedLayer;
      _laneSongMode = playback.songMode;
      _laneByColumn.clear();
      final start = table.getSectionStartStep(section);
      final end = start + table.getSectionStepCount(section);
      final projectedAnchors = <(int, int)>{};
      if (playback.songMode && table.sectionsCount > 1) {
        final offsets = <double>[0];
        for (var s = 0; s < table.sectionsCount; s++) {
          offsets.add(offsets.last +
              table.getSectionStepCount(s) * playback.getSectionLoopsNum(s));
        }
        for (final col in table.getVisibleCols()) {
          final anchors = micTakeAnchors(table, col);
          final visited = <int>{};
          for (final anchor in anchors) {
            if (!visited.add(anchor.step)) continue;
            final group = linkedMicTake(anchors, anchor);
            visited.addAll(group.map((a) => a.step));
            if (group.length < 2 ||
                group.take(group.length - 1).any(
                    (a) => a.passes != playback.getSectionLoopsNum(a.section)))
              continue;
            final sample = bank.getSampleData(anchor.slot);
            if (!sample.loaded || sample.micMode != 2) continue;
            final first = group.first;
            final path = sample.filePath;
            if (path != null && path.isNotEmpty) _loadLaneAsset(path);
            final asset = _laneAssets[path];
            // Until the waveform is loaded, retain the metadata fallback.
            if (asset == null) continue;
            final last = group.last;
            final parts = asset.parts
                .where((p) =>
                    p.startFrame >= first.firstFrame &&
                    p.startFrame < last.firstFrame + last.frames)
                .toList();
            if (parts.isEmpty) continue;
            final local = group.where((a) => a.section == section).firstOrNull;
            if (local == null) continue;
            final cell = table.getCellPointer(local.step, col).ref;
            final pitch = cell.settings.pitch > 0
                ? cell.settings.pitch
                : sample.pitch > 0
                    ? sample.pitch
                    : 1.0;
            final effectivePitch = math
                .pow(
                    2,
                    (12 * math.log(pitch) / math.ln2).round().clamp(-60, 66) /
                        12)
                .toDouble();
            final projection = MicLaneSongProjection.resolve(
                parts: parts,
                sampleRate: asset.sampleRate,
                bpm: bpm,
                pitch: effectivePitch,
                firstFrame: first.firstFrame,
                originStep: offsets[first.section] +
                    first.step -
                    table.getSectionStartStep(first.section),
                sectionStep: offsets[section],
                sectionSteps: end - start,
                repeats: playback.getSectionLoopsNum(section));
            for (final a in group.where((a) => a.section == section)) {
              projectedAnchors.add((a.step, col));
            }
            if (projection.slices.isEmpty) continue;
            (_laneByColumn[col] ??= []).add(_MicLaneVisual(
                local.step,
                anchor.slot,
                2,
                parts.length,
                end - start,
                parts,
                MicLaneLayout(0, (end - start).toDouble(), end - start,
                    wraps: false),
                start,
                first.firstFrame,
                0,
                songProjection: projection,
                continuesBefore: section > 0 &&
                    offsets[section] >
                        offsets[first.section] +
                            first.step -
                            table.getSectionStartStep(first.section) &&
                    projection.slices
                        .any((s) => s.repeat == 0 && s.row < 0.0001),
                continuesAfter: section + 1 < table.sectionsCount &&
                    projection.slices.any((s) =>
                        s.repeat == playback.getSectionLoopsNum(section) - 1 && s.row + s.steps >= end - start - 0.0001) &&
                    offsets[section + 1] < offsets[first.section] + first.step - table.getSectionStartStep(first.section) + (parts.last.startFrame + math.min(parts.last.originalFrames, parts.last.durationFrames) - first.firstFrame) * bpm * 4 / (60 * asset.sampleRate * effectivePitch)));
          }
        }
      }
      for (var row = start; row < end; row++) {
        for (final col in table.getVisibleCols()) {
          if (projectedAnchors.contains((row, col))) continue;
          final pointer = table.getCellPointer(row, col);
          if (pointer.address == 0) continue;
          final cell = pointer.ref;
          final slot = cell.sample_slot;
          if (slot < 0) continue;
          final sample = bank.getSampleData(slot);
          if (!sample.loaded || sample.micMode < 0) continue;
          final count = math.max(
              1,
              cell.mic_pass_count > 0
                  ? cell.mic_pass_count
                  : sample.micPassCount);
          final path = sample.filePath;
          if (path != null && path.isNotEmpty) _loadLaneAsset(path);
          final asset = _laneAssets[path];
          final rate = asset?.sampleRate ?? 48000;
          // HPST steps describe the edit that wrote the map. Source frames
          // determine current geometry after tempo, pitch and reflow edits.
          final parts = (asset?.partsAt(cell.mic_start_frame, count) ??
                  const <MicLanePart>[])
              .map((p) => MicLanePart(
                  p.startFrame,
                  p.durationFrames,
                  (p.durationFrames * bpm * 4 / (60 * rate)).ceil(),
                  (p.originalFrames * bpm * 4 / (60 * rate)).ceil(),
                  p.originalFrames,
                  p.peaks))
              .toList();
          final period = cell.mic_section_frames > 0
              ? cell.mic_section_frames ~/ count
              : sample.micPeriodFrames;
          var steps = period > 0 && bpm > 0
              ? (period * bpm * 4 / (60 * rate)).round()
              : end - row;
          if (parts.isNotEmpty) {
            steps = parts
                .map((part) => part.steps > 0
                    ? part.visibleSteps
                    : (part.durationFrames * bpm * 4 / (60 * rate)).ceil())
                .reduce(math.max);
          }
          final pitch = cell.settings.pitch > 0
              ? cell.settings.pitch
              : sample.pitch > 0
                  ? sample.pitch
                  : 1.0;
          final effectivePitch = math.pow(
              2, (12 * math.log(pitch) / math.ln2).round().clamp(-60, 66) / 12);
          final duration = parts.isEmpty
              ? steps / effectivePitch
              : sample.micMode == 2
                  ? parts
                          .map((p) =>
                              math.min(p.originalFrames, p.durationFrames))
                          .reduce(math.max) *
                      bpm *
                      4 /
                      (60 * rate * effectivePitch)
                  : parts.first.durationFrames *
                      bpm *
                      4 /
                      (60 * rate * effectivePitch);
          final layout = MicLaneLayout(row - start, duration, end - start,
              wraps: sample.micMode != 2 && !playback.songMode);
          final linked = sample.micMode == 2 && playback.songMode
              ? linkedMicTake(
                  micTakeAnchors(table, col),
                  MicTakeAnchor(section, row, col, slot, cell.mic_start_frame,
                      cell.mic_section_frames, count))
              : const <MicTakeAnchor>[];
          (_laneByColumn[col] ??= []).add(_MicLaneVisual(
              row,
              slot,
              sample.micMode,
              count,
              math.max(1, steps),
              parts,
              layout,
              start,
              cell.mic_start_frame,
              period,
              continuesBefore: linked.any((a) =>
                  a.section == section - 1 &&
                  a.passes == playback.getSectionLoopsNum(a.section)),
              continuesAfter: count == playback.getSectionLoopsNum(section) &&
                  linked.any((a) => a.section == section + 1)));
        }
      }
    }
    return _laneByColumn[column] ?? const [];
  }

  _MicLaneVisual? _micLaneFor(TableState table, SampleBankState bank,
      int section, int column, int step) {
    final lanes = _micLanesFor(table, bank, section, column);
    for (final lane in lanes.reversed) {
      if (lane.contains(step)) return lane;
    }
    return null;
  }

  bool get _editorLocked =>
      TableState.resizeBusyNotifier.value ||
      (context.read<MicRecordingState?>()?.lockEditor ?? false);
  final ScrollController _scrollController = ScrollController();
  final ScrollController _waveformScrollController = ScrollController();

  ScrollPosition? get _gridScrollPosition {
    // A layout change can attach the new viewport before the old one detaches.
    final positions = _scrollController.positions;
    if (positions.length != 1) return null;
    final position = positions.single;
    return position.hasPixels ? position : null;
  }
  Timer? _autoScrollTimer;
  final Set<String> _pendingMovedSourceCells = <String>{};
  final Map<String, Timer> _pendingMovedSourceTimers = <String, Timer>{};
  static const double _autoScrollSpeed = 8.0;
  static const Duration _autoScrollInterval = Duration(milliseconds: 12);
  static const double _edgeThreshold = 50.0;

  Offset? _gestureStartPosition;
  Offset? _currentPanPosition;
  GestureMode _gestureMode = GestureMode.undetermined;
  static const double _gestureThreshold = 15.0;
  int _gridBuildCount = 0;
  double? _lastRowExtent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = AppColors.of(context);
    final oldExtent = _lastRowExtent;
    final extent = !colors.isScore
        ? 30.0
        : _usesPewter
            ? _pewterRowHeight + _pewterRowGap
            : colors.scoreRowHeight + colors.scoreRowGap;
    _lastRowExtent = extent;
    final position = _gridScrollPosition;
    if (oldExtent == null || oldExtent == extent || position == null || !position.hasPixels) return;
    final anchor = position.pixels / oldExtent;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _lastRowExtent != extent) return;
      final updated = _gridScrollPosition;
      if (updated == null || !updated.hasContentDimensions) return;
      updated.jumpTo(
        (anchor * extent).clamp(updated.minScrollExtent, updated.maxScrollExtent),
      );
    });
  }

  /// Last laid-out grid viewport from [LayoutBuilder.constraints] (same coordinate space as pan
  /// [localPosition]). Cached for timers/updates between builds; do not use [MediaQuery] size
  /// for grid math — see `docs/dart_ui_guide/flutter_overflow_prevention_guide.md`.
  double? _gridViewportWidth;
  double? _gridViewportHeight;

  // CONFIGURABLE GRID DIMENSIONS - Easy to control cell sizing
  static const double cellWidthPercent =
      98.0; // Cell width as % of available column space (reduced to make room for row numbers)
  static const double cellHeightPercent =
      60.0; // Cell height as % of available row space
  static const double cellSpacingPercent =
      0.0; // Spacing between cells as % of available space
  static const double rowSpacingPercent =
      0.0; // Spacing between rows as % of available space
  static const double rowNumberColumnWidthPercent =
      6.0; // Row number column width as % of total width
  static const Color rowNumberColumnColor =
      Color.fromARGB(121, 40, 46, 39); // Color for row number column
  Color get gridBackgroundColor => AppColors.of(context).sequencerCellEmptyAlternate; // Gray background behind grid and buttons
  static const Color cellBorderColor =
      Color.fromARGB(255, 77, 77, 77); // Border color for cells
  static const double cellBorderWidth = 1.0; // Border width for cells

  // CONFIGURABLE CONTENT SIZING - Control text and element sizes
  static const double effectsFontSize =
      12.0; // Font size for effects text (V45, K-4, etc.) — single-row layout
  static const double cellPaddingPercent =
      0.0; // Internal padding as % of cell size

  // CONFIGURATION EXAMPLES - Uncomment and modify as needed:
  //
  // COMPACT GRID (smaller cells, more spacing):
  // static const double cellWidthPercent = 85.0;
  // static const double cellHeightPercent = 30.0;
  // static const double cellSpacingPercent = 15.0;
  // static const double rowSpacingPercent = 10.0;
  // static const double effectsFontSize = 7.0;
  //
  // LARGE GRID (bigger cells, less spacing):
  // static const double cellWidthPercent = 98.0;
  // static const double cellHeightPercent = 60.0;
  // static const double cellSpacingPercent = 2.0;
  // static const double rowSpacingPercent = 2.0;
  // static const double effectsFontSize = 9.0;
  //
  // RECTANGULAR CELLS (wider than tall):
  // static const double cellAspectRatio = 1.5; // 1.5:1 ratio (wider cells)
  // static const double cellAspectRatio = 0.75; // 3:4 ratio (taller cells)

  @override
  void deactivate() {
    if (identical(_geometryEdit?.recordingAnchorForCell, _recordingResolver)) {
      _geometryEdit?.recordingAnchorForCell = null;
    }
    super.deactivate();
  }

  @override
  void dispose() {
    _stopRowHold();
    _autoScrollTimer?.cancel();
    for (final timer in _pendingMovedSourceTimers.values) {
      timer.cancel();
    }
    _pendingMovedSourceTimers.clear();
    _scrollController.dispose();
    _waveformScrollController.dispose();
    super.dispose();
  }

  String _cellKey(int absoluteStep, int absoluteCol) {
    return '$absoluteStep:$absoluteCol';
  }

  void _hideMovedSourceCellTemporarily(int absoluteStep, int absoluteCol) {
    final key = _cellKey(absoluteStep, absoluteCol);
    _pendingMovedSourceTimers.remove(key)?.cancel();
    if (!_pendingMovedSourceCells.contains(key) && mounted) {
      setState(() => _pendingMovedSourceCells.add(key));
    } else {
      _pendingMovedSourceCells.add(key);
    }

    _pendingMovedSourceTimers[key] = Timer(
      const Duration(milliseconds: 180),
      () {
        if (!mounted) return;
        if (_pendingMovedSourceCells.remove(key)) {
          setState(() {});
        }
        _pendingMovedSourceTimers.remove(key);
      },
    );
  }

  void _resolvePendingSourceCellIfCleared(
      int absoluteStep, int absoluteCol, bool hasPlacedSample) {
    if (hasPlacedSample) return;
    final key = _cellKey(absoluteStep, absoluteCol);
    if (!_pendingMovedSourceCells.contains(key)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final removed = _pendingMovedSourceCells.remove(key);
      _pendingMovedSourceTimers.remove(key)?.cancel();
      if (removed) {
        setState(() {});
      }
    });
  }

  void _startAutoScroll(double direction, Offset initialPosition) {
    if (_autoScrollTimer != null) {
      return;
    }

    _autoScrollTimer = Timer.periodic(_autoScrollInterval, (timer) {
      if (!mounted) {
        timer.cancel();
        _autoScrollTimer = null;
        return;
      }
      if (_editorLocked) {
        _stopAutoScroll();
        return;
      }

      final position = _gridScrollPosition;
      if (position == null || !position.hasContentDimensions) {
        _stopAutoScroll();
        return;
      }
      final currentOffset = position.pixels;
      final maxOffset = position.maxScrollExtent;
      final newOffset = currentOffset + (direction * _autoScrollSpeed);
      final clampedOffset = newOffset.clamp(0.0, maxOffset);

      if (clampedOffset != currentOffset) {
        position.jumpTo(clampedOffset);

        final positionToUse = _currentPanPosition ?? initialPosition;
        final cellIndex =
            _positionToCellIndex(positionToUse, _gridViewportWidth);
        if (cellIndex != null) {
          context.read<EditState>().selectCell(cellIndex, extend: true);
        }
      } else {
        timer.cancel();
        _autoScrollTimer = null;
      }
    });
  }

  void _stopAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    if (_editorLocked || _rowHoldPointer != null) return;
    final localPosition = details.localPosition;
    _currentPanPosition = localPosition;

    if (_gestureMode == GestureMode.undetermined &&
        _gestureStartPosition != null) {
      final delta = localPosition - _gestureStartPosition!;

      if (delta.distance > _gestureThreshold) {
        final isVertical = delta.dy.abs() > delta.dx.abs();

        if (context.read<EditState>().isInSelectionMode) {
          _gestureMode = GestureMode.selecting;
        } else if (isVertical) {
          _gestureMode = GestureMode.scrolling;
        } else {
          _gestureMode = GestureMode.selecting;
        }
      }
    }

    if (_gestureMode == GestureMode.selecting) {
      _handleSelectionGesture(localPosition);
    }
  }

  void _handleSelectionGesture(Offset localPosition) {
    if (_editorLocked) return;
    final cellIndex = _positionToCellIndex(localPosition, _gridViewportWidth);

    final mic = context.read<MicRecordingState?>();
    if (mic?.microphoneMode == true &&
        !context.read<EditState>().isInSelectionMode) {
      _stopAutoScroll();
      if (cellIndex != null) _selectMicColumn(cellIndex, mic!);
      return;
    }

    final viewportH = _gridViewportHeight;
    final yPosition = localPosition.dy;
    final position = _gridScrollPosition;

    if (viewportH != null &&
        viewportH > 0 &&
        yPosition < _edgeThreshold &&
        position != null && position.pixels > 0) {
      _startAutoScroll(-1.0, localPosition);
      if (cellIndex != null) {
        context.read<UiSelectionState>().selectCells();
        context.read<EditState>().selectCell(cellIndex, extend: true);
        context.read<MultitaskPanelState>().showCellSettings();
      }
      return;
    }
    if (viewportH != null &&
        viewportH > 0 &&
        yPosition > viewportH - _edgeThreshold &&
        position != null && position.hasContentDimensions &&
        position.pixels < position.maxScrollExtent) {
      _startAutoScroll(1.0, localPosition);
      if (cellIndex != null) {
        context.read<UiSelectionState>().selectCells();
        context.read<EditState>().selectCell(cellIndex, extend: true);
        context.read<MultitaskPanelState>().showCellSettings();
      }
      return;
    }
    _stopAutoScroll();

    if (cellIndex != null) {
      context.read<UiSelectionState>().selectCells();
      context.read<EditState>().selectCell(cellIndex, extend: true);
      context.read<MultitaskPanelState>().showCellSettings();
    }
  }

  void _selectMicColumn(int cellIndex, MicRecordingState mic) {
    final table = context.read<TableState>();
    final col =
        table.getLayerStartCol() + cellIndex % table.getVisibleCols().length;
    mic.selectColumn(col, row: cellIndex ~/ table.getVisibleCols().length);
    if (AppColors.of(context).isScore) {
      context.read<MultitaskPanelState>().showCellSettings();
      return;
    }
    final section = widget.sectionIndexOverride ?? table.uiSelectedSection;
    final lane = _micLaneFor(
        table,
        context.read<SampleBankState>(),
        section,
        col,
        table.getSectionStartStep(section) +
            cellIndex ~/ table.getVisibleCols().length);
    _selectLaneBounds(table, col, section, lane);
  }

  void _selectLaneBounds(
      TableState table, int col, int section, _MicLaneVisual? lane) {
    final start = table.getSectionStartStep(section);
    final spans = lane?.selectionSpans;
    final ranges = spans
        ?.map((span) => (
              startRow: span.startRow.floor(),
              endRow: (span.startRow + span.steps).ceil()
            ))
        .toList();
    context.read<EditState>().selectMicLane(
        col - table.getLayerStartCol(),
        ranges == null ? 0 : ranges.map((r) => r.startRow).reduce(math.min),
        ranges == null
            ? table.getSectionStepCount(section)
            : ranges.map((r) => r.endRow).reduce(math.max),
        ranges: ranges,
        anchorRow: lane == null ? null : lane.anchorStep - start);
    context.read<MultitaskPanelState>().showCellSettings();
  }

  /// [viewportWidth] must be the grid [LayoutBuilder] width (see [_gridViewportWidth]).
  int? _positionToCellIndex(Offset localPosition, double? viewportWidth) {
    if (viewportWidth == null || viewportWidth <= 0) return null;

    final gridCols = context.read<TableState>().getVisibleCols().length;
    final m = _SoundGridRowLayoutMetrics.fromViewportWidth(
      viewportWidth,
      gridCols,
      appearance: AppColors.of(context),
      compact: _usesPewter,
        cellWidthPercent: cellWidthPercent,
      cellHeightPercent: cellHeightPercent,
      cellSpacingPercent: cellSpacingPercent,
      rowSpacingPercent: rowSpacingPercent,
      rowNumberColumnWidthPercent: rowNumberColumnWidthPercent,
    );
    if (m.rowBlock <= 0 || m.cellBlock <= 0) return null;

    final scrollOffset = _gridScrollPosition?.pixels ?? 0.0;
    final rowIndex = ((scrollOffset + localPosition.dy - _gridTopInset) /
        m.rowBlock).floor();
    if (rowIndex < 0) return null;

    final xAdjusted = localPosition.dx - m.firstCellLeft;
    int colIndex = (xAdjusted / m.cellBlock).floor();
    if (colIndex < 0) return null;
    if (m.sidePadding > 0 &&
        (colIndex >= gridCols ||
            xAdjusted - colIndex * m.cellBlock >= m.actualCellWidth)) {
      return null;
    }
    if (colIndex >= gridCols) colIndex = gridCols - 1;
    return rowIndex * gridCols + colIndex;
  }

  Color _getSampleColorForGrid(int sampleSlot, BuildContext context) {
    // Get sample bank colors - these are the authoritative colors for samples
    final sampleBankState =
        Provider.of<SampleBankState>(context, listen: false);

    // Use sample bank colors directly, with slight darkening for grid cells
    final colors = sampleBankState.uiBankColors;
    if (sampleSlot >= 0 && sampleSlot < colors.length) {
      final originalColor = colors[sampleSlot];
      return Color.lerp(originalColor, AppColors.of(context).sequencerCellFilled, 0.3) ??
          AppColors.of(context).sequencerCellFilled;
    }

    // Fallback color for invalid sample slots
    return AppColors.of(context).sequencerCellFilled;
  }

  /// Flat index of the cell to highlight for Jump paste "copy" step: 0:0 if it has
  /// a sample, else first row-major cell with a sample, else 0.
  int? _jumpPasteSourceFlatIndex(
    TableState tableState,
    AppState appState,
    TutorialStep tutorialStep,
  ) {
    if (tutorialStep != TutorialStep.sequencerJumpPasteHint ||
        !appState.showJumpCopyPointer) {
      return null;
    }
    final sectionIndex =
        widget.sectionIndexOverride ?? tableState.uiSelectedSection;
    final gridCols = tableState.getVisibleCols().length;
    final sectionStart = tableState.getSectionStartStep(sectionIndex);
    final layerStart = tableState.getLayerStartCol();
    final sectionStepCount = tableState.getSectionStepCount(sectionIndex);

    bool hasSampleAt(int r, int c) {
      final step = sectionStart + r;
      final colAbs = layerStart + c;
      return tableState.getCellNotifier(step, colAbs).value.isNotEmpty;
    }

    if (hasSampleAt(0, 0)) return 0;
    for (int r = 0; r < sectionStepCount; r++) {
      for (int c = 0; c < gridCols; c++) {
        if (r == 0 && c == 0) continue;
        if (hasSampleAt(r, c)) return r * gridCols + c;
      }
    }
    return 0;
  }

  EditState? _geometryEdit;
  late final int? Function(int) _recordingResolver = (index) {
    if (!mounted) return null;
    final table = context.read<TableState>();
    final cols = table.getVisibleCols();
    if (cols.isEmpty) return null;
    final section = table.uiSelectedSection;
    final column = cols[index % cols.length];
    final bank = context.read<SampleBankState>();
    final step = table.getSectionStartStep(section) + index ~/ cols.length;
    final cell = table.getCellPointer(step, column);
    if (cell.address != 0 && cell.ref.sample_slot != -1) {
      if (cell.ref.sample_slot < 0) return null;
      // A covering/wrapped waveform must not hide a real sound target from
      // selection, copy or DEL. Only empty continuation cells redirect.
      final sample = bank.getSampleData(cell.ref.sample_slot);
      return sample.loaded && sample.isRecording ? index : null;
    }
    final lane = _micLaneFor(table, bank, section, column, step);
    return lane == null
        ? null
        : (lane.anchorStep - table.getSectionStartStep(section)) * cols.length +
            index % cols.length;
  };

  @override
  Widget build(BuildContext context) {
    final geometryEdit = context.read<EditState>();
    if (widget.sectionIndexOverride == null) {
      _geometryEdit = geometryEdit;
      geometryEdit.recordingAnchorForCell = _recordingResolver;
    }
    _gridBuildCount++;
    if (kShouldLogSequencerProfiling && (_gridBuildCount % 240 == 0)) {
      Log.d('[SAMPLE_GRID_PROFILE] build_count=$_gridBuildCount', 'SOUND_GRID');
    }
    // Include layer sub-step flags: they change without activeTutorialStep changing.
    final tutorialDeps = context.select((AppState s) => (
          s.activeTutorialStep,
          s.isLayersTabDone,
          s.isLayersMuteDone,
          s.isLayersUnmuteDone,
          s.showJumpValueTwoPointer,
          s.showJumpCopyPointer,
          s.showJumpPasteTargetCellPointer,
          s.showJumpPasteButtonOnlyPointer,
        ));
    final tutorialStep = tutorialDeps.$1;
    final appState = context.read<AppState>();
    final layerSettingsSelected = context.select<MultitaskPanelState, bool>(
        (panel) => panel.currentMode == MultitaskPanelMode.layerSettings);
    final cellsSelected =
        context.select<UiSelectionState, bool>((state) => state.isCells);
    return Consumer<TableState>(
      builder: (context, tableState, child) {
        final int numSoundGrids =
            tableState.totalLayers; // Derive from table state

        // Initialize sound grids if not already done or if number changed
        if (tableState.uiSoundGridOrder.length != numSoundGrids) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            tableState.uiInitializeSoundGrids(numSoundGrids);
          });
          return const Center(child: CircularProgressIndicator());
        }

        // Get TableState for reading cell data from the new table system (already provided)

        final bool isFlat =
            tableState.uiSoundGridViewMode == SoundGridViewMode.flat;
        return Container(
          margin: const EdgeInsets.only(
              top: 0, bottom: 0), // Move entire sound grid structure
          decoration: BoxDecoration(
            border: Border.all(
              color: AppColors.of(context).sequencerBorder,
              width: 0,
            ),
            borderRadius: BorderRadius.circular(2), // Sharp corners
            boxShadow: [
              // Protruding effect
              BoxShadow(
                color: AppColors.of(context).sequencerShadow,
                blurRadius: 2,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: isFlat
              ? _buildFlatTabs(
                  tableState,
                  layerSettingsSelected: layerSettingsSelected && !cellsSelected,
                  tutorialStep: tutorialStep,
                  appState: appState,
                )
              : StackedCardsWidget(
                  numCards: numSoundGrids,
                  cardWidthFactor: 0.98,
                  cardHeightFactor: 0.98,
                  offsetPerDepth: const Offset(0, -8),
                  scaleFactorPerDepth: 0.02,
                  borderRadius: 2.0, // Sharp corners
                  cardColors: [
                    AppColors.of(context).sequencerSurfaceBase,
                    AppColors.of(context).sequencerSurfaceRaised,
                  ],
                  activeCardIndex: tableState.uiCurrentSoundGridIndex,
                  cardBuilder: (index, width, height, depth) {
                    // INVERSION LOGIC: Stack index 0 = back card, but we want L1 to be front
                    // So we need to invert: front card (highest stack index) = L1 (first grid)
                    final invertedIndex = numSoundGrids - 1 - index;
                    final actualSoundGridId =
                        tableState.uiSoundGridOrder[invertedIndex];

                    // Define subtle colors for each card ID (non-vibrant, more professional)
                    final availableColors = [
                      const Color(0xFF4B5563), // Gray-600
                      const Color(0xFF6B7280), // Gray-500
                      const Color(0xFF374151), // Gray-700
                      const Color(0xFF9CA3AF), // Gray-400
                      const Color(0xFF1F2937), // Gray-800
                      const Color(0xFF111827), // Gray-900
                      const Color(0xFFD1D5DB), // Gray-300
                      const Color(0xFFF3F4F6), // Gray-100
                      const Color(
                          0xFF6B7280), // Gray-500 (repeat for more grids)
                      const Color(
                          0xFF374151), // Gray-700 (repeat for more grids)
                    ];
                    final cardColor = availableColors[
                        actualSoundGridId % availableColors.length];

                    // The front card is the one that matches the current sound grid index
                    final isFrontCard =
                        actualSoundGridId == tableState.uiCurrentSoundGridIndex;

                    // Wrap everything in a container with minimal extra space for the label tab
                    return SizedBox(
                      width: width,
                      height:
                          height + 100, // More space for tabs positioned lower
                      child: Stack(
                        clipBehavior: Clip
                            .none, // Allow tabs to be positioned outside bounds if needed
                        children: [
                          // Main card positioned to leave space for tab at top
                          Positioned(
                            top: 37, // More space for tab positioned lower
                            left: 0,
                            child: _buildMainCard(
                              width: width,
                              height: height,
                              cardColor: cardColor,
                              isFrontCard: isFrontCard,
                              depth: depth,
                              actualSoundGridId: actualSoundGridId,
                              index: index,
                              tableState: tableState,
                              tutorialStep: tutorialStep,
                              appState: appState,
                            ),
                          ),
                          // Clickable tab label positioned above the card
                          // Use actualSoundGridId for positioning to maintain fixed horizontal positions
                          Positioned(
                            top:
                                15, // Positioned lower to stay within container bounds
                            left: _calculateTabPosition(
                                actualSoundGridId, width, numSoundGrids),
                            child: _buildClickableTabLabel(
                              gridIndex: actualSoundGridId,
                              cardColor: cardColor,
                              isFrontCard: isFrontCard,
                              depth: depth,
                              tabWidth:
                                  _calculateTabWidth(width, numSoundGrids),
                              tableState: tableState,
                              layerSettingsSelected: layerSettingsSelected,
                              tutorialStep: tutorialStep,
                              appState: appState,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        );
      },
    );
  }

  /// Cell outline used outside a dragged selection range.
  Border _selectionBorderForCell({
    required int index,
    required int gridCols,
    required int row,
    required int col,
    required Set<int> selectedSet,
  }) {
    final hasLeft = col > 0 && selectedSet.contains(index - 1);
    final hasRight = col < gridCols - 1 && selectedSet.contains(index + 1);
    final hasTop = row > 0 && selectedSet.contains(index - gridCols);
    final hasBottom = selectedSet.contains(index + gridCols);

    return selectionOutlineBorder(
      hasLeft: hasLeft,
      hasRight: hasRight,
      hasTop: hasTop,
      hasBottom: hasBottom,
    );
  }

  // 🎯 PERFORMANCE: Cell that only rebuilds when current step changes or cell data changes
  Widget _buildEnhancedGridCell(
    BuildContext context,
    TableState tableState,
    int index, {
    required _SoundGridRowLayoutMetrics metrics,
    required int currentStep,
    required Set<int> selectedSet,
    required TutorialStep tutorialStep,
    required AppState appState,
  }) {
    final gridCols = tableState.getVisibleCols().length;
    final row = index ~/ gridCols;
    final col = index % gridCols;
    final currentLayer = tableState.uiSelectedLayer;
    final isLayerMuted = tableState.isLayerMuted(currentLayer);
    final isColumnMuted = tableState.isLayerColumnMuted(currentLayer, col);
    final isLayerSoloed = tableState.isLayerSoloed(currentLayer);
    final isColumnSoloed = tableState.isLayerColumnSoloed(currentLayer, col);
    final mutedVisual = isLayerMuted || isColumnMuted;
    // Layer mute suppresses solo highlight; no simultaneous mute + solo for the layer.
    final soloVisual = !isLayerMuted && (isLayerSoloed || isColumnSoloed);

    // Calculate absolute step and column for TableState (respect section override)
    final sectionIndex =
        widget.sectionIndexOverride ?? tableState.uiSelectedSection;
    final absoluteStep = tableState.getSectionStartStep(sectionIndex) + row;
    final layerStartCol = tableState.getLayerStartCol();
    final absoluteCol = layerStartCol + col;

    final bool isFirstTutorialCell =
        widget.sectionIndexOverride == null && row == 0 && col == 0;
    final bool isCopyPasteTutorialAnchorCell = widget.sectionIndexOverride ==
            null &&
        tutorialStep == TutorialStep.sequencerCopyPasteHint &&
        ((row == 0 && col == 0 && appState.showCopyPasteSourceCellHighlight) ||
            (row == 2 && col == 2 && appState.showPastePointer));
    final int? jumpPasteSourceFlatIndex =
        _jumpPasteSourceFlatIndex(tableState, appState, tutorialStep);
    final bool isJumpPasteSourceCell = widget.sectionIndexOverride == null &&
        tutorialStep == TutorialStep.sequencerJumpPasteHint &&
        appState.showJumpCopyPointer &&
        jumpPasteSourceFlatIndex != null &&
        index == jumpPasteSourceFlatIndex;
    final bool isJumpPasteTargetCell = widget.sectionIndexOverride == null &&
        row == 2 &&
        col == 0 &&
        tutorialStep == TutorialStep.sequencerJumpPasteHint &&
        appState.showJumpPasteTargetCellPointer;
    final bool pulseCopyPasteTutorialCell = isCopyPasteTutorialAnchorCell;
    final bool pulseJumpPasteCell = isJumpPasteSourceCell ||
        isJumpPasteTargetCell ||
        pulseCopyPasteTutorialCell;
    final bool isTutorialCell = isFirstTutorialCell &&
        tutorialStep == TutorialStep.sequencerFirstCellHint;
    final Key? cellTutorialKey = isTutorialCell
        ? appState.firstCellTutorialKey
        : (isCopyPasteTutorialAnchorCell
            ? appState.copyPasteTargetCellTutorialKey
            : (isJumpPasteSourceCell
                ? appState.jumpPasteSourceCellTutorialKey
                : (isJumpPasteTargetCell
                    ? appState.jumpPasteTargetCellTutorialKey
                    : null)));
    final bool shouldBlinkTutorialCell = isFirstTutorialCell &&
        (tutorialStep == TutorialStep.sequencerFirstCellHint ||
            tutorialStep == TutorialStep.sequencerSelectSampleHint);

    return ValueListenableBuilder<CellData>(
      valueListenable: tableState.getCellNotifier(absoluteStep, absoluteCol),
      builder: (context, cellData, child) {
        final isInSelectionMode =
            context.select((EditState e) => e.isInSelectionMode);
        final isActivePad =
            false; // UI-only highlight not yet wired in TableState
        final placedSample =
            cellData.sampleSlot >= 0 ? cellData.sampleSlot : null;
        final hasPlacedSample = placedSample != null;
        final command = cellData.command;
        final sourceCellKey = _cellKey(absoluteStep, absoluteCol);
        final isPendingMovedSource =
            _pendingMovedSourceCells.contains(sourceCellKey);
        final hasPlacedSampleForDisplay =
            hasPlacedSample && !isPendingMovedSource;
        final bank = context.read<SampleBankState>();
        final lane = _micLaneFor(
            tableState, bank, sectionIndex, absoluteCol, absoluteStep);
        final coveredByLane = lane?.contains(absoluteStep) ?? false;
        final showLane = command == null && coveredByLane;
        _resolvePendingSourceCellIfCleared(
            absoluteStep, absoluteCol, cellData.isNotEmpty);

        final micFill =
            context.select<MicRecordingState?, MicRecordingGridFill?>(
                (mic) => mic?.gridFillForSection(sectionIndex));
        final micSelection = context.select<MicRecordingState?, (bool, int?)>(
            (mic) => (mic?.microphoneMode ?? false, mic?.selectedColumn));
        final micMode = micSelection.$1;
        final isMicColumn = micMode &&
            micSelection.$2 == absoluteCol &&
            selectedSet.contains(index);
        final isMicStart = micFill?.isStart(absoluteStep, absoluteCol) ?? false;
        final isMicTrail =
            micFill?.isTrail(absoluteStep, absoluteCol, currentStep) ?? false;

        final colors = AppColors.of(context);
        final isScoreEvent = colors.isScore && hasPlacedSampleForDisplay &&
            !isMicStart && !isMicTrail && !showLane;
        Color cellColor;
        if (!simpleSequencerUi && command != null && !isPendingMovedSource) {
          cellColor = colors.sequencerSurfaceRaised;
        } else if (isMicStart || isMicTrail || showLane) {
          cellColor = Color.alphaBlend(
              _getSampleColorForGrid(
                      isMicStart || isMicTrail
                          ? micFill!.sampleSlot
                          : lane!.slot,
                      context)
                  .withValues(alpha: 0.06),
              AppColors.of(context).sequencerCellEmpty);
        } else if (hasPlacedSampleForDisplay) {
          cellColor = _getSampleColorForGrid(placedSample, context);
        } else {
          // Alternate cell color for every 4th row (1, 5, 9, etc. in 1-indexed terms)
          final isAlternateRow = row % 4 == 0;
          cellColor = _usesPewter && colors.isScore
              ? _pewterGridSurface
              : isAlternateRow
                  ? colors.sequencerCellEmptyAlternate
                  : colors.sequencerCellEmpty;
        }

        return DragTarget<Object>(
          onWillAcceptWithDetails: (DragTargetDetails<Object?> details) {
            if (micMode || _editorLocked) return false;
            final data = details.data;
            return data is int || data is GridCellDragData;
          },
          onAcceptWithDetails: (DragTargetDetails<Object?> details) {
            if (micMode || _editorLocked) return;
            final data = details.data;
            if (data == null) return;
            if (!appState.canInteractWithTutorialTarget(
                TutorialInteractionTarget.sampleGrid)) {
              return;
            }
            final ts = Provider.of<TableState>(context, listen: false);
            final gridCols = ts.getVisibleCols().length;
            final row = index ~/ gridCols;
            final col = index % gridCols;
            final sectionIndex =
                widget.sectionIndexOverride ?? ts.uiSelectedSection;
            final targetStep = ts.getSectionStartStep(sectionIndex) + row;
            final layerStartCol = ts.getLayerStartCol();
            final targetCol = layerStartCol + col;

            if (data is int) {
              ts.setCell(targetStep, targetCol, data, -1.0, -1.0);
              Log.d(
                  ' [DRAG] Set cell [$targetStep, $targetCol] = sample $data');
            } else if (data is GridCellDragData) {
              if (data.sourceAbsoluteStep == targetStep &&
                  data.sourceAbsoluteCol == targetCol) {
                return;
              }
              _hideMovedSourceCellTemporarily(
                  data.sourceAbsoluteStep, data.sourceAbsoluteCol);
              ts.runCellBatchEdit(() {
                ts.setCell(targetStep, targetCol, data.sampleSlot, data.volume,
                    data.pitch, pan: data.pan);
                ts.clearCell(data.sourceAbsoluteStep, data.sourceAbsoluteCol);
              });
              Log.d(
                  ' [DRAG] Move cell [${data.sourceAbsoluteStep},${data.sourceAbsoluteCol}] → [$targetStep,$targetCol]');
            }
          },
          builder: (context, candidateData, rejectedData) {
            final colors = AppColors.of(context);
            final stepHighlight =
                context.select<ValueNotifier<int?>, int>((playhead) {
              final activeRow = playhead.value;
              if (activeRow == null) return 0;
              if (row == activeRow) return 2;
              final rowCount = tableState.getSectionStepCount(sectionIndex);
              return rowCount > 1 && row == (activeRow - 1) % rowCount ? 1 : 0;
            });
            Color highlight(Color fill) {
              if (stepHighlight == 0) return fill;
              if (!hasPlacedSampleForDisplay || showLane || isMicTrail || isMicStart) {
                return Color.alphaBlend(
                  Colors.white.withValues(alpha: stepHighlight == 2 ? .075 : .001),
                  fill,
                );
              }
              final brightness = stepHighlight == 2 ? 1.46 : 1.007;
              final saturation = stepHighlight == 2 ? 1.12 : 1.0;
              final neutral = .213 * fill.r + .715 * fill.g + .072 * fill.b;
              double channel(double value) =>
                  ((neutral + (value - neutral) * saturation) * brightness)
                      .clamp(0.0, 1.0);
              return fill.withValues(
                red: channel(fill.r),
                green: channel(fill.g),
                blue: channel(fill.b),
              );
            }
            final bool isDragHovering = candidateData.isNotEmpty;
            final bool isSelected = selectedSet.contains(index);
            final isRangeSelection =
                isInSelectionMode && _selectionCellIndices.length > 1;
            final hasCellSelection = _selectionCellIndices.contains(index) &&
                    (!isMicColumn || isInSelectionMode) &&
                    !showLane &&
                    context.read<EditState>().micLaneSelection == null;
            final pewterSingle =
                _usesPewter && hasCellSelection && !isRangeSelection;
            final pewterRange = _usesPewter && isRangeSelection && hasCellSelection;
            final selectedNote = (pewterSingle || pewterRange) &&
                hasPlacedSampleForDisplay && !isMicStart && !isMicTrail;
            Color selectionFill(Color color) {
              final base = highlight(color);
              if (!pewterRange || !selectedNote) return base;
              return base.withValues(
                red: (base.r * 1.10).clamp(0.0, 1.0),
                green: (base.g * 1.10).clamp(0.0, 1.0),
                blue: (base.b * 1.10).clamp(0.0, 1.0),
              );
            }
            final selectedBorder = !hasCellSelection || _usesPewter
                ? null
                : _selectionBorderForCell(
                    index: index,
                    gridCols: gridCols,
                    row: row,
                    col: col,
                    selectedSet: _selectionCellIndices,
                  );
            final surfaceRadius = isScoreEvent || stepHighlight != 0
                ? BorderRadius.circular(4)
                : BorderRadius.zero;

            Widget buildSurface(Color fill, {LinearGradient? gradient}) => Container(
              key: cellTutorialKey,
              width: double.infinity,
              height: double.infinity,
              foregroundDecoration: selectedBorder == null || isRangeSelection
                  ? null
                  : BoxDecoration(border: selectedBorder, borderRadius: surfaceRadius),
              decoration: BoxDecoration(
                color: isDragHovering
                    ? AppColors.of(context).sequencerAccent.withOpacity(0.8)
                    : selectionFill(fill),
                gradient: isDragHovering || gradient == null
                    ? null
                    : stepHighlight == 0 && !pewterRange
                        ? gradient
                        : LinearGradient(
                            begin: gradient.begin,
                            end: gradient.end,
                            stops: gradient.stops,
                            colors: gradient.colors.map(selectionFill).toList(),
                          ),
                borderRadius: surfaceRadius,
                border: colors.isScore ? null : selectedBorder != null
                    ? _transparentSelectionBorder(selectedBorder)
                    : isMicColumn || showLane || isMicStart || isMicTrail
                        ? null
                        : isDragHovering
                            ? Border.all(
                                color: colors.sequencerAccent,
                                width: 0.75,
                              )
                            : Border.all(
                                color: cellBorderColor,
                                width: cellBorderWidth,
                              ),
                boxShadow: colors.isScore || isMicColumn || showLane || isMicStart || isMicTrail
                    ? null
                    : isSelected && !_usesPewter &&
                            (hasPlacedSampleForDisplay || command != null)
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.24),
                              offset: const Offset(1.2, 2.0),
                              blurRadius: 3,
                            ),
                          ]
                        : [
                            BoxShadow(
                              color: colors.sequencerShadow,
                              blurRadius: 1,
                              offset: const Offset(0, 0.5),
                            ),
                          ],
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final basePadding =
                      math.min(constraints.maxWidth, constraints.maxHeight) *
                          (cellPaddingPercent / 100.0);
                  final actualPadding = basePadding + 1.0;
                  return Stack(
                    children: [
                      Padding(
                        padding: EdgeInsets.all(actualPadding),
                        child: command != null && !isPendingMovedSource
                            ? (coveredByLane ? null : Center(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(_commandText(command),
                                    semanticsLabel: command.label,
                                    style: TextStyle(
                                      fontFamily: colors.monoFamily,
                                      color: colors.sequencerText,
                                    ),
                                  ),
                                ),
                              ))
                            : hasPlacedSampleForDisplay &&
                                !isMicStart &&
                                !isMicTrail &&
                                !showLane
                            ? _buildSampleCellContent(
                                context,
                                tableState,
                                index,
                                placedSample,
                                isActivePad,
                                isDragHovering)
                            : colors.isScore && !showLane && !isMicStart && !isMicTrail
                                ? Align(
                                    alignment: _usesPewter
                                        ? Alignment.center : Alignment.centerLeft,
                                    child: Padding(
                                      padding: EdgeInsets.only(left: _usesPewter ? 0 : 7),
                                      child: Text('·', style: TextStyle(
                                          fontFamily: colors.monoFamily,
                                          color: stepHighlight == 2
                                              ? colors.sequencerText
                                              : _usesPewter
                                                  ? const Color(0xFF6F6F6B)
                                                  : colors.sequencerLightText)),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                      ),
                      if (!colors.isScore && mutedVisual)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: Container(
                              color: Colors.black.withOpacity(0.26),
                            ),
                          ),
                        ),
                      if (!colors.isScore && !mutedVisual && soloVisual)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: Container(
                              color: const Color(0xFFF4D35E).withOpacity(0.18),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            );

            Widget buildEventSurface(double volume) {
              final brightness = mutedVisual
                  ? (volume.isFinite ? volume.clamp(0.0, 1.0) : 1.0) * 0.35
                  : volume;
              return buildSurface(
                  colors.eventFill(cellColor, volume: brightness),
                  gradient: colors.scoreEventPanGradient(
                    cellColor,
                    volume: brightness,
                    pan: cellData.pan,
                  ),
              );
            }

            Widget surface;
            if (isScoreEvent && cellData.volume < 0) {
              surface = ValueListenableBuilder<double>(
                valueListenable: bank.getSampleVolumeNotifier(placedSample),
                builder: (context, volume, _) => buildEventSurface(volume),
              );
            } else {
              surface = isScoreEvent
                  ? buildEventSurface(cellData.volume)
                  : buildSurface(cellColor);
            }

            if (pewterSingle && !isMicStart && !isMicTrail) {
              surface = CustomPaint(
                foregroundPainter: const PewterSelectionPainter(radius: 4),
                child: surface,
              );
            }
            if (selectedNote) {
              final targetScale = pewterRange ? 1.015 : 1.035;
              // A single lifted note can use the full gap. Two lifted neighbors
              // can each use half so their surfaces never overlap.
              final gapFactor = _usesPewter && !pewterRange ? 2.0 : 1.0;
              final scale = math.min(
                targetScale,
                1.0 + gapFactor * math.min(
                  math.max(0, metrics.actualCellSpacing - (pewterRange ? 1 : 0)) /
                      metrics.actualCellWidth,
                  math.max(0, metrics.actualRowSpacing - (pewterRange ? 1 : 0)) /
                      metrics.actualRowHeight,
                ),
              );
              surface = Transform.scale(
                key: ValueKey(pewterRange ? 'selected-range-note-lift' : 'selected-note-lift'),
                scale: scale,
                transformHitTests: false,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0x73000000),
                        offset: Offset(0, pewterRange ? 2 : 3),
                        blurRadius: pewterRange ? 6 : 8,
                      ),
                    ],
                  ),
                  child: surface,
                ),
              );
            }

            final Widget tutorialWrapped = shouldBlinkTutorialCell
                ? _TutorialBlinkCell(child: surface)
                : surface;

            Widget gestureChild = GestureDetector(
              onTap: () {
                if (_editorLocked) return;
                final canTapAnyGridCell =
                    appState.canInteractWithTutorialTarget(
                  TutorialInteractionTarget.sampleGrid,
                );
                final canTapFirstTutorialCell = isTutorialCell &&
                    appState.canInteractWithTutorialTarget(
                      TutorialInteractionTarget.firstGridCell,
                    );
                if (!canTapAnyGridCell && !canTapFirstTutorialCell) {
                  return;
                }
                if (colors.isScore) HapticFeedback.selectionClick();
                if (micMode && !context.read<EditState>().isInSelectionMode) {
                  _selectMicColumn(index, context.read<MicRecordingState>());
                  return;
                }
                if (showLane && !context.read<EditState>().isInSelectionMode) {
                  _selectLaneBounds(
                      tableState, absoluteCol, sectionIndex, lane);
                  return;
                }
                context.read<UiSelectionState>().selectCells();
                final edit = Provider.of<EditState>(context, listen: false);
                if (edit.isInSelectionMode) {
                  edit.toggleCellInSelectionMode(index);
                } else {
                  edit.selectSingleCell(index);
                }
                tableState.uiHandlePadPress(index);

                Provider.of<MultitaskPanelState>(context, listen: false)
                    .showCellSettings();
                if (isTutorialCell) {
                  context.read<AppState>().advanceTutorialToSelectSample();
                }
              },
              child: TutorialPulseWidget(
                enabled: pulseJumpPasteCell,
                borderRadius: BorderRadius.zero,
                child: tutorialWrapped,
              ),
            );

            final bool canDrag = !_editorLocked &&
                !showLane &&
                !micMode &&
                cellData.isNotEmpty &&
                !isPendingMovedSource &&
                !cellData.isProcessing &&
                !isInSelectionMode &&
                appState.canInteractWithTutorialTarget(
                    TutorialInteractionTarget.sampleGrid);

            if (canDrag) {
              final slot = cellData.sampleSlot;
              final dragData = GridCellDragData(
                sourceAbsoluteStep: absoluteStep,
                sourceAbsoluteCol: absoluteCol,
                sampleSlot: slot,
                volume: cellData.volume,
                pitch: cellData.pitch,
                pan: cellData.pan,
              );
              gestureChild = LongPressDraggable<GridCellDragData>(
                data: dragData,
                feedback: Builder(
                  builder: (_) {
                    if (command != null) {
                      return Material(
                        color: simpleSequencerUi ? Colors.transparent : colors.sequencerSurfaceRaised,
                        child: SizedBox(
                          width: 76,
                          height: 42,
                          child: Center(child: Text(_commandText(command))),
                        ),
                      );
                    }
                    final volume = cellData.volume < 0
                        ? bank.getSampleVolumeNotifier(slot).value
                        : cellData.volume;
                    final identity = _getSampleColorForGrid(slot, context);
                    final radius = BorderRadius.circular(colors.isScore ? 4 : 2);
                    return _DragPulseShell(
                      child: Material(
                        color: colors.eventFill(identity, volume: volume),
                        elevation: 4,
                        shadowColor: Colors.black45,
                        borderRadius: radius,
                        child: Container(
                          width: 76,
                          height: 42,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 4),
                          decoration: BoxDecoration(
                            borderRadius: radius,
                            gradient: colors.scoreEventPanGradient(
                              identity,
                              volume: volume,
                              pan: cellData.pan,
                            ),
                            border: Border.all(
                              color: colors.sequencerBorder,
                              width: 1,
                            ),
                          ),
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: _buildCellDragFeedbackContent(
                                context,
                                slot,
                                cellData.volume,
                                cellData.pitch,
                                cellData.pan,
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                childWhenDragging: Container(
                  width: double.infinity,
                  height: double.infinity,
                  decoration: BoxDecoration(
                    color: row % 4 == 0
                        ? AppColors.of(context).sequencerCellEmptyAlternate
                        : AppColors.of(context).sequencerCellEmpty,
                    border: Border.all(
                      color: cellBorderColor,
                      width: cellBorderWidth,
                    ),
                  ),
                ),
                child: gestureChild,
              );
            }

            return Semantics(
              key: ValueKey(
                  'grid-cell-$sectionIndex-$absoluteStep-$absoluteCol'),
              selected: isMicColumn || isSelected,
              label: micMode
                  ? 'Microphone column ${col + 1}, step ${row + 1}'
                  : null,
              child: gestureChild,
            );
          },
        );
      },
    );
  }

  Widget _buildFlatTabs(
    TableState tableState, {
    required bool layerSettingsSelected,
    required TutorialStep tutorialStep,
    required AppState appState,
  }) {
    final int numSoundGrids = tableState.totalLayers;
    return Column(
      children: [
        SizedBox(
          key: widget.sectionIndexOverride == null &&
                  tutorialStep == TutorialStep.sequencerLayersHint
              ? appState.layersRowTutorialKey
              : null,
          height: 42,
          child: ValueListenableBuilder<int>(
            valueListenable: tableState.uiSelectedLayerNotifier,
            builder: (context, selectedLayer, _) {
              return ValueListenableBuilder<LayerMode>(
                valueListenable: tableState.layerModeNotifier,
                builder: (context, viewMode, __) {
                  return Row(
                    children: List.generate(numSoundGrids, (i) {
                      final isActive = selectedLayer == i;
                      final layerLabel = sequencerLayerLabelForIndex(i);
                      // Check THIS layer's mode, not the global mode
                      final layerMode = tableState.getLayerMode(i);
                      return Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          key: widget.sectionIndexOverride == null &&
                                  tutorialStep ==
                                      TutorialStep.sequencerLayersHint &&
                                  !appState.isLayersTabDone &&
                                  i == 0
                              ? appState.layerTabTutorialKey
                              : null,
                          onTap: () {
                            if (_editorLocked) return;
                            if (!appState.canInteractWithTutorialTarget(
                                TutorialInteractionTarget.layerTab)) {
                              return;
                            }
                            if (i != selectedLayer || AppColors.of(context).isScore) {
                              HapticFeedback.lightImpact();
                            }
                            debugPrint(
                                '🎨 [SOUND_GRID] Layer tab $layerLabel tapped, current layer: $selectedLayer');
                            tableState.setUiSelectedLayer(i);
                            tableState.uiBringGridToFront(i);
                            context.read<EditState>().clearSelection();
                            context
                                .read<MultitaskPanelState>()
                                .showLayerSettings();
                            if (tutorialStep ==
                                    TutorialStep.sequencerLayersHint &&
                                i == 0) {
                              context.read<AppState>().markLayersTabAction();
                            }
                            debugPrint(
                                '🎨 [SOUND_GRID] After tap, layer should be: $i');
                          },
                          child: TutorialPulseWidget(
                            enabled: tutorialStep ==
                                    TutorialStep.sequencerLayersHint &&
                                !appState.isLayersTabDone,
                            borderRadius: BorderRadius.circular(2),
                            child: _LayerTabLabel(
                              key: ValueKey('layer-tab-$i'),
                              label: layerLabel,
                              isActive: isActive,
                              isSelected: isActive && layerSettingsSelected,
                              showLevel: layerMode == LayerMode.rec,
                              isMuted: tableState.isLayerMuted(i),
                              isSoloed: tableState.isLayerSoloed(i),
                            ),
                          ),
                        ),
                      );
                    }),
                  );
                },
              );
            },
          ),
        ),
        Expanded(
          child: ValueListenableBuilder<int>(
            valueListenable: tableState.uiSelectedLayerNotifier,
            builder: (context, selectedLayer, _) {
              return ValueListenableBuilder<LayerMode>(
                valueListenable: tableState.layerModeNotifier,
                builder: (context, viewMode, __) {
                  if (viewMode == LayerMode.rec) {
                    return MicrophoneEditorLock(
                        child: _buildLineMicContent(tableState));
                  }
                  // Do not key by layer: same ScrollController must stay attached so
                  // vertical position is preserved when switching layers in a section.
                  return _buildGridContent(
                    tableState,
                    tutorialStep: tutorialStep,
                    appState: appState,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildSampleCellContent(
      BuildContext context,
      TableState tableState,
      int index,
      int sampleSlot,
      bool isActivePad,
      bool isDragHovering) {
    // Get volume and pitch values from states
    final sectionStart = tableState.getSectionStartStep(
        widget.sectionIndexOverride ?? tableState.uiSelectedSection);
    final gridCols = tableState.getVisibleCols().length;
    final row = index ~/ gridCols;
    final colInSlice = index % gridCols;
    final step = sectionStart + row;
    final col = tableState.getLayerStartCol() + colInSlice;
    final cellData = tableState.getCellNotifier(step, col).value;
    final cellVolume = cellData.volume;
    final cellPitch = cellData.pitch;
    final cellPan = cellData.pan;

    // Listen to sample bank defaults so UI updates when sample defaults change
    final sampleBankState = context.read<SampleBankState>();
    final isRecording = sampleBankState.getSampleData(sampleSlot).isRecording;
    final volNotifier = sampleBankState.getSampleVolumeNotifier(sampleSlot);
    final pitchNotifier = sampleBankState.getSamplePitchNotifier(sampleSlot);

    return ValueListenableBuilder<double>(
      valueListenable: volNotifier,
      builder: (context, sampleVolume, _) {
        return ValueListenableBuilder<double>(
          valueListenable: pitchNotifier,
          builder: (context, samplePitch, __) {
            final colors = AppColors.of(context);
            // Treat sentinel values (-1.0) as "inherit from sample bank"
            final bool usesDefaultVolume = cellVolume < 0.0;
            final bool usesDefaultPitch = cellPitch < 0.0;
            final bool usesDefaultPan = cellPan < 0.0;

            final effectiveVolume =
                usesDefaultVolume ? sampleVolume : cellVolume;
            final effectivePitch = usesDefaultPitch ? samplePitch : cellPitch;
            final effectivePan = usesDefaultPan ? 0.5 : cellPan.clamp(0.0, 1.0);

            if (colors.isScore) {
              final name = sliderPositionToNoteName(
                pitchMultiplierToSliderPosition(effectivePitch.isFinite ? effectivePitch : 1),
              );
              final textColor = isDragHovering
                  ? colors.sequencerPageBackground
                  : colors.scoreEventText;
              return Semantics(
                label: '${isRecording ? 'Recording, ' : ''}$name, volume ${(effectiveVolume * 100).round()}, pan ${_formatPanDisplay(effectivePan)}',
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        isRecording ? 'REC $name' : name,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontFamily: colors.monoFamily,
                          fontSize: 11,
                          color: textColor,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }

            // Check if values are non-default (cell overrides)
            final hasVolumeOverride =
                !usesDefaultVolume && (cellVolume - sampleVolume).abs() > 0.001;
            final hasPitchOverride =
                !usesDefaultPitch && (cellPitch - samplePitch).abs() > 0.001;
            final hasPanOverride =
                !usesDefaultPan && (effectivePan - 0.5).abs() > 0.001;

            // Only show table if there are non-default values
            final showEffectsTable =
                hasVolumeOverride || hasPitchOverride || hasPanOverride;

            if (!showEffectsTable && !isRecording) {
              return const SizedBox.shrink();
            }

            final Color effectsColor = (isActivePad || isDragHovering)
                ? AppColors.of(context).sequencerPageBackground
                : colors.sequencerLightText;
            final TextStyle effectsStyle = TextStyle(
              color: effectsColor,
              fontSize: effectsFontSize,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.15,
              height: 1.0,
            );

            Widget chip(String text) {
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.of(context).sequencerPageBackground.withOpacity(0.3),
                  borderRadius: BorderRadius.circular(1),
                ),
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                  style: effectsStyle,
                ),
              );
            }

            return SizedBox.expand(
              child: Center(
                child: ClipRect(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (isRecording) chip('REC'),
                        if (isRecording && showEffectsTable)
                          const SizedBox(width: 4),
                        if (hasPitchOverride)
                          chip(_formatPitchDisplay(effectivePitch)),
                        if (hasPitchOverride &&
                            (hasPanOverride || hasVolumeOverride))
                          const SizedBox(width: 4),
                        if (hasPanOverride)
                          chip(_formatPanDisplay(effectivePan)),
                        if (hasPanOverride && hasVolumeOverride)
                          const SizedBox(width: 4),
                        if (hasVolumeOverride)
                          chip('V${(effectiveVolume * 100).round()}'),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Compact K + V line for drag feedback (opaque; uses effective pitch/volume).
  Widget _buildCellDragFeedbackContent(
    BuildContext context,
    int sampleSlot,
    double cellVolume,
    double cellPitch,
    double cellPan,
  ) {
    final sampleBankState = context.read<SampleBankState>();
    final volNotifier = sampleBankState.getSampleVolumeNotifier(sampleSlot);
    final pitchNotifier = sampleBankState.getSamplePitchNotifier(sampleSlot);
    return ValueListenableBuilder<double>(
      valueListenable: volNotifier,
      builder: (context, sampleVolume, _) {
        return ValueListenableBuilder<double>(
          valueListenable: pitchNotifier,
          builder: (context, samplePitch, __) {
            final usesDefaultVolume = cellVolume < 0.0;
            final usesDefaultPitch = cellPitch < 0.0;
            final usesDefaultPan = cellPan < 0.0;
            final effectiveVolume =
                usesDefaultVolume ? sampleVolume : cellVolume;
            final effectivePitch = usesDefaultPitch ? samplePitch : cellPitch;
            final effectivePan = usesDefaultPan ? 0.5 : cellPan.clamp(0.0, 1.0);

            final colors = AppColors.of(context);
            if (colors.isScore) {
              return Text(
                sliderPositionToNoteName(
                  pitchMultiplierToSliderPosition(effectivePitch.isFinite ? effectivePitch : 1),
                ),
                style: TextStyle(
                  color: colors.scoreEventText,
                  fontFamily: colors.monoFamily,
                ),
              );
            }

            // Match _buildSampleCellContent: only show non-default overrides.
            final hasVolumeOverride =
                !usesDefaultVolume && (cellVolume - sampleVolume).abs() > 0.001;
            final hasPitchOverride =
                !usesDefaultPitch && (cellPitch - samplePitch).abs() > 0.001;
            final hasPanOverride =
                !usesDefaultPan && (effectivePan - 0.5).abs() > 0.001;
            if (!hasVolumeOverride && !hasPitchOverride && !hasPanOverride) {
              return const SizedBox.shrink();
            }

            final style = TextStyle(
              color: AppColors.of(context).sequencerLightText,
              fontSize: effectsFontSize * 0.82,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.12,
              height: 1.0,
            );
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasPitchOverride)
                  Text(_formatPitchDisplay(effectivePitch), style: style),
                if (hasPitchOverride && (hasPanOverride || hasVolumeOverride))
                  Text('  ', style: style),
                if (hasPanOverride) ...[
                  Text(_formatPanDisplay(effectivePan), style: style),
                  if (hasVolumeOverride) Text('  ', style: style),
                ],
                if (hasVolumeOverride)
                  Text('V${(effectiveVolume * 100).round()}', style: style),
              ],
            );
          },
        );
      },
    );
  }

  String _formatPitchDisplay(double pitchRatio) {
    if (!pitchRatio.isFinite || pitchRatio <= 0) return 'K0';
    // Convert pitch ratio to semitones from center (1.0 = 0 semitones)
    final semitones = 12.0 * (math.log(pitchRatio) / math.ln2);
    final semitonesRounded = semitones.round();

    if (semitonesRounded == 0) {
      return 'K0';
    } else if (semitonesRounded > 0) {
      return 'K+$semitonesRounded';
    } else {
      return 'K$semitonesRounded'; // Negative sign is included in the number
    }
  }

  String _formatPanDisplay(double pan01) {
    final panSteps = ((pan01 - 0.5) * 200).round();
    if (panSteps == 0) return 'P0';
    if (panSteps > 0) return 'P+${panSteps.abs()}';
    return 'P${panSteps.abs() * -1}';
  }

  Widget _buildGridRow(
    BuildContext context,
    TableState tableState,
    int rowIndex, {
    required int currentStep,
    required bool isCurrentRow,
    required Set<int> selectedSet,
    required TutorialStep tutorialStep,
    required AppState appState,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth;
        final gridCols = tableState.getVisibleCols().length;
        final m = _SoundGridRowLayoutMetrics.fromViewportWidth(
          availableWidth,
          gridCols,
          appearance: AppColors.of(context),
          compact: _usesPewter,
          cellWidthPercent: cellWidthPercent,
          cellHeightPercent: cellHeightPercent,
          cellSpacingPercent: cellSpacingPercent,
          rowSpacingPercent: rowSpacingPercent,
          rowNumberColumnWidthPercent: rowNumberColumnWidthPercent,
        );

        final colors = AppColors.of(context);
        return Container(
          decoration: colors.isScore
              ? BoxDecoration(color: _usesPewter ? _pewterGridSurface : colors.sequencerCellEmpty)
              : null,
          foregroundDecoration: colors.isScore && !_usesPewter && rowIndex % 4 == 0
              ? BoxDecoration(border: Border(top: BorderSide(
                  color: colors.usesSoftPads
                      ? colors.sequencerBorder.withValues(alpha: .4)
                      : colors.sequencerBorder,
                  strokeAlign: BorderSide.strokeAlignInside)))
              : null,
          padding: EdgeInsets.symmetric(
            horizontal: 0,
            vertical: m.actualRowSpacing / 2, // Use calculated row spacing
          ),
          child: Row(
            children: [
              // Fit the complete step number inside the gutter at any text scale.
              Container(
                width: m.actualRowNumberColumnWidth,
                height: m.actualRowHeight,
                color: colors.isScore
                    ? (_usesPewter ? _pewterGridSurface : colors.sequencerCellEmpty)
                    : rowNumberColumnColor,
                alignment: Alignment.center,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: colors.isScore ? 2 : 0),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${rowIndex + 1}',
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: isCurrentRow
                            ? Colors.white
                            : colors.isScore
                                ? (_usesPewter ? const Color(0xFF6B6B67) : colors.sequencerLightText)
                                : colors.sequencerText,
                        fontWeight: isCurrentRow ? FontWeight.w600 : null,
                        fontFamily: colors.monoFamily,
                        fontSize: colors.isScore ? 11 : 9,
                        letterSpacing: colors.isScore ? 0 : 0.8,
                      ),
                    ),
                  ),
                ),
              ),
              // Grid cells
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: m.sidePadding),
                  child: Row(
                    spacing: colors.isScore ? m.actualCellSpacing : 0,
                    mainAxisAlignment: MainAxisAlignment.start,
                    children: List.generate(gridCols, (colIndex) {
                      final cellIndex = rowIndex * gridCols + colIndex;
                      final cell = Container(
                        width: colors.isScore ? null : m.actualCellWidth,
                        height: m.actualRowHeight,
                        margin: EdgeInsets.symmetric(
                          horizontal: colors.isScore ? 0 : m.actualCellSpacing / 2,
                        ),
                        child: _buildEnhancedGridCell(
                          context,
                          tableState,
                          cellIndex,
                          metrics: m,
                          currentStep: currentStep,
                          selectedSet: selectedSet,
                          tutorialStep: tutorialStep,
                          appState: appState,
                        ),
                      );
                      return colors.isScore ? Expanded(child: cell) : cell;
                    }),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildClickableTabLabel({
    required int gridIndex,
    required Color cardColor,
    required bool isFrontCard,
    required int depth,
    required double tabWidth,
    required TableState tableState,
    required bool layerSettingsSelected,
    required TutorialStep tutorialStep,
    required AppState appState,
  }) {
    final colors = AppColors.of(context);
    return ValueListenableBuilder<int>(
      valueListenable: tableState.uiSelectedLayerNotifier,
      builder: (context, selectedLayer, _) {
        final bool isActive = selectedLayer == gridIndex;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          key: widget.sectionIndexOverride == null &&
                  tutorialStep == TutorialStep.sequencerLayersHint &&
                  !appState.isLayersTabDone &&
                  gridIndex == 0
              ? appState.layerTabTutorialKey
              : null,
          onTap: () {
            if (_editorLocked) return;
            if (!appState.canInteractWithTutorialTarget(
                TutorialInteractionTarget.layerTab)) {
              return;
            }
            if (gridIndex != selectedLayer || AppColors.of(context).isScore) {
              HapticFeedback.lightImpact();
            }
            // Bring this grid to front and switch UI-visible layer
            tableState.uiBringGridToFront(gridIndex);
            tableState.setUiSelectedLayer(gridIndex);
            context.read<EditState>().clearSelection();
            context.read<MultitaskPanelState>().showLayerSettings();
            if (tutorialStep == TutorialStep.sequencerLayersHint &&
                gridIndex == 0) {
              context.read<AppState>().markLayersTabAction();
            }
          },
          child: TutorialPulseWidget(
            enabled: tutorialStep == TutorialStep.sequencerLayersHint &&
                !appState.isLayersTabDone,
            borderRadius: colors.padRadius(),
            child: Container(
              width: tabWidth,
              height: colors.usesSoftPads ? 32 : colors.isScore ? 28 : null,
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: colors.isScore ? 3 : 6),
              foregroundDecoration: !colors.usesSoftPads && isActive && layerSettingsSelected
                  ? _layerTabSelectionOutline()
                  : null,
              decoration: BoxDecoration(
                color: isActive
                    ? colors.sequencerSelectedPad
                    : colors.usesSoftPads ? colors.sequencerInactivePad
                    : colors.isScore ? Colors.transparent : colors.sequencerSurfaceBase,
                borderRadius: colors.padRadius(),
                border: colors.isScore ? null : Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 0.5,
                ),
                boxShadow: colors.isScore ? null : isActive
                    ? [
                        BoxShadow(
                          color: AppColors.of(context).sequencerShadow,
                          blurRadius: 1.5,
                          offset: const Offset(0, 1),
                        ),
                        BoxShadow(
                          color: AppColors.of(context).sequencerSurfaceRaised,
                          blurRadius: 0.5,
                          offset: const Offset(0, -0.5),
                        ),
                      ]
                    : [
                        BoxShadow(
                          color: AppColors.of(context).sequencerShadow,
                          blurRadius: 1,
                          offset: const Offset(0, 0.5),
                        ),
                      ],
              ),
              child: Center(
                child: Text(
                  sequencerLayerLabelForIndex(gridIndex),
                  style: TextStyle(
                    color: isActive
                        ? colors.usesSoftPads ? colors.sequencerText : colors.sequencerPageBackground
                        : colors.sequencerLightText,
                    fontSize: colors.isScore ? 12 : 14,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // Unused helper retained for reference - can be deleted if not needed
  // ignore: unused_element
  Widget _buildTabLabel({
    required int gridIndex,
    required Color cardColor,
    required bool isFrontCard,
    required int depth,
    required double tabWidth,
  }) {
    return Container(
      width: tabWidth,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.9),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: cardColor.withOpacity(0.8),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.2),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Center(
        child: Text(
          sequencerLayerLabelForIndex(gridIndex),
          style: TextStyle(
            color: cardColor,
            fontSize: 14,
            fontWeight: FontWeight.bold,
            letterSpacing: 1,
            fontFamily: 'monospace',
          ),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  Widget _buildMainCard({
    required double width,
    required double height,
    required Color cardColor,
    required bool isFrontCard,
    required int depth,
    required int actualSoundGridId,
    required int index,
    required TableState tableState,
    required TutorialStep tutorialStep,
    required AppState appState,
  }) {
    // Non-front cards are grayed out but still visible
    if (!isFrontCard) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: AppColors.of(context).sequencerSurfaceBase, // Full opacity background
          borderRadius: BorderRadius.circular(2), // Sharp corners
          border: Border.all(
            color: AppColors.of(context).sequencerBorder,
            width: 0.5,
          ),
          boxShadow: [
            BoxShadow(
              color: AppColors.of(context).sequencerShadow,
              blurRadius: 2,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Container(
          margin: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.of(context).sequencerSurfacePressed,
            borderRadius: BorderRadius.circular(2), // Sharp corners
            border: Border.all(
              color: AppColors.of(context).sequencerBorder,
              width: 0.5,
            ),
          ),
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.music_note,
                  color: AppColors.of(context).sequencerLightText,
                  size: 40,
                ),
                const SizedBox(height: 8),
                Text(
                  'Layer ${actualSoundGridId + 1}',
                  style: TextStyle(
                    color: AppColors.of(context).sequencerLightText,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Front card - clearly highlighted as selected
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised, // Gray-beige surface
        borderRadius: BorderRadius.circular(2), // Sharp corners
        border: Border.all(
          color: context.read<EditState>().isInSelectionMode
              ? AppColors.of(context).sequencerAccent
              : AppColors.of(context).sequencerBorder, // Brown accent or subtle border
          width: context.read<EditState>().isInSelectionMode
              ? 2
              : 1, // Thicker border when in selection mode
        ),
        boxShadow: [
          // Strong protruding effect for front card
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 2,
            offset: const Offset(0, -1),
          ),
          // Additional highlight for selection mode
          if (context.read<EditState>().isInSelectionMode)
            BoxShadow(
              color: AppColors.of(context).sequencerAccent.withOpacity(0.3),
              blurRadius: 6,
              offset: const Offset(0, 0),
            ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(2), // Reduced padding
        child: Column(
          children: [
            // Minimal space for tab label above
            const SizedBox(height: 8),
            // Sound grid
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: tableState.uiSelectedLayerNotifier,
                builder: (context, selectedLayer, _) {
                  return ValueListenableBuilder<LayerMode>(
                    valueListenable: tableState.layerModeNotifier,
                    builder: (context, viewMode, __) {
                      if (viewMode == LayerMode.rec) {
                        return MicrophoneEditorLock(
                            child: _buildLineMicContent(tableState));
                      }
                      return _buildGridContent(
                        tableState,
                        tutorialStep: tutorialStep,
                        appState: appState,
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _liftRecordingSpan(
    Widget child, {
    required _SoundGridRowLayoutMetrics metrics,
    required double height,
    required bool openTop,
    required bool openBottom,
  }) {
    // The width and height can grow into adjacent gutters, up to half a gap
    // on either side. Linked recordings stay flush with the section edge.
    final scaleX = 1.0 + math.min(0.035,
        metrics.actualCellSpacing / metrics.actualCellWidth);
    final scaleY = openTop || openBottom
        ? 1.0
        : 1.0 + math.min(0.035, metrics.actualRowSpacing / height);
    return Transform(
      alignment: Alignment.center,
      transform: Matrix4.diagonal3Values(scaleX, scaleY, 1),
      transformHitTests: false,
      child: child,
    );
  }

  Widget _buildMicLaneOverlay(BuildContext context, TableState table,
      double viewportW, double viewportH) {
    return ValueListenableBuilder<int>(
      valueListenable: context.read<PlaybackState>().voicePositionNotifier,
      builder: (overlayContext, __, ___) => _buildMicLaneOverlayContents(
          overlayContext, table, viewportW, viewportH),
    );
  }

  Widget _buildMicLaneOverlayContents(BuildContext context, TableState table,
      double viewportW, double viewportH) {
    final playback = context.watch<PlaybackState>();
    final mic = context.watch<MicRecordingState?>();
    final section = widget.sectionIndexOverride ?? table.uiSelectedSection;
    final sectionSteps = table.getSectionStepCount(section);
    final columns = table.getVisibleCols();
    final colors = AppColors.of(context);
    final metrics = _SoundGridRowLayoutMetrics.fromViewportWidth(
        viewportW, columns.length,
        appearance: colors,
        compact: _usesPewter,
        cellWidthPercent: cellWidthPercent,
        cellHeightPercent: cellHeightPercent,
        cellSpacingPercent: cellSpacingPercent,
        rowSpacingPercent: rowSpacingPercent,
        rowNumberColumnWidthPercent: rowNumberColumnWidthPercent);
    final offset = (_gridScrollPosition?.pixels ?? 0.0) - _gridTopInset;
    final fill = mic?.gridFillForSection(section);
    final bank = context.read<SampleBankState>();
    final children = <Widget>[];
    final edit = context.read<EditState>();
    final selectedTargets = widget.sectionIndexOverride == null && edit.hasSelection
        ? edit.selectedTargetIndices
        : const <int>{};
    final selectedMicColumn = mic?.microphoneMode == true &&
            !edit.isInSelectionMode &&
            widget.sectionIndexOverride == null
        ? mic?.selectedColumn
        : null;
    for (var index = 0; index < columns.length; index++) {
      final column = columns[index];
      final lanes = _micLanesFor(table, bank, section, column);
      final live = fill != null && fill.col == column;
      final left = metrics.firstCellLeft + index * metrics.cellBlock;
      final muted = table.isLayerMuted(table.uiSelectedLayer) ||
          table.isLayerColumnMuted(table.uiSelectedLayer, index);
      final soloed = !muted && (table.isLayerSoloed(table.uiSelectedLayer) ||
          table.isLayerColumnSoloed(table.uiSelectedLayer, index));
      final micSelected = selectedMicColumn == column;
      final selectedLanes = <_MicLaneVisual>{
        if (!live && (!micSelected || _usesPewter))
          for (final lane in lanes)
            if (selectedTargets.contains(
                (lane.anchorStep - lane.sectionStart) * columns.length + index))
              lane,
      };
      final entries = live ? <_MicLaneVisual?>[null] : lanes;
      for (final lane in entries) {
        var count =
            live ? (fill.isSubtracks ? fill.activePass + 1 : 1) : lane!.passes;
        final isSubtracks = live ? fill.isSubtracks : lane!.mode == 2;
        var displayedParts = live ? const <MicLanePart>[] : lane!.parts;
        var displayedSteps = live ? sectionSteps : lane!.steps;
        var displayedLayout = lane?.layout;
        var active = -1;
        double? progress;
        if (live) {
          active = fill.activePass;
        } else if (playback.isPlaying && playback.currentSection == section) {
          final key = (lane!.anchorStep, column);
          final observed =
              playback.getCellPlaybackFrame(lane.anchorStep, column);
          if (observed != -2) _acceptedLaneFrames[key] = observed;
          final frame = _acceptedLaneFrames[key] ?? -1;
          var position = MicLanePlaybackPosition.resolve(
              frame: frame,
              parts: lane.parts,
              firstFrame: lane.firstFrame,
              periodFrames: lane.periodFrames,
              count: count);
          // A pitched continuous Song take can reach audio belonging to an
          // earlier/later section. Show that actual source part, rather than
          // highlighting the section's planned pass or hiding a playing voice.
          if (lane.songProjection == null &&
              isSubtracks &&
              playback.songMode &&
              frame >= 0 &&
              position.part < 0) {
            final allParts =
                _laneAssets[bank.getSampleData(lane.slot).filePath]?.parts;
            if (allParts != null && allParts.isNotEmpty) {
              position = MicLanePlaybackPosition.resolve(
                  frame: frame,
                  parts: allParts,
                  firstFrame: 0,
                  periodFrames: 0,
                  count: allParts.length);
              if (position.part >= 0) {
                displayedParts = allParts;
                count = allParts.length;
                displayedSteps = allParts
                    .map((p) => math.max(1, p.visibleSteps))
                    .reduce(math.max);
                displayedLayout = MicLaneLayout(
                    lane.layout.anchorRow,
                    lane.layout.durationSteps * displayedSteps / lane.steps,
                    sectionSteps,
                    wraps: false);
              }
            }
          }
          active = position.part;
          if (active >= 0) {
            progress = position.progress;
          }
        } else if (!live) {
          _acceptedLaneFrames.remove((lane!.anchorStep, column));
        }
        final spans = live
            ? [
                (
                  startRow: 0.0,
                  steps: sectionSteps.toDouble(),
                  sourceStart: 0.0,
                  sourceEnd: 1.0
                )
              ]
            : displayedLayout!.spans;
        for (var piece = 0; piece < spans.length; piece++) {
          final span = spans[piece];
          final top = span.startRow * metrics.rowBlock - offset;
          final height = span.steps * metrics.rowBlock;
          if (top + height <= 0 || top >= viewportH) continue;
          final key = ValueKey(
              'mic-lane-$section-$column-${live ? 'live' : lane!.anchorStep}-$piece');
          final identity = _getSampleColorForGrid(
              live ? fill.sampleSlot : lane!.slot, context);
          Widget buildFill({double? volume, double pan = -1}) {
            return SubtrackColumnFill(
              key: key,
              passCount: count,
              activePass: active,
              playbackProgress: progress,
              songLoops: playback.getSectionLoopsNum(section),
              songMode: playback.songMode,
              recording: live,
              continuesBefore: lane?.continuesBefore ?? false,
              muted: muted,
              soloed: soloed && !colors.isScore,
              laneSteps: displayedSteps,
              sourceStart: span.sourceStart,
              sourceEnd: span.sourceEnd,
              parts: displayedParts,
              songProjection: lane?.songProjection,
              color: identity,
              volume: volume,
              pan: pan,
            );
          }

          Widget waveform = live || !colors.isScore
              ? buildFill()
              : ValueListenableBuilder<CellData>(
                  valueListenable: table.getCellNotifier(lane!.anchorStep, column),
                  builder: (context, cell, _) {
                    if (cell.volume >= 0) {
                      return buildFill(volume: cell.volume, pan: cell.pan);
                    }
                    return ValueListenableBuilder<double>(
                      valueListenable: bank.getSampleVolumeNotifier(lane.slot),
                      builder: (context, volume, _) =>
                          buildFill(volume: volume, pan: cell.pan),
                    );
                  },
                );
          if (_usesPewter && lane != null && selectedLanes.contains(lane) &&
              lane.songProjection == null && identical(displayedLayout, lane.layout)) {
            final openTop = lane.continuesBefore && span.startRow < .0001;
            final openBottom = lane.continuesAfter &&
                span.startRow + span.steps >= sectionSteps - .0001;
            waveform = _liftRecordingSpan(
              ClipRRect(
                borderRadius: BorderRadius.vertical(
                  top: openTop ? Radius.zero : const Radius.circular(4),
                  bottom: openBottom ? Radius.zero : const Radius.circular(4),
                ),
                child: waveform,
              ),
              metrics: metrics,
              height: height,
              openTop: openTop,
              openBottom: openBottom,
            );
          }
          children.add(Positioned(
            left: left,
            top: top,
            width: metrics.actualCellWidth,
            height: height,
            child: waveform,
          ));
          if (isSubtracks) {
            final counterTop = math.max(0.0, top);
            final counterHeight = math.min(metrics.actualRowHeight,
                math.min(top + height, viewportH) - counterTop);
            final label = live
                ? '${fill.activePass + 1}'
                : playback.isPlaying && playback.currentSection == section
                    ? '${active < 0 ? '–' : active + 1}/$count'
                    : '$count';
            if (counterHeight > 0) {
              children.add(Positioned(
                  left: left,
                  top: counterTop,
                  width: metrics.actualCellWidth,
                  height: counterHeight,
                  child: MicLaneCounter(
                      key: ValueKey('mic-counter-$section-$column'),
                      label: label)));
            }
          }
        }
      }
      for (final lane in lanes) {
        for (final before in [true, false]) {
          if (!(before ? lane.continuesBefore : lane.continuesAfter)) continue;
          if (!lane.selectionSpans.any((span) => before
              ? span.startRow < 0.0001
              : span.startRow + span.steps >= sectionSteps - 0.0001)) continue;
          final y =
              (before ? 0 : sectionSteps * metrics.rowBlock - 14) - offset;
          if (y < 0 || y + 14 > viewportH) continue;
          children.add(Positioned(
            left: left + metrics.actualCellWidth - 18,
            top: y,
            width: 20,
            height: 14,
            child: Semantics(
              label: before
                  ? 'Recording continues from previous section'
                  : 'Recording continues into next section',
              child: Icon(
                  before ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                  key: ValueKey('mic-continuation-$section-$column-$before'),
                  size: 16,
                  color: Colors.white.withValues(alpha: 0.8)),
            ),
          ));
        }
      }
      var selectionPiece = 0;
      for (final lane in selectedLanes) {
        for (final span in lane.selectionSpans) {
          final top = span.startRow * metrics.rowBlock - offset;
          final height = span.steps * metrics.rowBlock;
          if (top + height <= 0 || top >= viewportH) continue;
          final openTop = lane.continuesBefore && span.startRow < .0001;
          final openBottom = lane.continuesAfter &&
              span.startRow + span.steps >= sectionSteps - .0001;
          final key = ValueKey(selectionPiece++ == 0
              ? 'mic-lane-selection'
              : 'mic-lane-selection-$column-${lane.anchorStep}-${span.startRow}');
          Widget outline;
          if (_usesPewter) {
            outline = CustomPaint(
              key: key,
              painter: PewterSelectionPainter(
                radius: 4,
                paintOutsideShadow: true,
                openTop: openTop,
                openBottom: openBottom,
              ),
            );
            if (lane.songProjection == null) {
              outline = _liftRecordingSpan(
                outline,
                metrics: metrics,
                height: height,
                openTop: openTop,
                openBottom: openBottom,
              );
            }
          } else {
            outline = DecoratedBox(
              key: key,
              decoration: BoxDecoration(
                border: selectionOutlineBorder(
                  top: !openTop,
                  bottom: !openBottom,
                ),
              ),
            );
          }
          children.add(Positioned(
            left: left,
            top: top,
            width: metrics.actualCellWidth,
            height: height,
            child: outline,
          ));
        }
      }
      if (lanes.isNotEmpty) {
        final firstRow = math.max(0, (offset / metrics.rowBlock).floor());
        final endRow = math.min(
            sectionSteps, ((offset + viewportH) / metrics.rowBlock).ceil());
        final start = table.getSectionStartStep(section);
        for (var row = firstRow; row < endRow; row++) {
          final step = start + row;
          if (_pendingMovedSourceCells.contains(_cellKey(step, column)) ||
              !lanes.any((lane) => lane.contains(step))) continue;
          final command = table.getCellNotifier(step, column).value.command;
          if (command == null) continue;
          children.add(Positioned(
            left: left,
            top: row * metrics.rowBlock + metrics.actualRowSpacing / 2 - offset,
            width: metrics.actualCellWidth,
            height: metrics.actualRowHeight,
            child: Center(
              child: Text(_commandText(command),
                semanticsLabel: command.label,
                style: TextStyle(
                  backgroundColor: simpleSequencerUi ? null : colors.sequencerSurfaceRaised,
                  color: colors.sequencerText,
                  fontFamily: colors.monoFamily,
                ),
              ),
            ),
          ));
        }
      }
      final height = math.min(viewportH, sectionSteps * metrics.rowBlock - offset);
      final showDestinationTint =
          micSelected && (!_usesPewter || selectedLanes.isEmpty);
      if (height > 0 &&
          (showDestinationTint || (colors.isScore && (muted || soloed)))) {
        children.add(Positioned(
          left: left,
          top: 0,
          width: metrics.actualCellWidth,
          height: height,
          child: DecoratedBox(
            key: ValueKey(colors.isScore
                ? 'score-column-$section-$column'
                : 'mic-column-selection-$section-$column'),
            decoration: BoxDecoration(
              color: muted
                  ? Colors.black.withValues(alpha: 0.16)
                  : soloed
                      ? const Color(0xFFF4D35E).withValues(alpha: 0.13)
                      : colors.sequencerMicColumnTint.withValues(alpha: 0.07),
            ),
          ),
        ));
      }
    }
    return IgnorePointer(child: ClipRect(child: Stack(children: children)));
  }

  Widget _buildGridContent(
    TableState tableState, {
    required TutorialStep tutorialStep,
    required AppState appState,
  }) {
    final showTutorialAnchor = widget.sectionIndexOverride == null &&
        (tutorialStep == TutorialStep.sequencerFirstCellHint ||
            (tutorialStep == TutorialStep.none &&
                appState.showTutorialPromptThisSession) ||
            tutorialStep == TutorialStep.sequencerSelectModeHint ||
            tutorialStep == TutorialStep.sequencerSectionsSwipeHint ||
            tutorialStep == TutorialStep.sequencerSectionTwoStepsHint ||
            tutorialStep == TutorialStep.sequencerSectionTwoSamplesHint ||
            tutorialStep == TutorialStep.sequencerSectionsNavigateHint ||
            tutorialStep == TutorialStep.sequencerLayersHint);
    return Container(
      color: _usesPewter && AppColors.of(context).isScore
          ? _pewterGridSurface : gridBackgroundColor,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewportW = constraints.maxWidth;
          final viewportH = constraints.maxHeight;
          _gridViewportWidth = viewportW;
          _gridViewportHeight = viewportH;
          return Listener(
              onPointerUp: (event) => _stopRowHold(event.pointer),
              onPointerCancel: (event) => _stopRowHold(event.pointer),
              onPointerMove: (event) {
                if (event.pointer == _rowHoldPointer &&
                    (event.position - _rowHoldOrigin!).distance > 18) {
                  _stopRowHold(event.pointer);
                }
              },
              child: GestureDetector(
                dragStartBehavior: DragStartBehavior.down,
                onPanStart: (details) {
                  if (_editorLocked || _rowHoldPointer != null) return;
                  if (!appState.canInteractWithTutorialTarget(
                      TutorialInteractionTarget.sampleGrid)) {
                    return;
                  }
                  _gestureStartPosition = details.localPosition;
                  _gestureMode = GestureMode.undetermined;

                  if (context.read<EditState>().isInSelectionMode) {
                    final cellIndex =
                        _positionToCellIndex(details.localPosition, viewportW);
                    if (cellIndex != null) {
                      if (AppColors.of(context).isScore) {
                        HapticFeedback.selectionClick();
                      }
                      context.read<UiSelectionState>().selectCells();
                      context.read<EditState>().beginDragSelectionAt(cellIndex);
                    }
                  }
                },
                onPanUpdate: (details) {
                  if (!appState.canInteractWithTutorialTarget(
                      TutorialInteractionTarget.sampleGrid)) {
                    return;
                  }
                  _handlePanUpdate(details);
                },
                onPanEnd: (details) {
                  _gestureStartPosition = null;
                  _currentPanPosition = null;
                  _gestureMode = GestureMode.undetermined;
                  _stopAutoScroll();

                  // No-op for new selection logic: selection is finalized incrementally
                },
                child: ValueListenableBuilder<int>(
                  valueListenable:
                      context.read<PlaybackState>().currentStepNotifier,
                  builder: (context, currentStep, _) {
                    return ValueListenableBuilder<Set<int>>(
                      valueListenable:
                          context.read<EditState>().selectedCellsNotifier,
                      builder: (context, selectedSet, __) {
                        final edit = context.read<EditState>();
                        // The rectangle is the placement area, including empty
                        // cells. Sound targets only determine settings/counts.
                        // Recordings draw their own complete piece boundaries.
                        _selectionCellIndices = {
                          for (final index in selectedSet)
                            if (edit.recordingAnchorForCell?.call(index) ==
                                null)
                              index,
                        };
                        final isInSelectionMode =
                            context.watch<EditState>().isInSelectionMode;
                        final locked = context.select<MicRecordingState?, bool>(
                            (mic) => mic?.lockEditor ?? false);
                        final section = widget.sectionIndexOverride ??
                            tableState.uiSelectedSection;
                        final sectionStepCount =
                            tableState.getSectionStepCount(section);
                        final playingSection = context.select(
                          (PlaybackState playback) => playback.isPlaying
                              ? playback.currentSection
                              : null,
                        );
                        final localStep = currentStep -
                            tableState.getSectionStartStep(section);
                        final currentRow = widget.sectionIndexOverride == null &&
                                playingSection == section &&
                                localStep >= 0 &&
                                localStep < sectionStepCount
                            ? localStep
                            : null;
                        return _CurrentStepIndicator(
                          playback: context.read<PlaybackState>(),
                          section: section,
                          row: currentRow,
                          firstStep: tableState.getSectionStartStep(section),
                          rowCount: sectionStepCount,
                          child: Stack(children: [
                          ListView.builder(
                            padding: _usesPewter
                                ? EdgeInsets.only(top: _gridTopInset)
                                : null,
                            controller: _scrollController,
                            physics: !locked &&
                                    (isInSelectionMode ||
                                        _gestureMode == GestureMode.selecting)
                                ? const NeverScrollableScrollPhysics()
                                : const PositionRetainedScrollPhysics(
                                    parent:
                                        ClampingScrollPhysics()), // Prevents jumping when rows are added/removed, no bounce at edges
                            itemCount: sectionStepCount +
                                1, // +1 for the control buttons at the bottom
                            itemBuilder: (context, index) {
                              if (index < sectionStepCount) {
                                // Build a row of grid cells
                                return _buildGridRow(
                                  context,
                                  tableState,
                                  index,
                                  currentStep: currentStep,
                                  isCurrentRow: index == currentRow,
                                  selectedSet: selectedSet,
                                  tutorialStep: tutorialStep,
                                  appState: appState,
                                );
                              } else {
                                // Control buttons at the bottom
                                final bool attachStepControlsTutorialKey =
                                    widget.sectionIndexOverride == null &&
                                        (tutorialStep ==
                                                TutorialStep
                                                    .sequencerSectionTwoSamplesHint ||
                                            tutorialStep ==
                                                TutorialStep
                                                    .sequencerSectionTwoStepsHint);
                                return RepaintBoundary(
                                  key: attachStepControlsTutorialKey
                                      ? appState.gridStepRowControlsTutorialKey
                                      : null,
                                  child: Container(
                                    margin: AppColors.of(context).isScore ? EdgeInsets.zero : const EdgeInsets.only(
                                        bottom: 8, top: 4),
                                    child: _buildGridRowControls(
                                      tableState,
                                      tutorialStep: tutorialStep,
                                      appState: appState,
                                    ),
                                  ),
                                );
                              }
                            },
                          ),
                          Positioned.fill(
                              child: AnimatedBuilder(
                            animation: _scrollController,
                            builder: (overlayContext, _) =>
                                _buildMicLaneOverlay(overlayContext, tableState,
                                    viewportW, viewportH),
                          )),
                          if (isInSelectionMode &&
                              _selectionCellIndices.length > 1 &&
                              edit.micLaneSelection == null)
                            Positioned.fill(
                              child: _buildCellRangeOutline(
                                viewportW,
                                tableState.getVisibleCols().length,
                                sectionStepCount,
                              ),
                            ),
                          // Keep the scroll view mounted as tutorial steps
                          // attach or remove the grid's highlight anchor.
                          if (showTutorialAnchor)
                            Positioned.fill(
                              child: IgnorePointer(
                                key: appState.sampleGridTutorialKey,
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ]),
                        );
                      },
                    );
                  },
                ),
              ));
        },
      ),
    );
  }

  Widget _buildLineMicContent(TableState tableState) {
    final playbackState = context.watch<PlaybackState>();
    final recordingState = context.watch<RecordingState>();
    final waveformState = context.watch<RecordingWaveformState>();
    final micState = context.watch<MicrophoneState>();

    final int displaySection =
        (playbackState.songMode && recordingState.isRecording)
            ? playbackState.currentSection
            : tableState.uiSelectedSection;
    final lines =
        waveformState.getLines(tableState.uiSelectedLayer, displaySection);
    final loopsNum = playbackState.getSectionLoopsNum(displaySection);
    final isRecording = recordingState.isRecording &&
        waveformState.activeLayer == tableState.uiSelectedLayer;
    final shouldCapture = micState.isMicEnabled;
    final isSongMode = playbackState.songMode;

    waveformState.ensureCapture(
      enabled: shouldCapture,
      layer: tableState.uiSelectedLayer,
      section: displaySection,
      playbackState: playbackState,
      tableState: tableState,
      isActuallyRecording:
          recordingState.isRecording, // Pass actual record button state
      levelProvider: micState.getAudioLevel,
    );

    // Calculate line height similar to grid rows (showing ~5 lines in view)
    const double baseRowHeight = 50.0;
    const double lineHeightPercent = 60.0;
    final double actualLineHeight = baseRowHeight * (lineHeightPercent / 100.0);

    // Determine how many lines to show:
    // - Loop mode: Show all recorded lines (unlimited iteration)
    // - Song mode: Show max(recorded lines, loopsNum) to display all data but respect loop limit for playback
    // - No data: Show loopsNum empty lines as placeholder
    final bool hasRecordedData = waveformState.hasRecordedData(
        tableState.uiSelectedLayer, displaySection);
    final int lineCount = hasRecordedData
        ? lines.length // Show all recorded lines
        : loopsNum; // Show placeholder lines if no recording yet

    // Get current step for position indicator (only show if playing)
    final bool isPlaying = playbackState.isPlaying;
    final currentStep = isPlaying ? playbackState.currentStep : null;
    final totalSteps = tableState.getSectionStepCount(displaySection);

    // Calculate which line should be playing based on current step position
    // In loop mode, calculate the loop iteration from step position since engine loop counter is always 0
    final int? currentLoop;
    if (isPlaying && hasRecordedData) {
      if (isSongMode) {
        // Song mode: use engine loop counter
        currentLoop = playbackState.currentSectionLoop;
      } else {
        // Loop mode: calculate loop from step position
        final sectionStartStep = tableState.getSectionStartStep(displaySection);
        final sectionSteps = tableState.getSectionStepCount(displaySection);
        final stepInSection = currentStep! - sectionStartStep;
        currentLoop = stepInSection ~/ sectionSteps; // Integer division
      }

      debugPrint(
          '🔄 [LOOP_COUNTER_DEBUG] UI: currentLoop=$currentLoop, lineCount=$lineCount, isSongMode=$isSongMode, currentStep=$currentStep');
    } else {
      currentLoop = null;
    }

    final int currentLayer = tableState.uiSelectedLayer;

    return Stack(
      children: [
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: gridBackgroundColor,
            borderRadius: BorderRadius.circular(2),
            border: Border.all(
              color: AppColors.of(context).sequencerBorder,
              width: 0.5,
            ),
          ),
          child: ListView.builder(
            controller: _waveformScrollController,
            physics: const PositionRetainedScrollPhysics(
                parent: ClampingScrollPhysics()),
            itemCount: lineCount,
            itemBuilder: (context, index) {
              final samples = hasRecordedData && index < lines.length
                  ? lines[index]
                  : <int>[];
              final bool isActive = !isSongMode || (index < loopsNum);
              final int? activeLineIndex = currentLoop != null
                  ? (isSongMode
                      ? (currentLoop < loopsNum ? currentLoop : null)
                      : (currentLoop % lineCount))
                  : null;
              final int? stepForThisLine =
                  (activeLineIndex == index) ? currentStep : null;
              return LineMicWaveformWidget(
                samples: samples,
                lineIndex: index + 1,
                loopsNum: loopsNum,
                isRecording: isRecording,
                lineHeight: actualLineHeight,
                currentStep: stepForThisLine,
                totalSteps: totalSteps,
                isSongMode: isSongMode,
                isActive: isActive,
                waveformState: waveformState,
                layer: currentLayer,
                section: displaySection,
              );
            },
          ),
        ),
        Positioned(
          bottom: 12,
          right: 12,
          child: _RecLayerRecordButton(layer: currentLayer),
        ),
      ],
    );
  }

  double _calculateTabPosition(int index, double width, int numSoundGrids) {
    // Calculate tab width with relative spacing
    final tabWidth = _calculateTabWidth(width, numSoundGrids);
    final spacingBetweenTabs = _calculateTabSpacing(width, numSoundGrids);

    // Position from left to right with spacing
    final leftMargin = 8.0; // Small left margin

    // Important: Use only the available card width for positioning
    // The cards may be transformed by StackedCardsWidget but tabs need to align with card boundaries
    return leftMargin + (tabWidth + spacingBetweenTabs) * index;
  }

  double _calculateTabWidth(double width, int numSoundGrids) {
    // Calculate available width for tabs (leaving small margins)
    final leftMargin = 8.0;
    final rightMargin = 8.0;
    final availableWidth = width - leftMargin - rightMargin;

    // Calculate spacing between tabs (relative to number of tabs)
    final spacingBetweenTabs = _calculateTabSpacing(width, numSoundGrids);
    final totalSpacing = spacingBetweenTabs * (numSoundGrids - 1);

    // Calculate tab width with relative spacing
    final tabWidth = (availableWidth - totalSpacing) / numSoundGrids;

    // Ensure minimum tab width
    return tabWidth.clamp(40.0, double.infinity);
  }

  double _calculateTabSpacing(double width, int numSoundGrids) {
    // Relative spacing based on number of tabs and available width
    // More tabs = smaller spacing, fewer tabs = more spacing
    final baseSpacing = width * 0.1; // 2% of card width as base
    final scaleFactor = 1.0 / numSoundGrids; // Reduce spacing as tabs increase

    return (baseSpacing * scaleFactor).clamp(2.0, 12.0); // Min 2px, Max 12px
  }

  Set<int> _selectionCellIndices = const {};

  Widget _buildCellRangeOutline(double viewportWidth, int cols, int rows) {
    final metrics = _SoundGridRowLayoutMetrics.fromViewportWidth(
      viewportWidth,
      cols,
      appearance: AppColors.of(context),
      compact: _usesPewter,
      cellWidthPercent: cellWidthPercent,
      cellHeightPercent: cellHeightPercent,
      cellSpacingPercent: cellSpacingPercent,
      rowSpacingPercent: rowSpacingPercent,
      rowNumberColumnWidthPercent: rowNumberColumnWidthPercent,
    );
    final selectedCells = _selectionCellIndices;
    return IgnorePointer(
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _scrollController,
          builder: (context, _) => CustomPaint(
            key: const ValueKey('grid-cell-range-outline'),
            painter: _CellRangeOutlinePainter(
              selectedCells: selectedCells,
              pewter: _usesPewter,
              metrics: metrics,
              cols: cols,
              rows: rows,
              scrollOffset: (_gridScrollPosition?.pixels ?? 0) - _gridTopInset,
            ),
          ),
        ),
      ),
    );
  }

  Timer? _rowHoldTimer;
  int? _rowHoldPointer;
  Offset? _rowHoldOrigin;
  int _rowHoldSerial = 0;
  bool _rowHoldFired = false;

  void _stopRowHold([int? pointer]) {
    if (_rowHoldPointer == null ||
        (pointer != null && pointer != _rowHoldPointer)) return;
    _rowHoldTimer?.cancel();
    _rowHoldPointer = null;
    ++_rowHoldSerial;
    // The release must not also activate FilledButton's ordinary tap.
    Timer.run(() {
      if (_rowHoldPointer == null) _rowHoldFired = false;
    });
  }

  void _startRowHold(PointerDownEvent event, TableState table,
      SectionResizeAction action, AppState app) {
    if (event.buttons != kPrimaryButton ||
        _rowHoldPointer != null ||
        _editorLocked ||
        !app.canInteractWithTutorialTarget(
            TutorialInteractionTarget.sampleGrid)) return;
    _rowHoldPointer = event.pointer;
    _rowHoldOrigin = event.position;
    _rowHoldFired = false;
    final serial = ++_rowHoldSerial;
    final section = table.uiSelectedSection;
    Future<void> repeat() async {
      if (!mounted || serial != _rowHoldSerial) return;
      final steps = table.getSectionStepCount();
      final total =
          List.generate(table.sectionsCount, table.getSectionStepCount)
              .fold<int>(0, (a, b) => a + b);
      if (_editorLocked ||
          table.uiSelectedSection != section ||
          (action == SectionResizeAction.removeRow
              ? steps <= 4
              : total >= table.maxSteps) ||
          !app.canInteractWithTutorialTarget(
              TutorialInteractionTarget.sampleGrid)) {
        _stopRowHold();
        return;
      }
      _rowHoldFired = true;
      final success = await _resizeSection(table, action);
      if (!mounted || serial != _rowHoldSerial) return;
      if (!success) {
        _stopRowHold();
        return;
      }
      // Appending rows moves the footer. Keep it visible while the original
      // pointer remains owned by the stable grid listener, even across rebuilds.
      if (action == SectionResizeAction.addRow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || serial != _rowHoldSerial) return;
          final position = _gridScrollPosition;
          if (position != null && position.hasContentDimensions) {
            position.jumpTo(position.maxScrollExtent);
          }
        });
      }
      _rowHoldTimer = Timer(const Duration(milliseconds: 75), repeat);
    }

    _rowHoldTimer = Timer(const Duration(milliseconds: 350), repeat);
  }

  Future<bool> _resizeSection(
      TableState table, SectionResizeAction action) async {
    if (_editorLocked || TableState.resizeBusyNotifier.value) return false;
    int result;
    try {
      result = await table.resizeSection(action);
    } catch (_) {
      result = 4;
    }
    if (!mounted) return false;
    if (result == 0) {
      context.read<EditState>().clearSelection();
      context.read<UndoRedoState?>()?.syncFromNative();
      HapticFeedback.lightImpact();
    } else if (result != 5) {
      final text = switch (result) {
        2 => 'This change exceeds the song’s row limit.',
        3 =>
          'The recording would overlap another sound. Free that space before rearranging.',
        6 => 'Another section edit is still finishing.',
        _ =>
          'Could not resize the section. Your arrangement was kept unchanged.',
      };
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));
    }
    return result == 0;
  }

  Widget _buildGridRowControls(
    TableState tableState, {
    required TutorialStep tutorialStep,
    required AppState appState,
  }) {
    final steps = tableState.getSectionStepCount();
    final total = List.generate(
            tableState.sectionsCount, (s) => tableState.getSectionStepCount(s))
        .fold<int>(0, (a, b) => a + b);
    final tutorial = widget.sectionIndexOverride == null &&
        tutorialStep == TutorialStep.sequencerSectionTwoStepsHint;
    return LayoutBuilder(builder: (context, constraints) {
      final colors = AppColors.of(context);
      final diameter = colors.isScore ? 28.0 : constraints.maxWidth >= 400 ? 56.0 : 48.0;
      Widget button(String label, SectionResizeAction action, bool enabled,
          {GlobalKey? key}) {
        final rowAction = action == SectionResizeAction.addRow ||
            action == SectionResizeAction.removeRow;
        final control = SizedBox.square(
            dimension: diameter,
            child: Semantics(
                button: true,
                label: switch (action) {
                  SectionResizeAction.addRow => 'Add row',
                  SectionResizeAction.removeRow => 'Remove last row',
                  SectionResizeAction.doubleContents =>
                    'Double section contents',
                  SectionResizeAction.halveContents => 'Halve section length',
                },
                child: FilledButton(
                  key: key,
                  style: FilledButton.styleFrom(
                    padding: EdgeInsets.zero,
                    fixedSize: Size.square(diameter),
                    visualDensity: VisualDensity.standard,
                    shape: colors.isScore
                        ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(4))
                        : const CircleBorder(),
                    side:
                        BorderSide(color: AppColors.of(context).sequencerBorder, width: 1),
                    backgroundColor: colors.isScore ? colors.scoreFooter : rowAction
                        ? AppColors.of(context).sequencerSurfaceRaised
                        : AppColors.of(context).sequencerAccent,
                    foregroundColor: colors.isScore ? colors.scoreFooterText : rowAction
                        ? AppColors.of(context).sequencerText
                        : AppColors.of(context).sequencerPageBackground,
                    disabledBackgroundColor: AppColors.of(context).sequencerSurfacePressed,
                    disabledForegroundColor:
                        AppColors.of(context).sequencerLightText.withValues(alpha: .4),
                    elevation: 1,
                    shadowColor: AppColors.of(context).sequencerShadow,
                  ),
                  onPressed: enabled &&
                          !_editorLocked &&
                          !TableState.resizeBusyNotifier.value
                      ? () {
                          if (appState.canInteractWithTutorialTarget(
                              TutorialInteractionTarget.sampleGrid)) {
                            if (!rowAction || !_rowHoldFired) {
                              _resizeSection(tableState, action);
                            }
                          }
                        }
                      : null,
                  child: Center(
                      child: rowAction && !colors.isScore
                          ? Icon(
                              action == SectionResizeAction.addRow
                                  ? Icons.add
                                  : Icons.remove,
                              size: 26)
                          : Padding(
                              padding: const EdgeInsets.all(6),
                              child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(label,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                          fontSize: 19,
                                          fontWeight: FontWeight.w700,
                                          height: 1),
                                      textHeightBehavior:
                                          const TextHeightBehavior(
                                              applyHeightToFirstAscent: false,
                                              applyHeightToLastDescent:
                                                  false))))),
                )));
        return rowAction
            ? Listener(
                onPointerDown: enabled
                    ? (event) =>
                        _startRowHold(event, tableState, action, appState)
                    : null,
                child: control,
              )
            : control;
      }

      if (colors.isScore) {
        return Container(
          height: 36,
          color: colors.scoreFooter,
          padding: EdgeInsets.only(
            left: colors.scoreGutterWidth + colors.scoreGridSidePadding,
            right: colors.scoreGridSidePadding,
          ),
          child: Row(
            spacing: _usesPewter ? _pewterColumnGap : colors.scoreColumnGap,
            children: [
              Expanded(child: button('−', SectionResizeAction.removeRow, steps > 4,
                  key: tutorial && appState.showSectionTwoStepsDecreasePointer
                      ? appState.sectionStepsDecreaseTutorialKey : null)),
              Expanded(child: button('+', SectionResizeAction.addRow, total < tableState.maxSteps,
                  key: tutorial && appState.showSectionTwoStepsIncreasePointer
                      ? appState.sectionStepsIncreaseTutorialKey : null)),
              Expanded(child: button('/2', SectionResizeAction.halveContents, (steps + 1) ~/ 2 >= 4)),
              Expanded(child: button('2×', SectionResizeAction.doubleContents, total + steps <= tableState.maxSteps)),
            ],
          ),
        );
      }
      return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Center(
              child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 40,
                  runSpacing: 16,
                  children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  button('−', SectionResizeAction.removeRow, steps > 4,
                      key: tutorial &&
                              appState.showSectionTwoStepsDecreasePointer
                          ? appState.sectionStepsDecreaseTutorialKey
                          : null),
                  const SizedBox(width: 16),
                  button('+', SectionResizeAction.addRow,
                      total < tableState.maxSteps,
                      key: tutorial &&
                              appState.showSectionTwoStepsIncreasePointer
                          ? appState.sectionStepsIncreaseTutorialKey
                          : null),
                ]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  button('/2', SectionResizeAction.halveContents,
                      (steps + 1) ~/ 2 >= 4),
                  const SizedBox(width: 16),
                  button('2×', SectionResizeAction.doubleContents,
                      total + steps <= tableState.maxSteps),
                ]),
              ])));
    });
  }
}

class _CellRangeOutlinePainter extends CustomPainter {
  const _CellRangeOutlinePainter({
    required this.selectedCells,
    required this.pewter,
    required this.metrics,
    required this.cols,
    required this.rows,
    required this.scrollOffset,
  });

  final Set<int> selectedCells;
  final bool pewter;
  final _SoundGridRowLayoutMetrics metrics;
  final int cols;
  final int rows;
  final double scrollOffset;

  @override
  void paint(Canvas canvas, Size size) {
    if (cols == 0 || metrics.rowBlock <= 0 || metrics.actualCellWidth <= 0) {
      return;
    }
    if (pewter) {
      _paintPewterRange(canvas);
      return;
    }
    final border = selectionOutlineBorder();
    final strong = Path();
    final light = Path();
    // Share coordinates at the middle of each gutter and draw only exposed
    // edges so a range stays continuous across both row and column spacing.
    final gridLeft = metrics.firstCellLeft;
    final gridRight =
        gridLeft + cols * metrics.cellBlock - metrics.actualCellSpacing;
    final firstBoundary = gridLeft - metrics.actualCellSpacing / 2;
    final firstRow = math.max(0, (scrollOffset / metrics.rowBlock).floor() - 1);
    final endRow = math.min(
      rows,
      ((scrollOffset + size.height) / metrics.rowBlock).ceil() + 1,
    );
    for (var row = firstRow; row < endRow; row++) {
      final top = row * metrics.rowBlock - scrollOffset;
      final bottom = (row + 1) * metrics.rowBlock - scrollOffset;
      for (var col = 0; col < cols; col++) {
        final index = row * cols + col;
        if (!selectedCells.contains(index)) continue;
        final left =
            math.max(gridLeft, firstBoundary + col * metrics.cellBlock);
        final right =
            math.min(gridRight, firstBoundary + (col + 1) * metrics.cellBlock);
        if (col == 0 || !selectedCells.contains(index - 1)) {
          strong.moveTo(left, top);
          strong.lineTo(left, bottom);
        }
        if (row + 1 == rows || !selectedCells.contains(index + cols)) {
          strong.moveTo(left, bottom);
          strong.lineTo(right, bottom);
        }
        if (row == 0 || !selectedCells.contains(index - cols)) {
          light.moveTo(left, top);
          light.lineTo(right, top);
        }
        if (col + 1 == cols || !selectedCells.contains(index + 1)) {
          light.moveTo(right, top);
          light.lineTo(right, bottom);
        }
      }
    }
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square;
    paint
      ..color = border.top.color
      ..strokeWidth = border.top.width;
    canvas.drawPath(light, paint);
    paint
      ..color = border.left.color
      ..strokeWidth = border.left.width;
    canvas.drawPath(strong, paint);
  }

  void _paintPewterRange(Canvas canvas) {
    var firstRow = rows;
    var lastRow = -1;
    var firstCol = cols;
    var lastCol = -1;
    for (final index in selectedCells) {
      final row = index ~/ cols;
      if (row < 0 || row >= rows) continue;
      final col = index % cols;
      firstRow = math.min(firstRow, row);
      lastRow = math.max(lastRow, row);
      firstCol = math.min(firstCol, col);
      lastCol = math.max(lastCol, col);
    }
    if (lastRow < firstRow) return;
    final left = metrics.firstCellLeft + firstCol * metrics.cellBlock;
    final top = firstRow * metrics.rowBlock + metrics.actualRowSpacing / 2 -
        scrollOffset;
    final width = (lastCol - firstCol) * metrics.cellBlock +
        metrics.actualCellWidth;
    final height = (lastRow - firstRow) * metrics.rowBlock +
        metrics.actualRowHeight;
    final rect = Rect.fromLTWH(left, top, width, height);
    paintPewterSelectionEdges(canvas,
        RRect.fromRectAndRadius(rect.inflate(2), const Radius.circular(4)),
        range: true);
    final paint = Paint()..color = const Color(0x2EA8A8A2);
    canvas.save();
    canvas.clipRect(rect);
    for (final index in selectedCells) {
      final row = index ~/ cols;
      final col = index % cols;
      final cellLeft = metrics.firstCellLeft + col * metrics.cellBlock;
      final cellTop = row * metrics.rowBlock + metrics.actualRowSpacing / 2 -
          scrollOffset;
      if (col < lastCol && selectedCells.contains(index + 1)) {
        canvas.drawRect(Rect.fromLTWH(
          cellLeft + metrics.actualCellWidth + metrics.actualCellSpacing / 2 - .5,
          cellTop - metrics.actualRowSpacing / 2, 1, metrics.rowBlock,
        ), paint);
      }
      if (row < lastRow && selectedCells.contains(index + cols)) {
        canvas.drawRect(Rect.fromLTWH(
          cellLeft - metrics.actualCellSpacing / 2,
          cellTop + metrics.actualRowHeight + metrics.actualRowSpacing / 2 - .5,
          metrics.cellBlock, 1,
        ), paint);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CellRangeOutlinePainter oldDelegate) =>
      pewter != oldDelegate.pewter ||
      !setEquals(selectedCells, oldDelegate.selectedCells) ||
      metrics != oldDelegate.metrics ||
      cols != oldDelegate.cols ||
      rows != oldDelegate.rows ||
      scrollOffset != oldDelegate.scrollOffset;
}

Border _transparentSelectionBorder(Border border) => Border(
      left: border.left.copyWith(color: Colors.transparent),
      top: border.top.copyWith(color: Colors.transparent),
      right: border.right.copyWith(color: Colors.transparent),
      bottom: border.bottom.copyWith(color: Colors.transparent),
    );

BoxDecoration _layerTabSelectionOutline() =>
    BoxDecoration(border: selectionOutlineBorder());

class _LayerTabLabel extends StatefulWidget {
  final String label;
  final bool isActive;
  final bool isSelected;
  final bool showLevel;
  final bool isMuted;
  final bool isSoloed;

  const _LayerTabLabel({
    super.key,
    required this.label,
    required this.isActive,
    required this.isSelected,
    required this.showLevel,
    this.isMuted = false,
    this.isSoloed = false,
  });

  @override
  State<_LayerTabLabel> createState() => _LayerTabLabelState();
}

class _LayerTabLabelState extends State<_LayerTabLabel>
    with SingleTickerProviderStateMixin {
  /// Nullable so [dispose] is safe if unmount happens before [initState] finishes
  /// (e.g. hot reload / frame churn).
  AnimationController? _controller;
  double _currentLevel = 0.0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 80),
      vsync: this,
    );
    if (widget.showLevel) {
      _startPolling();
    }
  }

  @override
  void didUpdateWidget(covariant _LayerTabLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showLevel && !oldWidget.showLevel) {
      _startPolling();
    } else if (!widget.showLevel && oldWidget.showLevel) {
      _controller?.stop();
      setState(() {
        _currentLevel = 0.0;
      });
    }
  }

  void _startPolling() {
    final c = _controller;
    if (c == null) return;
    c.repeat();
    c.addListener(_pollLevel);
  }

  void _pollLevel() {
    if (!widget.showLevel) return;
    final micState = context.read<MicrophoneState>();
    final level = micState.getAudioLevel();
    setState(() {
      if (micState.isMicEnabled) {
        _currentLevel = level > 0.0 ? level.clamp(0.02, 1.0) : 0.02;
      } else {
        _currentLevel = 0.0;
      }
    });
  }

  @override
  void dispose() {
    final c = _controller;
    if (c != null) {
      c.removeListener(_pollLevel);
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool mutedVisual = widget.isMuted;
    final colors = AppColors.of(context);
    final label = Container(
      decoration: BoxDecoration(
        color: widget.isActive ? const Color(0xFF3A3B36) : const Color(0xFF222220),
        borderRadius: BorderRadius.circular(3),
        boxShadow: widget.isSelected
            ? const [
                BoxShadow(
                  color: Color(0x7A000000),
                  blurRadius: 8,
                  offset: Offset(0, 3),
                ),
              ]
            : null,
      ),
      child: Stack(
        children: [
          if (widget.showLevel && _currentLevel > 0.0)
            Positioned.fill(
              child: CustomPaint(
                painter: _TabLevelBarPainter(level: _currentLevel),
              ),
            ),
          if (mutedVisual)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.22),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.center,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    widget.label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.visible,
                    style: TextStyle(
                      fontFamily: colors.monoFamily,
                      color: widget.isActive
                          ? (widget.isSelected
                              ? const Color(0xFFF4F4F0)
                              : const Color(0xFFF0F0EC))
                          : const Color(0xFF7C7C77),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 1,
                    ),
                  ),
                  if (widget.isMuted) ...[
                    const SizedBox(width: 2),
                    Text(
                      'M',
                      maxLines: 1,
                      style: TextStyle(
                        color: AppColors.of(context).menuErrorColor,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                  if (widget.isSoloed) ...[
                    const SizedBox(width: 2),
                    Text(
                      'S',
                      maxLines: 1,
                      style: TextStyle(
                        color: const Color(0xFFF4D35E),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
    final face = widget.isSelected
        ? Transform.scale(
            key: const ValueKey('selected-pewter-tab'),
            scale: 1.035,
            transformHitTests: false,
            child: CustomPaint(
              foregroundPainter: const PewterSelectionPainter(radius: 3),
              child: label,
            ),
          )
        : label;
    return Semantics(
      selected: widget.isSelected,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
        child: face,
      ),
    );
  }
}

class _TabLevelBarPainter extends CustomPainter {
  final double level;
  _TabLevelBarPainter({required this.level});

  @override
  void paint(Canvas canvas, Size size) {
    final levelWidth = size.width * level.clamp(0.0, 1.0);
    final paint = Paint()
      ..color = (level > 0.8
              ? Colors.red
              : (level > 0.5 ? Colors.orange : Colors.green))
          .withOpacity(0.25)
      ..style = PaintingStyle.fill;
    final rect = Rect.fromLTWH(0, 0, levelWidth, size.height);
    canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(2)), paint);
  }

  @override
  bool shouldRepaint(covariant _TabLevelBarPainter oldDelegate) =>
      oldDelegate.level != level;
}

/// Pulsing scale + accent border for grid cell drag feedback and placeholder.
class _DragPulseShell extends StatefulWidget {
  final Widget child;

  const _DragPulseShell({required this.child});

  @override
  State<_DragPulseShell> createState() => _DragPulseShellState();
}

class _DragPulseShellState extends State<_DragPulseShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _pulse;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    )..repeat(reverse: true);
    _pulse = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, child) {
        final t = _pulse.value;
        final scale = 1.0 + 0.08 * t;
        return Transform.scale(
          scale: scale,
          alignment: Alignment.center,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(
                color: AppColors.of(context).sequencerAccent.withOpacity(0.45 + 0.45 * t),
                width: 1.5 + t,
              ),
              boxShadow: [
                BoxShadow(
                  color: AppColors.of(context).sequencerAccent.withOpacity(0.12 + 0.2 * t),
                  blurRadius: 6 + 8 * t,
                  spreadRadius: 0.5 * t,
                ),
              ],
            ),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

class _TutorialBlinkCell extends StatefulWidget {
  final Widget child;

  const _TutorialBlinkCell({required this.child});

  @override
  State<_TutorialBlinkCell> createState() => _TutorialBlinkCellState();
}

class _TutorialBlinkCellState extends State<_TutorialBlinkCell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _pulse;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _pulse = Tween<double>(begin: 0.25, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, child) {
        final borderOpacity = 0.35 + (0.65 * _pulse.value);
        final glowOpacity = 0.18 + (0.30 * _pulse.value);
        return Stack(
          fit: StackFit.expand,
          children: [
            child!,
            IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.of(context).tutorialPulseColor.withOpacity(
                    0.06 + (0.10 * _pulse.value),
                  ),
                  border: Border.all(
                    color:
                        AppColors.of(context).tutorialPulseColor.withOpacity(borderOpacity),
                    width: 2.0,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color:
                          AppColors.of(context).tutorialPulseColor.withOpacity(glowOpacity),
                      blurRadius: 10 + (6 * _pulse.value),
                      spreadRadius: 0.5 + (1.0 * _pulse.value),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
      child: widget.child,
    );
  }
}

// Full-screen sample browser dialog, styled like the takes menu
class _RecLayerRecordButton extends StatefulWidget {
  final int layer;
  const _RecLayerRecordButton({required this.layer});

  @override
  State<_RecLayerRecordButton> createState() => _RecLayerRecordButtonState();
}

class _RecLayerRecordButtonState extends State<_RecLayerRecordButton>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  // Drag-up tracking
  double _dragDy = 0.0;
  bool _dragTriggered = false;
  static const double _dragThreshold = 40.0;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      duration: const Duration(milliseconds: 900),
      vsync: this,
    )..repeat(reverse: true);
    _pulseAnimation = Tween<double>(begin: 0.5, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  Future<void> _startRecording(BuildContext context) async {
    final recordingState = context.read<RecordingState>();
    final micState = context.read<MicrophoneState>();
    final playbackState = context.read<PlaybackState>();
    if (context.read<MicRecordingState?>()?.releasePreparedGraph() == false) {
      return;
    }

    // Stop output while recording (no feedback like a messenger app)
    if (playbackState.isPlaying) {
      playbackState.stop();
    }

    final micReady = micState.isMicEnabled && micState.checkMicActive();
    if (!micReady) {
      final success = await micState.enableMicrophone();
      if (!success) {
        if (context.mounted && micState.errorMessage != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(micState.errorMessage!),
              duration: const Duration(seconds: 3),
              backgroundColor: Colors.red.shade700,
            ),
          );
        }
        return;
      }
    }
    await recordingState.startRecording(layer: widget.layer);
  }

  Future<void> _handleTap(BuildContext context) async {
    final recordingState = context.read<RecordingState>();
    if (recordingState.isRecording) {
      await recordingState.stopRecording();
    } else {
      await _startRecording(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final recordingState = context.watch<RecordingState>();
    final isRecording = recordingState.isRecording;

    return GestureDetector(
      onTap: () => _handleTap(context),
      onVerticalDragStart: (_) {
        setState(() {
          _dragDy = 0.0;
          _dragTriggered = false;
        });
      },
      onVerticalDragUpdate: (details) {
        if (isRecording) return;
        setState(() {
          _dragDy =
              (_dragDy + details.delta.dy).clamp(-_dragThreshold * 1.5, 0.0);
        });
        if (!_dragTriggered && _dragDy <= -_dragThreshold) {
          setState(() => _dragTriggered = true);
          _startRecording(context);
        }
      },
      onVerticalDragEnd: (_) {
        setState(() {
          _dragDy = 0.0;
          _dragTriggered = false;
        });
      },
      child: AnimatedBuilder(
        animation: _pulseAnimation,
        builder: (context, child) {
          final pulseOpacity = isRecording ? _pulseAnimation.value : 1.0;
          final dragProgress = (-_dragDy / _dragThreshold).clamp(0.0, 1.0);

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // ── Static drag indicator (never moves) ──
              if (!isRecording)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: SizedBox(
                    width: 20,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Chevron arrow
                        Icon(
                          Icons.keyboard_arrow_up,
                          size: 13,
                          color: AppColors.of(context).sequencerLightText,
                        ),
                        // Track area: thumb travels upward
                        SizedBox(
                          width: 20,
                          height: 32,
                          child: Stack(
                            alignment: Alignment.bottomCenter,
                            children: [
                              // Track line — centered
                              Center(
                                child: Container(
                                  width: 2,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    color: AppColors.of(context).sequencerLightText,
                                    borderRadius: BorderRadius.circular(1),
                                  ),
                                ),
                              ),
                              // Thumb — slides upward as you drag
                              Positioned(
                                bottom: (dragProgress * 22).floorToDouble(),
                                child: Container(
                                  width: 3,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: AppColors.of(context).sequencerLightText,
                                    borderRadius: BorderRadius.circular(1.5),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // ── Round button — moves upward on drag ──
              Opacity(
                opacity: pulseOpacity,
                child: Transform.translate(
                  offset: Offset(0, _dragDy),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isRecording
                          ? AppColors.of(context).sequencerPrimaryButton
                          : AppColors.of(context).sequencerSurfaceBase,
                      border: Border.all(
                        color: isRecording
                            ? AppColors.of(context).sequencerPrimaryButton
                            : AppColors.of(context).sequencerBorder,
                        width: 0.5,
                      ),
                    ),
                    child: Center(
                      child: isRecording
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: const BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(
                                  Icons.stop,
                                  size: 16,
                                  color: Colors.white,
                                ),
                              ],
                            )
                          : Icon(
                              Icons.mic,
                              size: 22,
                              color: AppColors.of(context).sequencerLightText,
                            ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
