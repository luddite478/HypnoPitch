import 'dart:math' as math;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../utils/app_colors.dart';
import 'package:provider/provider.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/sample_bank.dart';
import '../../../state/sequencer/sample_browser.dart';
import '../../../state/sequencer/edit.dart';
import '../../../state/sequencer/playback.dart';
import '../../../state/sequencer/mic_recording.dart';
import '../../../state/sequencer/mic_take.dart';
import '../../../state/app_state.dart';
import '../../../ffi/table_bindings.dart' show CellData;
// musical notes handled elsewhere if needed
import 'generic_slider.dart';
import 'bus_drive_control.dart';
import 'delay_control.dart';
import '../../../state/sequencer/delay_settings.dart';
import '../../../state/sequencer/bus_drive.dart';
import '../../../state/sequencer/slider_overlay.dart';
import 'wheel_select_widget.dart';
import 'sample_selection_widget.dart';
import 'microphone_sample_settings_overlay.dart';
import 'microphone_recording_status.dart';
import '../../tutorial_pulse_widget.dart';

// Pitch conversion utilities
class PitchConversion {
  /// Convert UI slider value (0.0-1.0) to pitch ratio (0.03125-32.0)
  /// UI: 0.0 = -12 semitones, 0.5 = 0 semitones, 1.0 = +12 semitones
  static double uiValueToPitchRatio(double uiValue) {
    if (uiValue < 0.0 || uiValue > 1.0)
      return 1.0; // Fallback to original pitch

    // Convert: UI 0.0→-12 semitones, 0.5→0 semitones, 1.0→+12 semitones
    final semitones = uiValue * 24.0 - 12.0;
    return math.pow(2.0, semitones / 12.0).toDouble();
  }

  /// Convert pitch ratio (0.03125-32.0) to UI slider value (0.0-1.0)
  static double pitchRatioToUiValue(double ratio) {
    if (ratio <= 0.0) return 0.5; // Fallback to center

    // Convert: ratio → semitones → UI value
    final semitones = 12.0 * (math.log(ratio) / math.ln2);
    return (semitones + 12.0) / 24.0;
  }

  /// Convert pitch ratio to semitones (-12 to +12)
  static int pitchRatioToSemitones(double ratio) {
    if (ratio <= 0.0) return 0;
    final semitones = 12.0 * (math.log(ratio) / math.ln2);
    return semitones.round().clamp(-12, 12);
  }

  /// Convert semitones (-12 to +12) to pitch ratio
  static double semitonesToPitchRatio(int semitones) {
    return math.pow(2.0, semitones / 12.0).toDouble();
  }
}

enum SettingsType { cell, sample, master }

class SoundSettingsWidget extends StatefulWidget {
  final SettingsType type;
  final String title;
  final List<String> headerButtons;
  final VoidCallback closeAction;
  final String noDataMessage;
  final IconData noDataIcon;
  final bool showDeleteButton;
  final bool showCloseButton;

  const SoundSettingsWidget({
    super.key,
    required this.type,
    required this.title,
    required this.headerButtons,
    required this.closeAction,
    required this.noDataMessage,
    required this.noDataIcon,
    this.showDeleteButton = false,
    this.showCloseButton = true,
  });

  // Factory constructors for common use cases
  factory SoundSettingsWidget.forCell() {
    return const SoundSettingsWidget(
      type: SettingsType.cell,
      title: 'Cell Settings',
      headerButtons: ['VOL', 'PITCH', 'PAN'],
      closeAction: _noop,
      noDataMessage: 'Tap a cell with a sample to configure',
      noDataIcon: Icons.grid_off,
      showCloseButton: false,
    );
  }

  factory SoundSettingsWidget.forSample() {
    return const SoundSettingsWidget(
      type: SettingsType.sample,
      title: 'Sample Settings',
      headerButtons: ['VOL', 'PITCH'],
      closeAction: _noop,
      noDataMessage: 'Select a sample to configure',
      noDataIcon: Icons.music_off,
      showCloseButton: false,
    );
  }

  factory SoundSettingsWidget.forMaster() {
    return const SoundSettingsWidget(
      type: SettingsType.master,
      title: 'Master Settings',
      headerButtons: ['BPM', 'VOL', 'DIST', 'EQ', 'RVB', 'DLY'],
      closeAction: _noop,
      noDataMessage: 'Master controls not available',
      noDataIcon: Icons.settings,
      showDeleteButton: false,
      showCloseButton: false,
    );
  }

  static void _noop() {}

  @override
  State<SoundSettingsWidget> createState() => _SoundSettingsWidgetState();
}

class _SoundSettingsWidgetState extends State<SoundSettingsWidget> {
  String _selectedControl =
      'VOL'; // Default to VOL for cell/sample, will be set to first button for master

  // Simple variables for main layout areas (same as master settings template)
  double _headerButtonsHeight = 0.45; // 25% for header buttons area
  double _sliderTileHeightPercent = 0.50; // 60% for slider tile area
  double _spacingHeight = 0.02; // 2% for spacing between areas

  // Simple variables for slider components heights (within the slider tile)
  // Reserved for future layout tuning
  // Preview debounce (ms) for live sound during slider drag (single control point)
  static const int _previewDebounceMs = 40;

  ({List<({int step, int col})> cells, double ratio})? _pendingCellPitch;
  ({int slot, double ratio})? _pendingSamplePitch;
  // Processing timers to stop spinner heuristically
  Timer? _processingStopTimer; // fallback (kept in case polling misses)
  Timer? _processingPollTimer;

  /// Master EQ: 0 = Low, 1 = Mid, 2 = High (which band the wheel edits).
  int _masterEqBand = 0;

  // Debounce timers for volume
  Timer? _sampleVolumeDebounceTimer;
  Timer? _cellVolumeDebounceTimer;
  Timer? _cellPanDebounceTimer;
  // Live preview debounce (single timer for both sliders)
  Timer? _previewDebounceTimer;

  @override
  void initState() {
    super.initState();
    // Set default control based on type
    if (widget.type == SettingsType.master) {
      _selectedControl =
          widget.headerButtons.isNotEmpty ? widget.headerButtons.first : 'BPM';
    } else if (widget.type == SettingsType.cell &&
        context.read<MicRecordingState?>()?.microphoneMode == true) {
      _selectedControl = 'REC';
    } else {
      _selectedControl = 'VOL';
    }
  }

  @override
  void didUpdateWidget(covariant SoundSettingsWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.type != widget.type &&
        widget.type == SettingsType.cell &&
        context.read<MicRecordingState?>()?.microphoneMode == true) {
      _selectedControl = 'REC';
    }
  }

  // (removed legacy ratio-based polling)

  @override
  void dispose() {
    _processingStopTimer?.cancel();
    _processingPollTimer?.cancel();
    _sampleVolumeDebounceTimer?.cancel();
    _cellVolumeDebounceTimer?.cancel();
    _cellPanDebounceTimer?.cancel();
    _previewDebounceTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Optional: the microphone-to-cell engine is currently available on iOS.
    final mic = widget.type == SettingsType.cell
        ? context.watch<MicRecordingState?>()
        : null;
    if (widget.type == SettingsType.cell &&
        mic?.microphoneMode != true &&
        (_selectedControl == 'REC' || _selectedControl == 'MODE')) {
      _selectedControl = 'VOL';
    }
    return Consumer4<TableState, SampleBankState, EditState, PlaybackState>(
      builder: (context, tableState, sampleBankState, editState, playbackState,
          child) {
        return LayoutBuilder(
          builder: (context, constraints) {
            // Calculate responsive sizes based on available space - INHERIT from parent
            final panelHeight = constraints.maxHeight;

            // Padding & ratios
            final padding = panelHeight * 0.03;

            final innerHeight = panelHeight - padding * 2;
            final borderThickness = 1.0;
            final innerHeightAdj = innerHeight - borderThickness * 2;

            // Use the simple variables for layout calculations
            final headerHeight = innerHeightAdj * _headerButtonsHeight;
            // reserve: final spacingHeight = innerHeightAdj * _spacingHeight;
            final contentHeight = innerHeightAdj * _sliderTileHeightPercent;

            final labelFontSize = (headerHeight * 0.25).clamp(8.0, 11.0);

            // Get current data info
            final _HasDataAndIndex hdi = _resolveHasDataAndIndex(
                widget.type, tableState, sampleBankState, editState);
            final bool hasData = hdi.hasData;
            final int? currentIndex = hdi.index;
            final allSimilarCells = hdi.allSimilarCells;

            final colors = AppColors.of(context);
            return Container(
              padding: EdgeInsets.all(padding),
              decoration: BoxDecoration(
                color: colors.usesSoftPads ? colors.sequencerPageBackground : colors.sequencerSurfaceBase,
                borderRadius: colors.panelRadius(),
                border: colors.usesSoftPads ? null : Border.all(
                  color: colors.sequencerBorder,
                  width: 1,
                ),
                boxShadow: colors.usesSoftPads ? null : [
                  // Protruding effect
                  BoxShadow(
                    color: AppColors.of(context).sequencerShadow,
                    blurRadius: 3,
                    offset: const Offset(0, 2),
                  ),
                  BoxShadow(
                    color: AppColors.of(context).sequencerSurfaceRaised,
                    blurRadius: 1,
                    offset: const Offset(0, -1),
                  ),
                ],
              ),
              child: Column(
                children: [
                  // Header buttons area - controllable via _headerButtonsHeight
                  Expanded(
                    flex: (_headerButtonsHeight * 100).round(),
                    child: LayoutBuilder(
                      builder: (context, headerConstraints) {
                        return _buildScrollableHeader(
                            headerHeight,
                            labelFontSize,
                            headerConstraints.maxWidth,
                            tableState,
                            sampleBankState,
                            editState,
                            playbackState,
                            currentIndex,
                            allSimilarCells,
                            mic);
                      },
                    ),
                  ),

                  // Top spacer - controllable via _spacingHeight
                  Spacer(flex: (_spacingHeight * 100).round()),

                  // Slider tile area - controllable via _sliderTileHeightPercent
                  Expanded(
                    flex: (_sliderTileHeightPercent * 100).round(),
                    child: () {
                      if (widget.type == SettingsType.cell) {
                        if (mic != null &&
                            mic.microphoneMode &&
                            mic.selectedColumn != null &&
                            _selectedControl == 'MODE' &&
                            !mic.busy) {
                          return _buildMicrophoneModes(mic, playbackState);
                        }
                        if (mic != null &&
                            mic.microphoneMode &&
                            mic.selectedColumn != null &&
                            (_selectedControl == 'REC' ||
                                mic.busy ||
                                mic.phase == 8)) {
                          return _buildMicrophoneStatus(mic);
                        }
                        return (hasData && currentIndex != null)
                            ? _buildActiveControl(
                                tableState,
                                sampleBankState,
                                editState,
                                playbackState,
                                currentIndex,
                                contentHeight,
                                padding,
                                labelFontSize,
                                allSimilarCells)
                            : const SizedBox.shrink();
                      } else {
                        return (hasData && currentIndex != null)
                            ? _buildActiveControl(
                                tableState,
                                sampleBankState,
                                editState,
                                playbackState,
                                currentIndex,
                                contentHeight,
                                padding,
                                labelFontSize,
                                null)
                            : _buildNoDataMessage(contentHeight, labelFontSize);
                      }
                    }(),
                  ),

                  // Bottom spacer - controllable via _spacingHeight
                  Spacer(flex: (_spacingHeight * 100).round()),

                  // Remaining space (auto-adjusts based on other areas)
                  Spacer(
                      flex: ((1.0 -
                                  _headerButtonsHeight -
                                  _spacingHeight -
                                  _sliderTileHeightPercent -
                                  _spacingHeight) *
                              100)
                          .round()
                          .clamp(0, 100)),
                ],
              ),
            );
          },
        );
      },
    );
  }

  String _getContextLabel(TableState tableState,
      SampleBankState sampleBankState, EditState editState, int? currentIndex) {
    switch (widget.type) {
      case SettingsType.cell:
        if (currentIndex != null) {
          final visibleCols = tableState.getVisibleCols().length;
          final row = currentIndex ~/ visibleCols;
          final col = currentIndex % visibleCols;
          final rowDisplay = row + 1;
          final colDisplay = col + 1;
          return 'Cell $rowDisplay:$colDisplay';
        }
        return 'Cell';
      case SettingsType.sample:
        if (currentIndex != null) {
          return 'Sample slot ${currentIndex + 1}';
        }
        return 'Sample';
      case SettingsType.master:
        return 'Master';
    }
  }

  /// Same effective pitch/volume/pan semantics as the cell controls live preview.
  void _triggerCellLabelPreview({
    required CellData cell,
    required SampleBankState sampleBank,
    required int step,
    required int colAbs,
    required PlaybackState playback,
  }) {
    if (!cell.isNotEmpty || cell.sampleSlot < 0) return;

    double defaultVol = 1.0;
    if (cell.sampleSlot >= 0) {
      final sd = sampleBank.getSampleData(cell.sampleSlot);
      defaultVol = (sd.volume >= 0.0 && sd.volume <= 1.0) ? sd.volume : 1.0;
    }
    final double vol = (cell.volume < 0.0) ? defaultVol : cell.volume;
    if (vol <= 0.0) {
      playback.stopPreview();
      return;
    }

    double defaultPitch = 1.0;
    if (cell.sampleSlot >= 0) {
      final sd = sampleBank.getSampleData(cell.sampleSlot);
      defaultPitch = (sd.pitch > 0.0) ? sd.pitch : 1.0;
    }
    final effPitch = (cell.pitch < 0.0) ? defaultPitch : cell.pitch;
    final effPan = (cell.pan < 0.0) ? 0.5 : cell.pan.clamp(0.0, 1.0);

    playback.stopPreview();
    playback.previewCell(
      step: step,
      colAbs: colAbs,
      pitchRatio: effPitch,
      volume01: vol,
      pan01: effPan,
    );
  }

  /// Groups selected cells by empty vs sample slot; empty first, then ascending slot.
  static List<({int? sampleSlot, int count})> _aggregateSelectedCellsBySample(
      TableState tableState, List<({int step, int col})> cells) {
    final counts = <int?, int>{};
    for (final c in cells) {
      final ptr = tableState.getCellPointer(c.step, c.col);
      if (ptr.address == 0) continue;
      final cd = CellData.fromPointer(ptr);
      final int? slot =
          (cd.isNotEmpty && cd.sampleSlot >= 0) ? cd.sampleSlot : null;
      counts[slot] = (counts[slot] ?? 0) + 1;
    }
    final keys = counts.keys.toList()
      ..sort((a, b) {
        if (a == null && b != null) return -1;
        if (a != null && b == null) return 1;
        if (a == null && b == null) return 0;
        return a!.compareTo(b!);
      });
    return [for (final k in keys) (sampleSlot: k, count: counts[k]!)];
  }

  Widget _buildContextLabelTile(
      double headerHeight,
      double labelFontSize,
      double availableWidth,
      TableState tableState,
      SampleBankState sampleBankState,
      EditState editState,
      PlaybackState playbackState,
      int? currentIndex,
      _AllSimilarCells? allSimilarCells) {
    // Cap width with floor (buffer vs float error); min keeps tiny layouts usable.
    final contextLabelMaxWidth = math.max(
      36.0,
      (availableWidth * 0.179).floorToDouble(),
    );
    final tileHeight = headerHeight * 0.7;

    if (widget.type == SettingsType.cell && currentIndex != null) {
      if (allSimilarCells != null && allSimilarCells.sampleSlot == null) {
        final groups =
            _aggregateSelectedCellsBySample(tableState, allSimilarCells.cells);
        final squareSize = (tileHeight * 0.4).clamp(5.0, 12.0);
        final chipStyle = TextStyle(
          color: AppColors.of(context).sequencerLightText,
          fontSize: labelFontSize,
          fontWeight: FontWeight.w600,
        );
        // Intrinsic width grows with more sample groups; the parent
        // [_buildScrollableHeader] horizontal [SingleChildScrollView] scrolls
        // the full header row so this never overflows (see flutter_overflow guide).
        return Container(
          height: tileHeight,
          padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 3.0),
          decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
            color: AppColors.of(context).sequencerSurfaceBase,
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: AppColors.of(context).sequencerBorder, width: 1),
          ),
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (final e in groups.asMap().entries) ...[
                if (e.key > 0) const SizedBox(width: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: squareSize,
                      height: squareSize,
                      decoration: BoxDecoration(
                        color: e.value.sampleSlot == null
                            ? AppColors.of(context).sequencerCellEmpty
                            : (e.value.sampleSlot! <
                                    sampleBankState.uiBankColors.length
                                ? sampleBankState
                                    .uiBankColors[e.value.sampleSlot!]
                                : AppColors.of(context).sequencerAccent),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 3),
                    Text('${e.value.count}', style: chipStyle),
                  ],
                ),
              ],
            ],
          ),
        );
      }

      Color? sampleColor;
      final visibleCols = tableState.getVisibleCols().length;
      final row = currentIndex ~/ visibleCols;
      final col = currentIndex % visibleCols;
      final sectionStart =
          tableState.getSectionStartStep(tableState.uiSelectedSection);
      final layerStart =
          tableState.getLayerStartCol(tableState.uiSelectedLayer);
      final step = sectionStart + row;
      final colAbs = layerStart + col;
      final cellPtr = tableState.getCellPointer(step, colAbs);
      final cellData = CellData.fromPointer(cellPtr);

      if (cellData.isNotEmpty && cellData.sampleSlot >= 0) {
        final slot = cellData.sampleSlot;
        if (slot < sampleBankState.uiBankColors.length) {
          sampleColor = sampleBankState.uiBankColors[slot];
        }
      }
      final String labelText = '${row + 1}-${col + 1}';

      final squareSize = (tileHeight * 0.4).clamp(5.0, 12.0);

      final Widget labelTile = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: contextLabelMaxWidth),
        child: Container(
          height: tileHeight,
          padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 3.0),
          decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
            color: AppColors.of(context).sequencerSurfaceBase,
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: AppColors.of(context).sequencerBorder, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.max,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (sampleColor != null) ...[
                Container(
                  width: squareSize,
                  height: squareSize,
                  decoration: BoxDecoration(
                    color: sampleColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 3),
              ],
              Expanded(
                child: Text(
                  labelText,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: TextStyle(
                    color: AppColors.of(context).sequencerLightText,
                    fontSize: labelFontSize,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      final bool canPreview = cellData.isNotEmpty &&
          cellData.sampleSlot >= 0 &&
          context.read<MicRecordingState?>()?.busy != true;
      if (canPreview) {
        return Semantics(
          button: true,
          label: 'Play cell sound',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _triggerCellLabelPreview(
              cell: cellData,
              sampleBank: sampleBankState,
              step: step,
              colAbs: colAbs,
              playback: playbackState,
            ),
            child: labelTile,
          ),
        );
      }

      return labelTile;
    }

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: contextLabelMaxWidth),
      child: Container(
        height: tileHeight,
        padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
        decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
          color: AppColors.of(context).sequencerSurfaceBase,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: AppColors.of(context).sequencerBorder, width: 1),
        ),
        alignment: Alignment.center,
        child: Text(
          _getContextLabel(
              tableState, sampleBankState, editState, currentIndex),
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          maxLines: 1,
          style: TextStyle(
            color: AppColors.of(context).sequencerLightText,
            fontSize: labelFontSize,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildScrollableHeader(
      double headerHeight,
      double labelFontSize,
      double availableWidth,
      TableState tableState,
      SampleBankState sampleBankState,
      EditState editState,
      PlaybackState playbackState,
      int? currentIndex,
      _AllSimilarCells? allSimilarCells,
      MicRecordingState? mic) {
    final colors = AppColors.of(context);
    final appState = context.watch<AppState>();
    final cellInfo = _resolveCellSelectionInfo(tableState, currentIndex);
    final canUseMic = mic != null &&
        (mic.microphoneMode
            ? mic.selectedColumn != null
            : cellInfo != null &&
                (editState.selectedCells.length == 1 ||
                    editState.micLaneSelection != null ||
                    editState.getSelectedBatchForSettings()?.cells.length ==
                        1));
    final micMode = canUseMic && mic.microphoneMode;
    final headerButtons = micMode
        ? const ['MODE', 'VOL', 'SETTINGS', 'PITCH', 'PAN']
        : widget.headerButtons;
    return Align(
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Context label tile showing which menu is opened
            Padding(
              padding: const EdgeInsets.only(right: 8.0),
              child: _buildContextLabelTile(
                  headerHeight,
                  labelFontSize,
                  availableWidth,
                  tableState,
                  sampleBankState,
                  editState,
                  playbackState,
                  currentIndex,
                  allSimilarCells),
            ),
            if (widget.type == SettingsType.cell &&
                (cellInfo != null || allSimilarCells != null))
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: (availableWidth * 0.02).clamp(4.0, 10.0),
                    vertical: math.min(6.0, headerHeight * 0.1),
                  ),
                  decoration: BoxDecoration(
                    color: colors.usesSoftPads ? colors.sequencerPageBackground : colors.sequencerControlGroup,
                    borderRadius: colors.padRadius(6),
                    border: colors.usesSoftPads
                        ? Border.all(color: colors.sequencerBorder.withValues(alpha: .55))
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: micMode
                            ? 64
                            : math.min(
                                132.0, math.max(88.0, availableWidth * 0.34)),
                        child: micMode
                            ? _buildSettingsButton(
                                'SAMPLE',
                                false,
                                headerHeight * 0.7,
                                labelFontSize,
                                false,
                                mic.busy
                                    ? null
                                    : () {
                                        mic.selectSampleMode();
                                        setState(
                                            () => _selectedControl = 'VOL');
                                      },
                                inactiveColor: AppColors.of(context).sequencerMajorControl,
                                inactiveTextColor:
                                    AppColors.of(context).sequencerMajorControlText,
                                inactiveBorderColor:
                                    AppColors.of(context).sequencerMajorControlBorder)
                            : _buildCellSampleSelectorButton(
                                headerHeight: headerHeight,
                                fontSize: labelFontSize,
                                sampleBankState: sampleBankState,
                                cellInfo: cellInfo,
                                allSimilarCells: allSimilarCells,
                              ),
                      ),
                      if (canUseMic) ...[
                        const SizedBox(width: 4),
                        SizedBox(
                          width: 52,
                          child: _buildSettingsButton(
                            'MIC',
                            micMode,
                            headerHeight * 0.7,
                            labelFontSize,
                            false,
                            mic.busy
                                ? null
                                : () {
                                    setState(() => _selectedControl = 'REC');
                                    if (!micMode) {
                                      unawaited(mic.selectMicrophoneMode());
                                    }
                                  },
                            activeColor: AppColors.of(context).sequencerActionIdle,
                            activeTextColor: AppColors.of(context).sequencerActionIdleText,
                            inactiveColor: AppColors.of(context).sequencerMajorControl,
                            inactiveTextColor:
                                AppColors.of(context).sequencerMajorControlText,
                            inactiveBorderColor:
                                AppColors.of(context).sequencerMajorControlBorder,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            if (canUseMic &&
                !(widget.type == SettingsType.cell &&
                    (cellInfo != null || allSimilarCells != null))) ...[
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: SizedBox(
                  width: 52,
                  child: _buildSettingsButton(
                    'MIC',
                    micMode,
                    headerHeight * 0.7,
                    labelFontSize,
                    false,
                    mic.busy
                        ? null
                        : () {
                            setState(() => _selectedControl = 'REC');
                            if (!micMode) {
                              unawaited(mic.selectMicrophoneMode());
                            }
                          },
                    activeColor: AppColors.of(context).sequencerActionIdle,
                    activeTextColor: AppColors.of(context).sequencerActionIdleText,
                    inactiveColor: AppColors.of(context).sequencerMajorControl,
                    inactiveTextColor: AppColors.of(context).sequencerMajorControlText,
                    inactiveBorderColor: AppColors.of(context).sequencerMajorControlBorder,
                  ),
                ),
              ),
            ],
            if (canUseMic) ...[
              if (micMode)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 52,
                    child: _buildSettingsButton(
                      'REC',
                      mic.armed || mic.recording,
                      headerHeight * 0.7,
                      labelFontSize,
                      false,
                      mic.busy && !mic.recording
                          ? null
                          : () {
                              setState(() => _selectedControl = 'REC');
                              mic.toggleArmed();
                            },
                      activeColor: mic.recording
                          ? AppColors.of(context).sequencerRecordActive
                          : AppColors.of(context).sequencerRecordArmed,
                    ),
                  ),
                ),
            ],
            // Header buttons from the configuration
            ...headerButtons.map((buttonName) {
              final shouldPulseButton = widget.type == SettingsType.cell &&
                  appState.activeTutorialStep ==
                      TutorialStep.sequencerCellParamsHint &&
                  ((buttonName == 'VOL' &&
                          appState.showCellParamsVolumePointer) ||
                      (buttonName == 'PITCH' &&
                          appState.showCellParamsKeyPointer));
              final tutorialButtonKey = widget.type == SettingsType.cell &&
                      appState.activeTutorialStep ==
                          TutorialStep.sequencerCellParamsHint
                  ? (buttonName == 'VOL'
                      ? appState.cellParamsVolumeButtonTutorialKey
                      : (buttonName == 'PITCH'
                          ? appState.cellParamsKeyButtonTutorialKey
                          : null))
                  : null;
              return Padding(
                padding: const EdgeInsets.only(
                    right: 8.0), // Spacing between buttons
                child: SizedBox(
                  key: tutorialButtonKey,
                  width: micMode && buttonName != 'SETTINGS' ? 64 : 80,
                  child: _buildSettingsButton(
                      widget.type == SettingsType.cell && buttonName == 'PITCH'
                          ? 'KEY' : buttonName,
                      _selectedControl == buttonName,
                      headerHeight * 0.7,
                      labelFontSize,
                      shouldPulseButton,
                      micMode && mic.busy
                          ? null
                          : () {
                              if (buttonName == 'SETTINGS' && mic != null) {
                                _showMicrophoneSettings(mic, playbackState);
                                return;
                              }
                              setState(() {
                                _selectedControl = buttonName;
                              });
                            }),
                ),
              );
            }).toList(),

            // Optional spacing before action buttons
            if (widget.showDeleteButton || widget.showCloseButton)
              const SizedBox(width: 16.0),

            // DEL button (if enabled)
            // Delete moved to Edit Buttons panel

            // Close button (if enabled)
            if (widget.showCloseButton)
              SizedBox(
                width: 60,
                child: GestureDetector(
                  onTap: () {
                    HapticFeedback.lightImpact();
                    widget.closeAction();
                  },
                  child: Container(
                    height: headerHeight * 0.7,
                    decoration: BoxDecoration(
                      color: AppColors.of(context).sequencerSurfacePressed,
                      borderRadius: BorderRadius.circular(2),
                      border: Border.all(
                        color: AppColors.of(context).sequencerBorder,
                        width: 0.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.of(context).sequencerShadow,
                          blurRadius: 1,
                          offset: const Offset(0, 0.5),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Icon(
                        Icons.close,
                        color: AppColors.of(context).sequencerLightText,
                        size: (headerHeight * 0.35).clamp(12.0, 18.0),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMicrophoneStatus(MicRecordingState mic) {
    return ListenableBuilder(
      listenable: Listenable.merge([mic.levelNotifier, mic.secondsNotifier]),
      builder: (context, _) {
        final message = mic.calibrating
            ? 'STAY QUIET · calibrating one loop · keep phone still'
            : mic.recording
                ? '${mic.model == 7 ? 'SING NOW · ' : ''}Recording ${mic.seconds.toStringAsFixed(1)}s · Stop to save'
                : (mic.message ?? 'Press REC to arm, then Play to record');
        return MicrophoneRecordingStatus(
          message: message,
          level: mic.level,
          recording: mic.recording,
          calibrating: mic.calibrating,
          processing: mic.phase >= 3 && mic.phase <= 6,
          processingProgress: mic.phase == 3 && mic.processingProgress > 0
              ? mic.processingProgress / 100
              : null,
        );
      },
    );
  }

  Widget _buildMicrophoneModes(MicRecordingState mic, PlaybackState playback) {
    final enabled = (!mic.busy || mic.recording) && !playback.songMode;
    final selected = playback.songMode ? 2 : mic.loopMode;
    const loopHint = 'Tap ↻ for Overwrite or Overdub';
    return LayoutBuilder(builder: (context, constraints) {
      final width =
          math.min(100.0, math.max(0.0, (constraints.maxWidth - 16) / 3));
      final showHint = playback.songMode && constraints.maxHeight >= 30;
      final height =
          math.min(32.0, constraints.maxHeight - (showHint ? 15 : 0));
      return Align(
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final mode in const {
                    2: 'Sub-tracks',
                    0: 'Overwrite',
                    1: 'Overdub'
                  }.entries) ...[
                    if (mode.key != 2) const SizedBox(width: 8),
                    SizedBox(
                        width: width,
                        child: Tooltip(
                          message: playback.songMode
                              ? 'Song records Sub-tracks. $loopHint.'
                              : 'New recordings use the selected mode.',
                          child: _buildSettingsButton(
                              mode.value,
                              selected == mode.key,
                              height,
                              12,
                              false,
                              enabled ? () => mic.setLoopMode(mode.key) : null,
                              fitLabel: true),
                        )),
                  ],
                ],
              ),
              if (showHint)
                SizedBox(
                  height: 15,
                  child: Text(
                    loopHint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: AppColors.of(context).sequencerLightText,
                    ),
                  ),
                ),
            ],
          ));
    });
  }

  void _showMicrophoneSettings(MicRecordingState mic, PlaybackState playback) {
    mic.refreshAudioRoutes();
    // Read the bundled profile once; progress polling only updates selection
    // and whether changing it is allowed.
    final availableModels = MicrophoneSampleSettingsOverlay.modelLabels.keys
        .where(mic.isModelAvailable)
        .toList();
    showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: mic),
          ChangeNotifierProvider.value(value: playback),
        ],
        child: Consumer2<MicRecordingState, PlaybackState>(
          builder: (_, mic, playback, __) => MicrophoneSampleSettingsOverlay(
            model: mic.model,
            routeError: mic.phase == 8 ? mic.message : null,
            availableModels: availableModels,
            canChangeModel: !mic.busy && !playback.isPlaying,
            onModelChanged: mic.setModel,
            wiredInput: mic.wiredInput,
            wiredOutput: mic.wiredOutput,
            wiredInputAvailable: mic.wiredInputAvailable,
            wiredOutputAvailable: mic.wiredOutputAvailable,
            canChangeRoute: mic.canChangeRoute,
            onInputChanged: (value) => mic.setAudioRoute(input: value),
            onOutputChanged: (value) => mic.setAudioRoute(output: value),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveControl(
      TableState tableState,
      SampleBankState sampleBankState,
      EditState editState,
      PlaybackState playbackState,
      int index,
      double height,
      double padding,
      double fontSize,
      _AllSimilarCells? allSimilarCells) {
    // Handle different control types based on current selection and settings type
    if (widget.type == SettingsType.master) {
      return _buildMasterControl(
          playbackState, _selectedControl, height, padding, fontSize);
    } else {
      // Cell and Sample controls
      switch (_selectedControl) {
        case 'VOL':
          return _buildVolumeControl(tableState, sampleBankState, editState,
              index, height, padding, fontSize, allSimilarCells);
        case 'PITCH':
          return _buildPitchControl(tableState, sampleBankState, editState,
              index, height, padding, fontSize, allSimilarCells);
        case 'PAN':
          return _buildPanControl(tableState, sampleBankState, editState, index,
              height, padding, fontSize, allSimilarCells);
        // case 'EQ':
        //   return _buildPlaceholderControl('EQ', 'Equalizer settings', height, padding, fontSize);
        // case 'RVB':
        //   return _buildPlaceholderControl('RVB', 'Reverb settings', height, padding, fontSize);
        // case 'DLY':
        //   return _buildPlaceholderControl('DLY', 'Delay settings', height, padding, fontSize);
        default:
          return _buildVolumeControl(tableState, sampleBankState, editState,
              index, height, padding, fontSize, allSimilarCells);
      }
    }
  }

  Widget _buildMasterControl(PlaybackState sequencer, String controlType,
      double height, double padding, double fontSize) {
    switch (controlType) {
      case 'DIST':
        return ValueListenableBuilder<BusDriveSettings>(
          valueListenable: sequencer.masterDriveNotifier,
          builder: (_, settings, __) => BusDriveControl(
            settings: settings,
            height: height,
            contextLabel: 'Master',
            onChanged: (value, commit) =>
                sequencer.setMasterDrive(value, undoRecord: commit),
          ),
        );
      case 'BPM':
        return _buildBPMControl(sequencer, height, padding, fontSize);
      case 'VOL':
        return _buildMasterVolumeControl(sequencer, height, padding, fontSize);
      case 'RVB':
        return _buildMasterReverbControl(sequencer, height, padding, fontSize);
      case 'EQ':
        return _buildMasterEqControl(sequencer, height, padding, fontSize);
      case 'DLY':
        return ValueListenableBuilder<DelaySettings>(
          valueListenable: sequencer.masterDelayNotifier,
          builder: (_, settings, __) => DelayControl(
            settings: settings,
            contextLabel: 'Master',
            onChanged: (value, commit) =>
                sequencer.setMasterDelay(value, undoRecord: commit),
          ),
        );
      // case 'COMP':
      //   return _buildPlaceholderControl('COMP', 'Compression settings', height, padding, fontSize);
      // case 'EQ':
      //   return _buildPlaceholderControl('EQ', 'Equalizer settings', height, padding, fontSize);
      // case 'RVB':
      //   return _buildPlaceholderControl('RVB', 'Reverb settings', height, padding, fontSize);
      // case 'DLY':
      //   return _buildPlaceholderControl('DLY', 'Delay settings', height, padding, fontSize);
      // case 'FILTER':
      //   return _buildPlaceholderControl('FILTER', 'Filter settings', height, padding, fontSize);
      // case 'DIST':
      //   return _buildPlaceholderControl('DIST', 'Distortion settings', height, padding, fontSize);
      default:
        return _buildBPMControl(sequencer, height, padding, fontSize);
    }
  }

  Widget _buildMasterVolumeControl(
      PlaybackState sequencer, double height, double padding, double fontSize) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: padding * 0.5,
        vertical: padding * 0.3,
      ),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: ValueListenableBuilder<double>(
        valueListenable: sequencer.masterVolumeNotifier,
        builder: (context, vol, _) => GenericSlider(
          value: vol,
          min: 0.0,
          max: 2.0,
          divisions: 200,
          type: SliderType.volume,
          onChanged: (value) => sequencer.setMasterVolume(value),
          height: height,
          sliderOverlay: context.read<SliderOverlayState>(),
          contextLabel: 'Master',
        ),
      ),
    );
  }

  Widget _buildMasterReverbControl(
      PlaybackState sequencer, double height, double padding, double fontSize) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: padding * 0.5,
        vertical: padding * 0.3,
      ),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: ValueListenableBuilder<double>(
        valueListenable: sequencer.masterReverbWetNotifier,
        builder: (context, wet, _) => GenericSlider(
          value: wet,
          min: 0.0,
          max: 1.0,
          divisions: 100,
          type: SliderType.reverb,
          onChanged: (value) => sequencer.setMasterReverbWet(value),
          height: height,
          sliderOverlay: context.read<SliderOverlayState>(),
          contextLabel: 'Master',
        ),
      ),
    );
  }

  ValueNotifier<int> _masterEqNotifierForBand(
      PlaybackState sequencer, int band) {
    switch (band) {
      case 0:
        return sequencer.masterEqLowDbNotifier;
      case 1:
        return sequencer.masterEqMidDbNotifier;
      case 2:
        return sequencer.masterEqHighDbNotifier;
      default:
        return sequencer.masterEqLowDbNotifier;
    }
  }

  String _formatMasterEqDbWheel(int v) {
    if (v == 0) return '0';
    return v > 0 ? '+$v' : '$v';
  }

  static const List<String> _kMasterEqBandLabels = ['LOW', 'MID', 'HIGH'];

  String _masterEqBandLabel(int band) => _kMasterEqBandLabels[band.clamp(0, 2)];

  void _cycleMasterEqBand(int delta) {
    setState(() {
      _masterEqBand = (_masterEqBand + delta + 3) % 3;
    });
    HapticFeedback.lightImpact();
  }

  /// Same visual pattern as section loop arrows.
  Widget _buildMasterEqArrowButton({
    required IconData icon,
    required VoidCallback onTap,
    required double size,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppColors.of(context).sequencerSurfaceRaised,
          borderRadius: BorderRadius.circular(4),
          boxShadow: [
            BoxShadow(
              color: AppColors.of(context).sequencerShadow,
              blurRadius: 2,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Center(
          child: Icon(
            icon,
            color: AppColors.of(context).sequencerAccent,
            size: size * 0.70,
          ),
        ),
      ),
    );
  }

  Widget _buildMasterEqControl(
      PlaybackState sequencer, double height, double padding, double fontSize) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: padding * 0.5,
        vertical: padding * 0.3,
      ),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxH = constraints.maxHeight;
          final buttonSize = (maxH * 0.72).clamp(22.0, 52.0);
          final labelBoxHeight = buttonSize;
          final spacing = (maxH * 0.12).clamp(2.0, 8.0);

          final gapBesideDivider = (padding * 0.35).clamp(4.0, 10.0);

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 2,
                child: Padding(
                  padding: EdgeInsets.only(right: gapBesideDivider),
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: padding * 0.1),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _buildMasterEqArrowButton(
                            icon: Icons.chevron_left,
                            size: buttonSize,
                            onTap: () => _cycleMasterEqBand(-1),
                          ),
                          SizedBox(width: spacing),
                          Expanded(
                            child: Align(
                              alignment: Alignment.center,
                              child: Container(
                                height: labelBoxHeight,
                                constraints: const BoxConstraints(minWidth: 0),
                                decoration: BoxDecoration(
                                  color: AppColors.of(context).sequencerSurfacePressed,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                alignment: Alignment.center,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4.0),
                                    child: Text(
                                      _masterEqBandLabel(_masterEqBand),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: AppColors.of(context).sequencerAccent,
                                        fontSize: labelBoxHeight * 0.42,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: spacing),
                          _buildMasterEqArrowButton(
                            icon: Icons.chevron_right,
                            size: buttonSize,
                            onTap: () => _cycleMasterEqBand(1),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // 40% band column / 60% wheel (flex 2:3) with a vertical rule.
              Container(
                width: 1,
                color: AppColors.of(context).sequencerBorder,
              ),
              Expanded(
                flex: 3,
                child: Padding(
                  padding: EdgeInsets.only(left: gapBesideDivider),
                  child: ClipRect(
                    clipBehavior: Clip.hardEdge,
                    child: ValueListenableBuilder<int>(
                      key: ValueKey<int>(_masterEqBand),
                      valueListenable:
                          _masterEqNotifierForBand(sequencer, _masterEqBand),
                      builder: (context, db, _) {
                        return WheelSelectWidget(
                          value: db,
                          minValue: PlaybackState.masterEqMinDb,
                          maxValue: PlaybackState.masterEqMaxDb,
                          valueFormatter: _formatMasterEqDbWheel,
                          onValueChanged: (v) =>
                              sequencer.setMasterEqBandDb(_masterEqBand, v),
                        );
                      },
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

  Widget _buildBPMControl(
      PlaybackState sequencer, double height, double padding, double fontSize) {
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: padding * 0.5, vertical: padding * 0.3),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: ValueListenableBuilder<int>(
        valueListenable: sequencer.bpmNotifier,
        builder: (context, bpm, child) {
          return Center(
            child: GenericSlider(
              value: bpm.toDouble(),
              min: 60,
              max: 300,
              divisions: 240,
              type: SliderType.bpm,
              onChanged: (value) => sequencer.setBpm(value.round()),
              height: height,
              sliderOverlay: context.read<SliderOverlayState>(),
            ),
          );
        },
      ),
    );
  }

  Widget _buildVolumeControl(
      TableState tableState,
      SampleBankState sampleBankState,
      EditState editState,
      int index,
      double height,
      double padding,
      double fontSize,
      _AllSimilarCells? allSimilarCells) {
    // Get info text based on type
    // reserved for future UI text
    // String leftInfo = '';
    // String centerInfo = '';

    if (widget.type == SettingsType.cell) {
      final selectedCell = _resolveSelectedCell(editState);
      if (selectedCell != null) {
        final visibleCols = tableState.getVisibleCols().length;
        final row = selectedCell ~/ visibleCols;
        final col = selectedCell % visibleCols;
        final sectionStart =
            tableState.getSectionStartStep(tableState.uiSelectedSection);
        final layerStart =
            tableState.getLayerStartCol(tableState.uiSelectedLayer);
        final step = sectionStart + row;
        final colAbs = layerStart + col;
        final cellPtr = tableState.getCellPointer(step, colAbs);
        final cellData = CellData.fromPointer(cellPtr);
        final int? cellSample =
            cellData.isNotEmpty ? cellData.sampleSlot : null;
        // leftInfo = 'L1-${row + 1}-${col + 1}-$sampleLetter';

        // Get sample name
        if (cellSample != null) {
          // final sampleName = sampleBankState.getSlotName(cellSample);
        }
      }
    } else {
      // Sample mode
      // leftInfo = String.fromCharCode(65 + index);
      // final sampleName = sampleBankState.getSlotName(index);
    }

    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: padding * 0.3, vertical: padding * 0.05),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2), // Sharp corners
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          // Protruding effect
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: Center(
        child: widget.type == SettingsType.sample
            ? ValueListenableBuilder<double>(
                valueListenable: sampleBankState.getSampleVolumeNotifier(index),
                builder: (context, vol, _) => GenericSlider(
                  value: vol,
                  min: 0.0,
                  max: 1.0,
                  divisions: 100,
                  type: SliderType.volume,
                  onChanged: (value) {
                    _sampleVolumeDebounceTimer?.cancel();
                    _sampleVolumeDebounceTimer =
                        Timer(const Duration(milliseconds: 200), () {
                      sampleBankState.setSampleSettings(index, volume: value);
                    });
                  },
                  height: height,
                  sliderOverlay: context.read<SliderOverlayState>(),
                  onChangeStart: (_) {
                    _previewDebounceTimer?.cancel();
                    context.read<PlaybackState>().stopPreview();
                  },
                  onChangeEnd: (value) {
                    _sampleVolumeDebounceTimer?.cancel();
                    _sampleVolumeDebounceTimer = null;
                    sampleBankState.setSampleSettings(index, volume: value);
                  },
                  contextLabel: 'Sample slot ${index + 1}',
                ),
              )
            : _buildCellVolumeSlider(
                tableState, index, height, allSimilarCells),
      ),
    );
  }

  Widget _buildPitchControl(
      TableState tableState,
      SampleBankState sampleBankState,
      EditState editState,
      int index,
      double height,
      double padding,
      double fontSize,
      _AllSimilarCells? allSimilarCells) {
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: padding * 0.3, vertical: padding * 0.05),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: Center(
        child: widget.type == SettingsType.sample
            ? ValueListenableBuilder<double>(
                valueListenable: sampleBankState.getSamplePitchNotifier(index),
                builder: (context, pitch, _) {
                  final semitones =
                      PitchConversion.pitchRatioToSemitones(pitch);
                  return SemitoneWheelWidget(
                    semitones: semitones,
                    onSemitonesChanged: (newSemitones) {
                      final ratio =
                          PitchConversion.semitonesToPitchRatio(newSemitones);

                      _pendingSamplePitch = (slot: index, ratio: ratio);
                      sampleBankState.setSampleSettings(index,
                          pitch: ratio, undoRecord: false);

                      // Audition the default only when no inheriting voice is active.
                      final playback = context.read<PlaybackState>();
                      final vol =
                          sampleBankState.getSampleVolumeNotifier(index).value;
                      _previewDebounceTimer?.cancel();
                      if (playback.isSampleSoundActive(index)) {
                        playback.stopPreview();
                        return;
                      }
                      _previewDebounceTimer =
                          Timer(Duration(milliseconds: _previewDebounceMs), () {
                        if (playback.isSampleSoundActive(index)) {
                          playback.stopPreview();
                          return;
                        }
                        if (vol <= 0.0) {
                          playback.stopPreview();
                          return;
                        }
                        playback.previewSampleSlot(index,
                            pitchRatio: ratio,
                            volume01: vol,
                            stopWhenActive: true);
                      });
                    },
                    onChangeStart: () {
                      _previewDebounceTimer?.cancel();
                      context.read<PlaybackState>().stopPreview();
                    },
                    onChangeEnd: () {
                      _previewDebounceTimer?.cancel();
                      final pending = _pendingSamplePitch;
                      _pendingSamplePitch = null;
                      if (pending != null) {
                        sampleBankState.setSampleSettings(pending.slot,
                            pitch: pending.ratio);
                      }
                      final playback = context.read<PlaybackState>();
                      playback.stopPreview();
                    },
                  );
                },
              )
            : _buildCellPitchWheel(tableState, index, height, allSimilarCells),
      ),
    );
  }

  Widget _buildPanControl(
      TableState tableState,
      SampleBankState sampleBankState,
      EditState editState,
      int index,
      double height,
      double padding,
      double fontSize,
      _AllSimilarCells? allSimilarCells) {
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: padding * 0.3, vertical: padding * 0.05),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: Center(
        child: _buildCellPanWheel(tableState, index, height, allSimilarCells),
      ),
    );
  }

  Widget _buildNoDataMessage(double height, double fontSize) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              widget.noDataIcon,
              color: AppColors.of(context).sequencerLightText,
              size: fontSize * 3,
            ),
            SizedBox(height: height * 0.05),
            Text(
              widget.noDataMessage,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.of(context).sequencerLightText,
                fontSize: fontSize * 1.2,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsButton(String label, bool isSelected, double height,
      double fontSize, bool pulseHighlight, VoidCallback? onTap,
      {bool fitLabel = false,
      Color? activeColor,
      Color? activeTextColor,
      Color? inactiveColor,
      Color? inactiveTextColor,
      Color? inactiveBorderColor}) {
    final colors = AppColors.of(context);
    final radius = colors.padRadius();
    final text = Text(label,
        style: TextStyle(
          color: isSelected
              ? activeTextColor ??
                  (activeColor == null
                      ? colors.usesSoftPads ? colors.sequencerText : colors.sequencerPageBackground
                      : Colors.white)
              : inactiveTextColor ?? colors.sequencerPadText,
          fontSize: fontSize,
          fontWeight: colors.usesSoftPads ? FontWeight.w500 : FontWeight.w600,
          letterSpacing: colors.usesSoftPads ? .3 : .5,
        ));
    final button = Container(
      height: height,
      decoration: BoxDecoration(
        color: isSelected
            ? activeColor ?? colors.sequencerSelectedPad
            : inactiveColor ?? colors.sequencerInactivePad,
        borderRadius: radius,
        border: colors.usesSoftPads ? null : Border.all(
          color: !isSelected && inactiveBorderColor != null
              ? inactiveBorderColor
              : AppColors.of(context).sequencerBorder,
          width: 0.5,
        ),
        boxShadow: colors.usesSoftPads ? null : [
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
        ],
      ),
      child: Center(
        child: fitLabel || AppColors.of(context).isScore
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: FittedBox(fit: BoxFit.scaleDown, child: text))
            : text,
      ),
    );
    return Semantics(
      button: true,
      selected: isSelected,
      enabled: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.lightImpact();
                onTap();
              },
        child: Opacity(
          opacity: onTap == null && !isSelected ? 0.5 : 1,
          child: TutorialPulseWidget(
            enabled: pulseHighlight,
            borderRadius: radius,
            child: button,
          ),
        ),
      ),
    );
  }

  _CellSelectionInfo? _resolveCellSelectionInfo(
      TableState tableState, int? currentIndex) {
    if (widget.type != SettingsType.cell || currentIndex == null) return null;
    final visibleCols = tableState.getVisibleCols().length;
    final row = currentIndex ~/ visibleCols;
    final col = currentIndex % visibleCols;
    final sectionStart =
        tableState.getSectionStartStep(tableState.uiSelectedSection);
    final layerStart = tableState.getLayerStartCol(tableState.uiSelectedLayer);
    final step = sectionStart + row;
    final colAbs = layerStart + col;
    final cellData = tableState.getCellNotifier(step, colAbs).value;
    return _CellSelectionInfo(
      row: row,
      col: col,
      step: step,
      colAbs: colAbs,
      cellData: cellData,
    );
  }

  Widget _buildCellSampleSelectorButton({
    required double headerHeight,
    required double fontSize,
    required SampleBankState sampleBankState,
    _CellSelectionInfo? cellInfo,
    _AllSimilarCells? allSimilarCells,
  }) {
    final colors = AppColors.of(context);
    final appState = context.watch<AppState>();
    final bool mixedBatchNoCommonSample =
        allSimilarCells != null && allSimilarCells.sampleSlot == null;
    final int slot = mixedBatchNoCommonSample
        ? -1
        : (allSimilarCells?.sampleSlot ?? cellInfo?.cellData.sampleSlot ?? -1);
    final bool hasSample = slot >= 0;
    String label = cellInfo?.cellData.command?.label ?? 'SELECT SAMPLE';
    if (hasSample) {
      var slotName = sampleBankState.getSlotName(slot);
      if (slotName != null &&
          slotName.contains('%') &&
          sampleBankState.getSampleData(slot).id?.startsWith('builtin.') ==
              true) {
        // Flutter asset keys can escape the filename used by the sample bank.
        slotName = _decodeSampleAssetLabel(slotName);
      }
      label = (slotName != null && slotName.trim().isNotEmpty)
          ? _formatCellSampleLabel(slotName)
          : 'SAMPLE ${slot + 1}';
    }

    return GestureDetector(
      onTap: () {
        if (!appState.canInteractWithTutorialTarget(
            TutorialInteractionTarget.selectSampleButton)) {
          return;
        }
        HapticFeedback.lightImpact();
        final sampleBrowser = context.read<SampleBrowserState>();
        final sampleBank = context.read<SampleBankState>();
        final playback = context.read<PlaybackState>();
        final table = context.read<TableState>();

        // Open browser in the current sample's folder when available.
        if (hasSample) {
          final slotPath = sampleBankState.getSlotPath(slot);
          sampleBrowser.navigateToSamplePath(
            slotPath,
            sampleId: sampleBankState.getSampleData(slot).id,
          );
        }

        if (allSimilarCells != null) {
          final int bankSlot;
          if (allSimilarCells.sampleSlot != null) {
            bankSlot = allSimilarCells.sampleSlot!;
          } else if (cellInfo != null && cellInfo.cellData.sampleSlot >= 0) {
            bankSlot = cellInfo.cellData.sampleSlot;
          } else {
            bankSlot = sampleBank.activeSlot;
          }
          sampleBrowser.showForCell(
            allSimilarCells.selectedStep,
            allSimilarCells.selectedCol,
            bankSlot: bankSlot,
          );
        } else if (cellInfo != null) {
          final bankSlot = cellInfo.cellData.sampleSlot >= 0
              ? cellInfo.cellData.sampleSlot
              : sampleBank.activeSlot;
          sampleBrowser.showForCell(cellInfo.step, cellInfo.colAbs,
              bankSlot: bankSlot);
        } else {
          return;
        }
        final editState = context.read<EditState>();
        showDialog(
          context: context,
          barrierDismissible: true,
          barrierColor: Colors.black54,
          builder: (_) => MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: sampleBrowser),
              ChangeNotifierProvider.value(value: sampleBank),
              ChangeNotifierProvider.value(value: playback),
              ChangeNotifierProvider.value(value: table),
              ChangeNotifierProvider.value(value: editState),
            ],
            child: const _CellSampleBrowserDialog(),
          ),
        ).then((_) => sampleBrowser.hide());
      },
      child: Container(
        key: appState.activeTutorialStep ==
                TutorialStep.sequencerSelectSampleHint
            ? appState.selectSampleTutorialKey
            : null,
        height: headerHeight * 0.7,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: colors.sequencerActionIdle,
          borderRadius: colors.padRadius(),
          border: colors.usesSoftPads ? null : Border.all(
            color: AppColors.of(context).sequencerActionIdleBorder,
            width: 0.5,
          ),
          boxShadow: colors.usesSoftPads ? null : [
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
          ],
        ),
        child: Center(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.of(context).sequencerActionIdleText,
              fontSize: fontSize,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  }

  String _formatCellSampleLabel(String rawName) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) return 'SELECT SAMPLE';
    final withoutPrefix = trimmed.replaceFirst(
      RegExp(r'^_?sample[_\-\s]*', caseSensitive: false),
      '',
    );
    final normalized = withoutPrefix.trim();
    return normalized.isEmpty ? trimmed : normalized;
  }

  String _decodeSampleAssetLabel(String name) {
    try {
      return Uri.decodeComponent(name);
    } on ArgumentError {
      return name;
    } on FormatException {
      return name;
    }
  }

  // Helpers
  static int? _resolveSelectedCell(EditState editState) {
    final selected = editState.selectedCells;
    if (selected.isEmpty) return null;
    return selected.first;
  }

  /// True if at least one cell in the list has a loaded sample (for batch volume edits).
  static bool _anyCellHasSampleForVolume(
      TableState tableState, List<({int step, int col})> cells) {
    for (final c in cells) {
      final ptr = tableState.getCellPointer(c.step, c.col);
      if (ptr.address == 0) continue;
      final cd = CellData.fromPointer(ptr);
      if (cd.sampleSlot >= 0) return true;
    }
    return false;
  }

  _HasDataAndIndex _resolveHasDataAndIndex(
      SettingsType type,
      TableState tableState,
      SampleBankState sampleBankState,
      EditState editState) {
    if (type == SettingsType.sample) {
      final idx = sampleBankState.activeSlot;
      final has = sampleBankState.isSlotLoaded(idx) ||
          sampleBankState.getSlotName(idx) != null;
      return _HasDataAndIndex(hasData: has, index: idx);
    } else if (type == SettingsType.cell) {
      final selectedBatch =
          (editState.isInSelectionMode || editState.micLaneSelection != null)
              ? editState.getSelectedBatchForSettings()
              : null;
      if (selectedBatch != null) {
        // Use the selected anchor cell as slider reference for batch editing.
        final sectionStart =
            tableState.getSectionStartStep(tableState.uiSelectedSection);
        final layerStart =
            tableState.getLayerStartCol(tableState.uiSelectedLayer);
        final visibleCols = tableState.getVisibleCols().length;
        final row = selectedBatch.selectedStep - sectionStart;
        final col = selectedBatch.selectedCol - layerStart;
        final refIndex = row * visibleCols + col;
        return _HasDataAndIndex(
          hasData: true,
          index: refIndex,
          allSimilarCells: selectedBatch,
        );
      }
      final selectedCell = _resolveSelectedCell(editState);
      if (selectedCell == null)
        return const _HasDataAndIndex(hasData: false, index: null);
      return _HasDataAndIndex(hasData: true, index: selectedCell);
    }
    return const _HasDataAndIndex(hasData: true, index: 0);
  }

  // Delete action moved to Edit Buttons; keep stub removed.

  Widget _buildCellVolumeSlider(TableState tableState, int selectedCellIndex,
      double height, _AllSimilarCells? allSimilarCells) {
    final visibleCols = tableState.getVisibleCols().length;
    final row = selectedCellIndex ~/ visibleCols;
    final col = selectedCellIndex % visibleCols;
    final step =
        tableState.getSectionStartStep(tableState.uiSelectedSection) + row;
    final colAbs =
        tableState.getLayerStartCol(tableState.uiSelectedLayer) + col;
    final cellNotifier = tableState.getCellNotifier(step, colAbs);
    final cellsList = allSimilarCells?.cells ?? [(step: step, col: colAbs)];
    final batchVolumeEditable = allSimilarCells != null &&
        _anyCellHasSampleForVolume(tableState, cellsList);
    return ValueListenableBuilder<CellData>(
      valueListenable: cellNotifier,
      builder: (context, cell, _) {
        final appState = context.read<AppState>();
        final playback = context.read<PlaybackState>();
        final sliderOverlay = context.read<SliderOverlayState>();
        final sampleBank = context.read<SampleBankState>();
        final canEditVolume =
            batchVolumeEditable || (cell.sampleSlot >= 0);
        final isRecording =
            context.read<EditState>().micLaneSelection != null ||
                (cell.sampleSlot >= 0 &&
                    sampleBank.getSampleData(cell.sampleSlot).micMode >= 0);
        double defaultVol = 1.0;
        if (cell.sampleSlot >= 0) {
          final sd = sampleBank.getSampleData(cell.sampleSlot);
          // Guard bad values; default should be 1.0 for display
          defaultVol = (sd.volume >= 0.0 && sd.volume <= 1.0) ? sd.volume : 1.0;
        }
        final double vol = (cell.volume < 0.0) ? defaultVol : cell.volume;
        return GenericSlider(
          value: vol,
          min: 0.0,
          max: 1.0,
          divisions: 100,
          type: SliderType.volume,
          onChanged: (value) {
            if (canEditVolume) {
              appState.markCellVolumeAdjusted(value);
              appState.markSelectModeVolumeChanged(value);
              _cellVolumeDebounceTimer?.cancel();
              if (isRecording) {
                // A moving recording fader must reach the held voice now, not
                // only after dragging stops. Commit one undo entry on release.
                tableState.setCellSettingsForCells(cellsList,
                    volume: value, undoRecord: false);
              } else {
                _cellVolumeDebounceTimer =
                    Timer(const Duration(milliseconds: 150), () {
                  tableState.setCellSettingsForCells(cellsList, volume: value);
                });
              }
            }
          },
          height: height,
          sliderOverlay: sliderOverlay,
          onChangeStart: (_) {
            _previewDebounceTimer?.cancel();
            playback.stopPreview();
          },
          onChangeEnd: (value) {
            // GenericSlider clears its transient thumb position on end; the table
            // commit is debounced — flush now so the slider does not snap back.
            _cellVolumeDebounceTimer?.cancel();
            _cellVolumeDebounceTimer = null;
            if (canEditVolume) {
              tableState.setCellSettingsForCells(cellsList, volume: value);
            }
            playback.stopPreview();
          },
          contextLabel: allSimilarCells != null
              ? 'Selection'
              : 'Cell ${row + 1}:${col + 1}',
        );
      },
    );
  }

  Widget _buildCellPitchWheel(TableState tableState, int selectedCellIndex,
      double height, _AllSimilarCells? allSimilarCells) {
    final visibleCols = tableState.getVisibleCols().length;
    final row = selectedCellIndex ~/ visibleCols;
    final col = selectedCellIndex % visibleCols;
    final step =
        tableState.getSectionStartStep(tableState.uiSelectedSection) + row;
    final colAbs =
        tableState.getLayerStartCol(tableState.uiSelectedLayer) + col;
    final cellNotifier = tableState.getCellNotifier(step, colAbs);
    final cellsList = allSimilarCells?.cells ?? [(step: step, col: colAbs)];
    return ValueListenableBuilder<CellData>(
      valueListenable: cellNotifier,
      builder: (context, cell, _) {
        final appState = context.read<AppState>();
        final playback = context.read<PlaybackState>();
        final sampleBank = context.read<SampleBankState>();
        double defaultPitch = 1.0;
        if (cell.sampleSlot >= 0) {
          final sd = sampleBank.getSampleData(cell.sampleSlot);
          defaultPitch = (sd.pitch > 0.0) ? sd.pitch : 1.0;
        }
        final effectiveRatio = (cell.pitch < 0.0) ? defaultPitch : cell.pitch;
        final semitones = PitchConversion.pitchRatioToSemitones(effectiveRatio);

        if (cell.sampleSlot >= 0) {
          return SemitoneWheelWidget(
            semitones: semitones,
            onSemitonesChanged: (newSemitones) {
              if (cell.sampleSlot >= 0) {
                appState.markCellPitchAdjusted(newSemitones);
                final ratio =
                    PitchConversion.semitonesToPitchRatio(newSemitones);

                final pitchCells = <({int step, int col})>{...cellsList};
                if (sampleBank.getSampleData(cell.sampleSlot).micMode == 2 &&
                    tableState.sectionsCount > 1) {
                  for (final target in cellsList) {
                    final anchors = micTakeAnchors(tableState, target.col);
                    final anchor =
                        anchors.where((a) => a.step == target.step).firstOrNull;
                    if (anchor != null &&
                        sampleBank.getSampleData(anchor.slot).micMode == 2) {
                      pitchCells.addAll(linkedMicTake(anchors, anchor)
                          .map((a) => (step: a.step, col: a.col)));
                    }
                  }
                }
                final targets = pitchCells.toList();
                _pendingCellPitch = (cells: targets, ratio: ratio);
                tableState.setCellSettingsForCells(targets,
                    pitch: ratio, undoRecord: false);

                // Audition only when the selected voices are inactive.
                // Resolve effective volume
                double defaultVol = 1.0;
                if (cell.sampleSlot >= 0) {
                  final sd = sampleBank.getSampleData(cell.sampleSlot);
                  defaultVol =
                      (sd.volume >= 0.0 && sd.volume <= 1.0) ? sd.volume : 1.0;
                }
                final effVol = (cell.volume < 0.0) ? defaultVol : cell.volume;
                final effPan =
                    (cell.pan < 0.0) ? 0.5 : cell.pan.clamp(0.0, 1.0);
                _previewDebounceTimer?.cancel();
                if (targets
                    .any((c) => playback.isCellSoundActive(c.step, c.col))) {
                  playback.stopPreview();
                  return;
                }
                _previewDebounceTimer =
                    Timer(Duration(milliseconds: _previewDebounceMs), () {
                  if (targets
                      .any((c) => playback.isCellSoundActive(c.step, c.col))) {
                    playback.stopPreview();
                    return;
                  }
                  if (effVol <= 0.0) {
                    playback.stopPreview();
                    return;
                  }
                  playback.previewCell(
                      step: step,
                      colAbs: colAbs,
                      pitchRatio: ratio,
                      volume01: effVol,
                      pan01: effPan,
                      stopWhenActive: true,
                      activeCells: targets);
                });
              }
            },
            onChangeStart: () {
              _previewDebounceTimer?.cancel();
              playback.stopPreview();
            },
            onChangeEnd: () {
              _previewDebounceTimer?.cancel();
              final pending = _pendingCellPitch;
              _pendingCellPitch = null;
              if (pending != null) {
                tableState.setCellSettingsForCells(pending.cells,
                    pitch: pending.ratio);
              }
              playback.stopPreview();
            },
          );
        } else {
          // No sample → show wheel but disabled
          return SemitoneWheelWidget(
            semitones: semitones,
            onSemitonesChanged: (_) {}, // No action when no sample
            enableHaptic: false,
          );
        }
      },
    );
  }

  Widget _buildCellPanWheel(TableState tableState, int selectedCellIndex,
      double height, _AllSimilarCells? allSimilarCells) {
    final visibleCols = tableState.getVisibleCols().length;
    final col = selectedCellIndex % visibleCols;
    final step = tableState.getSectionStartStep(tableState.uiSelectedSection) +
        (selectedCellIndex ~/ visibleCols);
    final colAbs =
        tableState.getLayerStartCol(tableState.uiSelectedLayer) + col;
    final cellNotifier = tableState.getCellNotifier(step, colAbs);
    final cellsList = allSimilarCells?.cells ?? [(step: step, col: colAbs)];
    final batchPanEditable = allSimilarCells != null &&
        _anyCellHasSampleForVolume(tableState, cellsList);
    return ValueListenableBuilder<CellData>(
      valueListenable: cellNotifier,
      builder: (context, cell, _) {
        final playback = context.read<PlaybackState>();
        final canEditPan =
            batchPanEditable || (cell.sampleSlot >= 0);
        final double pan01 = (cell.pan < 0.0) ? 0.5 : cell.pan.clamp(0.0, 1.0);
        final int panSteps = ((pan01 - 0.5) * 200).round().clamp(-100, 100);
        return PanWheelWidget(
          panSteps: panSteps,
          onPanChanged: (newPanSteps) {
            if (canEditPan) {
              final value = ((newPanSteps + 100) / 200).clamp(0.0, 1.0);
              _cellPanDebounceTimer?.cancel();
              _cellPanDebounceTimer =
                  Timer(const Duration(milliseconds: 150), () {
                tableState.setCellSettingsForCells(cellsList, pan: value);
              });

              final sampleBank = context.read<SampleBankState>();
              double defaultVol = 1.0;
              if (cell.sampleSlot >= 0) {
                final sd = sampleBank.getSampleData(cell.sampleSlot);
                defaultVol =
                    (sd.volume >= 0.0 && sd.volume <= 1.0) ? sd.volume : 1.0;
              }
              final effVol = (cell.volume < 0.0) ? defaultVol : cell.volume;

              double defaultPitch = 1.0;
              if (cell.sampleSlot >= 0) {
                final sd = sampleBank.getSampleData(cell.sampleSlot);
                defaultPitch = (sd.pitch > 0.0) ? sd.pitch : 1.0;
              }
              final effPitch = (cell.pitch < 0.0) ? defaultPitch : cell.pitch;

              _previewDebounceTimer?.cancel();
              _previewDebounceTimer =
                  Timer(Duration(milliseconds: _previewDebounceMs), () {
                if (effVol <= 0.0) {
                  playback.stopPreview();
                  return;
                }
                playback.previewCell(
                  step: step,
                  colAbs: colAbs,
                  pitchRatio: effPitch,
                  volume01: effVol,
                  pan01: value,
                );
              });
            }
          },
          onChangeStart: () {
            // No preview on start - let onPanChanged handle it, same as PITCH.
          },
          onChangeEnd: () {
            playback.stopPreview();
          },
        );
      },
    );
  }

  // (watch helpers removed in favor of direct ValueListenableBuilder wiring)
}

typedef _AllSimilarCells = ({
  int? sampleSlot,
  int selectedStep,
  int selectedCol,
  List<({int step, int col})> cells
});

class _HasDataAndIndex {
  final bool hasData;
  final int? index;

  /// When set, the selected cell has a sample and SELECT mode is active (edit-all mode).
  final _AllSimilarCells? allSimilarCells;
  const _HasDataAndIndex(
      {required this.hasData, this.index, this.allSimilarCells});
}

class _CellSelectionInfo {
  final int row;
  final int col;
  final int step;
  final int colAbs;
  final CellData cellData;

  const _CellSelectionInfo({
    required this.row,
    required this.col,
    required this.step,
    required this.colAbs,
    required this.cellData,
  });
}

class _CellSampleBrowserDialog extends StatelessWidget {
  const _CellSampleBrowserDialog();

  static const double _kDialogWidthFactor = 0.88;

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.of(context).size;
    final dialogWidth = screenSize.width * _kDialogWidthFactor;
    final maxHeight = (screenSize.height * 0.85).clamp(0.0, 800.0);
    final sampleBrowser = context.read<SampleBrowserState>();

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.zero,
      child: Center(
        child: Container(
          width: dialogWidth,
          height: maxHeight,
          decoration: BoxDecoration(
            color: AppColors.of(context).sequencerSurfaceRaised,
            borderRadius: AppColors.of(context).panelRadius(1),
            border: Border.all(color: AppColors.of(context).sequencerBorder, width: 0.5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                        color: AppColors.of(context).sequencerBorder, width: 0.5),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(Icons.library_music,
                        color: AppColors.of(context).sequencerAccent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'SAMPLES',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.of(context).sequencerText,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.5,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close,
                          color: AppColors.of(context).sequencerLightText, size: 20),
                      onPressed: () {
                        sampleBrowser.hide();
                        Navigator.of(context).pop();
                      },
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                    ),
                  ],
                ),
              ),
              const Expanded(
                child: SampleSelectionWidget(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
