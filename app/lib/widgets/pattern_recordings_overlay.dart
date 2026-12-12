import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../services/export/export_visual_tracking_service.dart';
import '../services/export/sound_waveform_video_export_service.dart';
import '../services/export/video_export_service.dart';
import '../state/app_state.dart';
import '../state/library_state.dart';
import '../state/patterns_state.dart';
import '../state/audio_player_state.dart';
import '../models/checkpoint.dart';
import '../models/export_wave_aspect.dart';
import '../models/export_visual_metadata.dart';
import '../utils/app_colors.dart';
import '../utils/local_audio_path.dart';
import '../utils/share_utils.dart';
import 'sequencer_bottom_sheet.dart';

/// Overlay showing all takes (recordings) for the current pattern
class PatternRecordingsOverlay extends StatefulWidget {
  // Width as percentage of screen width (0.98 = 98%)
  static const double kDialogWidthFactor = 0.88;

  final bool highlightNewest;

  const PatternRecordingsOverlay({
    Key? key,
    this.highlightNewest = false,
  }) : super(key: key);

  @override
  State<PatternRecordingsOverlay> createState() =>
      _PatternRecordingsOverlayState();
}

class _PatternRecordingsOverlayState extends State<PatternRecordingsOverlay>
    with SingleTickerProviderStateMixin {
  late final VideoExportService _videoExportService;
  late final SoundWaveformVideoExportService _soundWaveformVideoExportService;
  late final ExportVisualTrackingService _exportVisualTrackingService;
  String? _highlightedCheckpointId;
  Timer? _timestampUpdateTimer;
  int _refreshKey = 0; // Used to force rebuild of FutureBuilder
  /// Avoid re-running [_filterExistingRecordings] on every rebuild (e.g. 1s timestamp ticks).
  String? _filteredRecordingsCacheKey;
  Future<List<Checkpoint>>? _filteredRecordingsFuture;
  AudioPlayerState? _audioPlayerRef;
  final GlobalKey _dialogContentKey = GlobalKey();
  late final AnimationController _tutorialPulseController;
  late final Animation<double> _tutorialPulse;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _audioPlayerRef ??= context.read<AudioPlayerState>();
  }

  @override
  void initState() {
    super.initState();
    _videoExportService = VideoExportService();
    _soundWaveformVideoExportService = SoundWaveformVideoExportService();
    _exportVisualTrackingService = ExportVisualTrackingService();
    _tutorialPulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _tutorialPulse = CurvedAnimation(
        parent: _tutorialPulseController, curve: Curves.easeInOut);

    // Start timer to update timestamps in real-time
    _timestampUpdateTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {
          // Trigger rebuild to update timestamps
        });
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reloadCheckpointsAndHighlight();
    });
  }

  Future<void> _reloadCheckpointsAndHighlight() async {
    final patternsState = context.read<PatternsState>();
    final activePattern = patternsState.activePattern;
    if (activePattern == null) return;

    await patternsState.loadCheckpoints(activePattern.id);
    if (!mounted) return;

    setState(() {
      _refreshKey++;
    });

    if (!widget.highlightNewest) return;
    final checkpoints = patternsState.getCheckpoints(activePattern.id);
    final recordings =
        checkpoints.where((c) => c.audioFilePath != null).toList();
    debugPrint(
        '💿 [RECORDINGS_OVERLAY] Found ${recordings.length} recordings for pattern ${activePattern.id}');
    if (recordings.isNotEmpty) {
      setState(() {
        _highlightedCheckpointId = recordings.first.id;
      });
      // Remove highlight after 2 seconds
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) {
          setState(() {
            _highlightedCheckpointId = null;
          });
        }
      });
    }
  }

  @override
  void dispose() {
    _timestampUpdateTimer?.cancel();
    _tutorialPulseController.dispose();
    _audioPlayerRef?.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final patternsState = context.watch<PatternsState>();
    final appState = context.watch<AppState>();
    final isTakesTutorialStep =
        appState.activeTutorialStep == TutorialStep.sequencerTakesHint ||
            appState.showSecondTakeClosePointer ||
            appState.showSecondTakeAddPointer;
    final activePattern = patternsState.activePattern;

    if (activePattern == null) {
      return _buildEmptyDialog('No active pattern');
    }

    final checkpoints = patternsState.getCheckpoints(activePattern.id);
    final recordingsWithAudio =
        checkpoints.where((c) => c.audioFilePath != null).toList();

    final recordingsCacheKey =
        '${_refreshKey}_${recordingsWithAudio.map((c) => '${c.id}|${c.audioFilePath}').join('|')}';
    if (_filteredRecordingsCacheKey != recordingsCacheKey) {
      _filteredRecordingsCacheKey = recordingsCacheKey;
      _filteredRecordingsFuture =
          _filterExistingRecordings(recordingsWithAudio);
    }

    final screenSize = MediaQuery.of(context).size;
    final dialogWidth =
        screenSize.width * PatternRecordingsOverlay.kDialogWidthFactor;
    final maxHeight = (screenSize.height * 0.8).clamp(400.0, 700.0);

    return FutureBuilder<List<Checkpoint>>(
      key: ValueKey(_refreshKey), // Force rebuild when refreshing
      future: _filteredRecordingsFuture,
      builder: (context, snapshot) {
        // Show loading state while checking files
        if (!snapshot.hasData) {
          return Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: EdgeInsets.zero,
            child: Center(
              child: Container(
                width: dialogWidth,
                height: maxHeight,
                decoration: BoxDecoration(
                  color: AppColors.of(context).sequencerSurfaceRaised,
                  borderRadius: BorderRadius.circular(1.0),
                  border:
                      Border.all(color: AppColors.of(context).sequencerBorder, width: 0.5),
                ),
                child: Center(
                  child: CircularProgressIndicator(
                    color: AppColors.of(context).sequencerAccent,
                  ),
                ),
              ),
            ),
          );
        }

        final recordings = snapshot.data!;

        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: EdgeInsets.zero,
          child: Center(
            child: Container(
              key: _dialogContentKey,
              width: dialogWidth,
              height: maxHeight,
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfaceRaised,
                borderRadius: BorderRadius.circular(1.0),
                border:
                    Border.all(color: AppColors.of(context).sequencerBorder, width: 0.5),
              ),
              child: Stack(
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Header
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 12),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                                color: AppColors.of(context).sequencerBorder, width: 0.5),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.graphic_eq,
                                color: AppColors.of(context).sequencerAccent, size: 20),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Takes',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.of(context).sequencerText,
                                ),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                            IconButton(
                              key: isTakesTutorialStep &&
                                      (appState.showTakesClosePointer ||
                                          appState.showSecondTakeClosePointer)
                                  ? appState.takesCloseButtonTutorialKey
                                  : null,
                              icon: Icon(Icons.close,
                                  color: AppColors.of(context).sequencerText),
                              onPressed: () {
                                if (!appState.canInteractWithTutorialTarget(
                                    TutorialInteractionTarget
                                        .takesCloseButton)) {
                                  return;
                                }
                                if (appState.activeTutorialStep ==
                                        TutorialStep.sequencerTakesHint &&
                                    !appState.canCloseTakesTutorialStep) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content:
                                          Text(appState.takesStepInstruction),
                                      duration: Duration(seconds: 2),
                                    ),
                                  );
                                  return;
                                }
                                if (appState.showSecondTakeAddPointer) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                          appState.secondTakeStepInstruction),
                                      duration: const Duration(seconds: 2),
                                    ),
                                  );
                                  return;
                                }
                                if (appState.showSecondTakeClosePointer) {
                                  appState.markSecondTakeCloseAction();
                                }
                                if (appState.activeTutorialStep ==
                                    TutorialStep.sequencerTakesHint) {
                                  appState.verifyTakesCloseStep();
                                }
                                Navigator.of(context).pop();
                              },
                              iconSize: 18,
                              padding: const EdgeInsets.all(6),
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                            ),
                          ],
                        ),
                      ),

                      // Recordings list
                      Expanded(
                        child: recordings.isEmpty
                            ? _buildEmptyState('No takes yet')
                            : ListView.separated(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 12),
                                itemCount: recordings.length,
                                separatorBuilder: (context, index) =>
                                    const SizedBox(height: 6),
                                itemBuilder: (context, index) {
                                  final checkpoint = recordings[index];
                                  return _buildRecordingCard(
                                    checkpoint,
                                    cardIndex: index,
                                    showTutorialPointers: isTakesTutorialStep,
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                  if (isTakesTutorialStep)
                    _buildTakesTutorialOverlay(
                        appState, dialogWidth, maxHeight),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildEmptyDialog(String message) {
    final screenSize = MediaQuery.of(context).size;
    final dialogWidth =
        screenSize.width * PatternRecordingsOverlay.kDialogWidthFactor;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.zero,
      child: Center(
        child: Container(
          width: dialogWidth,
          padding: const EdgeInsets.all(40),
          decoration: BoxDecoration(
            color: AppColors.of(context).sequencerSurfaceRaised,
            borderRadius: BorderRadius.circular(1.0),
            border: Border.all(color: AppColors.of(context).sequencerBorder, width: 0.5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.graphic_eq,
                size: 64,
                color: AppColors.of(context).sequencerLightText.withOpacity(0.3),
              ),
              const SizedBox(height: 16),
              Text(
                message,
                style: TextStyle(
                  fontSize: 16,
                  color: AppColors.of(context).sequencerLightText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(String message) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.graphic_eq,
            size: 64,
            color: AppColors.of(context).sequencerLightText.withOpacity(0.3),
          ),
          const SizedBox(height: 16),
          Text(
            message,
            style: TextStyle(
              fontSize: 16,
              color: AppColors.of(context).sequencerLightText,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTakesTutorialOverlay(
      AppState appState, double dialogWidth, double dialogHeight) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(constraints.maxWidth, constraints.maxHeight);
        final cardWidth =
            (viewport.width * 0.72).clamp(220.0, 320.0).toDouble();
        const cardHeightEstimate = 168.0;
        final cardLeft = ((viewport.width - cardWidth) / 2)
            .clamp(8.0, viewport.width)
            .toDouble();
        final cardTop = (viewport.height * 0.56 - cardHeightEstimate / 2)
            .clamp(12.0, viewport.height - cardHeightEstimate - 12.0)
            .toDouble();
        final cardCenter =
            Offset(cardLeft + cardWidth / 2, cardTop + cardHeightEstimate / 2);

        final playRect = _resolveRectInDialog(
            appState.takesPlayButtonTutorialKey, _dialogContentKey);
        final addRect = _resolveRectInDialog(
            appState.takesAddButtonTutorialKey, _dialogContentKey);
        final closeRect = _resolveRectInDialog(
            appState.takesCloseButtonTutorialKey, _dialogContentKey);

        final arrowTargets = <Offset>[
          if (appState.showTakesPlayPointer && playRect != null)
            _resolveArrowTarget(
              from: cardCenter,
              targetRect: playRect,
              edgePadding: 2,
            ),
          if ((appState.showTakesAddPointer ||
                  appState.showSecondTakeAddPointer) &&
              addRect != null)
            _resolveArrowTarget(
              from: cardCenter,
              targetRect: addRect,
              edgePadding: 2,
            ),
          if ((appState.showTakesClosePointer ||
                  appState.showSecondTakeClosePointer) &&
              closeRect != null)
            _resolveArrowTarget(
              from: cardCenter,
              targetRect: closeRect,
              edgePadding: 2,
            ),
        ];
        final spotlightRects = <Rect>[
          if (appState.showTakesPlayPointer && playRect != null) playRect,
          if ((appState.showTakesAddPointer ||
                  appState.showSecondTakeAddPointer) &&
              addRect != null)
            addRect,
          if ((appState.showTakesClosePointer ||
                  appState.showSecondTakeClosePointer) &&
              closeRect != null)
            closeRect,
        ];

        return IgnorePointer(
          ignoring: false,
          child: Stack(
            children: [
              IgnorePointer(
                child: CustomPaint(
                  size: viewport,
                  painter: _TutorialSpotlightPainter(
                    targetRects: spotlightRects,
                    scrimColor: Colors.transparent,
                  ),
                ),
              ),
              if (arrowTargets.isNotEmpty)
                IgnorePointer(
                  child: CustomPaint(
                    size: viewport,
                    painter: _TakesTutorialPointersPainter(
                      start: cardCenter,
                      targets: arrowTargets,
                      color: AppColors.of(context).tutorialArrowColor,
                    ),
                  ),
                ),
              if (spotlightRects.isNotEmpty)
                IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _tutorialPulse,
                    builder: (context, _) {
                      return CustomPaint(
                        size: viewport,
                        painter: _TakesTutorialTargetPulsePainter(
                          targetRects: spotlightRects,
                          color: AppColors.of(context).tutorialPulseColor,
                          intensity: _tutorialPulse.value,
                        ),
                      );
                    },
                  ),
                ),
              Positioned(
                left: cardLeft,
                top: cardTop,
                width: cardWidth,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 30, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.of(context).tutorialTextOverlayColor,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: AppColors.of(context).sequencerBorder, width: 0.8),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              appState.tutorialStepLabel,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.of(context).sequencerText,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${appState.tutorialStepDisplayIndex}/${AppState.tutorialTotalSteps}',
                            style: TextStyle(
                              color: AppColors.of(context).sequencerText,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        appState.showSecondTakeAddPointer ||
                                appState.showSecondTakeClosePointer
                            ? appState.secondTakeStepInstruction
                            : appState.takesStepInstruction,
                        style: TextStyle(
                          color: AppColors.of(context).sequencerText,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          ElevatedButton(
                            onPressed: appState.goBackTutorialManually,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.of(context).sequencerSurfaceBase,
                              foregroundColor: AppColors.of(context).sequencerText,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 7),
                              minimumSize: const Size(0, 0),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                            child: Text(
                              'Back',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 12),
                            ),
                          ),
                          const SizedBox(width: 6),
                          ElevatedButton(
                            onPressed: appState.stopTutorial,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.of(context).sequencerSurfaceBase,
                              foregroundColor: AppColors.of(context).sequencerText,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 7),
                              minimumSize: const Size(0, 0),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                            child: const Text(
                              'Quit tutorial',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  String _suggestedTakeLibraryName(DateTime createdAt) {
    final month = createdAt.month.toString().padLeft(2, '0');
    final day = createdAt.day.toString().padLeft(2, '0');
    final year = createdAt.year.toString();
    final hour = createdAt.hour.toString().padLeft(2, '0');
    final minute = createdAt.minute.toString().padLeft(2, '0');
    return '$month-$day-$year $hour:$minute';
  }

  Future<void> _handleAddToLibrary(Checkpoint checkpoint) async {
    final rawPath = checkpoint.audioFilePath;
    if (rawPath == null) return;
    final resolved = await LocalAudioPath.resolve(rawPath);
    if (!mounted) return;
    if (resolved == null) {
      _showMessage('Could not find audio file.');
      return;
    }
    final libraryState = context.read<LibraryState>();
    if (libraryState.library
        .any((i) => i.sourceCheckpointId == checkpoint.id)) {
      _showMessage('This take is already in your library.');
      return;
    }
    int sizeBytes;
    try {
      sizeBytes = await File(resolved).length();
    } catch (_) {
      _showMessage('Could not read audio file.');
      return;
    }
    final added = await libraryState.addToLibrary(
      localPath: resolved,
      format: resolved.toLowerCase().endsWith('.wav') ? 'wav' : 'mp3',
      duration: checkpoint.audioDuration,
      sizeBytes: sizeBytes,
      customName: _suggestedTakeLibraryName(checkpoint.createdAt),
      sourcePatternId: checkpoint.patternId,
      sourceCheckpointId: checkpoint.id,
    );
    if (!mounted) return;
    if (added) {
      context.read<AppState>().markTakesAddToLibraryAction();
      context.read<AppState>().markSecondTakeAddToLibraryAction();
    } else {
      _showMessage('Could not add to library.');
    }
  }

  Widget _buildRecordingCard(
    Checkpoint checkpoint, {
    required int cardIndex,
    required bool showTutorialPointers,
  }) {
    final audioPlayerState = context.watch<AudioPlayerState>();
    final libraryState = context.watch<LibraryState>();
    final alreadyInLibrary = libraryState.library
        .any((i) => i.sourceCheckpointId == checkpoint.id);
    final appState = context.read<AppState>();
    final isPlaying = audioPlayerState.isPlayingItem(checkpoint.id);
    final isLoadingAudio = audioPlayerState.isLoadingItem(checkpoint.id);
    final isHighlighted = _highlightedCheckpointId == checkpoint.id;

    // Get current position and duration for progress bar
    final isCurrentItem =
        audioPlayerState.currentlyPlayingItemId == checkpoint.id;
    final position = isCurrentItem ? audioPlayerState.position : Duration.zero;
    final duration = checkpoint.audioDuration != null
        ? Duration(milliseconds: (checkpoint.audioDuration! * 1000).toInt())
        : Duration.zero;
    final progress = duration.inMilliseconds > 0
        ? position.inMilliseconds / duration.inMilliseconds
        : 0.0;
    if (showTutorialPointers &&
        cardIndex == 0 &&
        appState.showTakesPlayPointer &&
        position.inMilliseconds >= 2000) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<AppState>().markTakesPlayAction(
              listenedDuration: position,
            );
      });
    }

    const double cardRadius = 8.0;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      decoration: BoxDecoration(
        color: isHighlighted
            ? AppColors.of(context).sequencerAccent.withOpacity(0.15)
            : AppColors.of(context).sequencerSurfaceBase,
        borderRadius: BorderRadius.circular(cardRadius),
        border: Border.all(
          color: isHighlighted
              ? AppColors.of(context).sequencerAccent
              : AppColors.of(context).sequencerBorder,
          width: isHighlighted ? 1.0 : 0.5,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(cardRadius),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Calculate button sizes based on available width
            final availableWidth = constraints.maxWidth;
            final isVerySmall = availableWidth < 350;

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Main row with controls (no inner cell borders)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 4, 4),
                  child: Row(
                    children: [
                  // Play/Pause
                  SizedBox(
                    key: showTutorialPointers &&
                            cardIndex == 0 &&
                            appState.showTakesPlayPointer
                        ? appState.takesPlayButtonTutorialKey
                        : null,
                    width: 44,
                    height: 44,
                    child: FutureBuilder<bool>(
                      future: checkpoint.audioFilePath != null
                          ? LocalAudioPath.resolve(checkpoint.audioFilePath!)
                              .then((p) => p != null)
                          : Future.value(false),
                      builder: (context, snapshot) {
                        final fileExists = snapshot.data ?? false;
                        final showLoading = isLoadingAudio || !fileExists;

                        return IconButton(
                          onPressed: showLoading
                              ? null
                              : () {
                                  if (!appState.canInteractWithTutorialTarget(
                                      TutorialInteractionTarget
                                          .takesPlayButton)) {
                                    return;
                                  }
                                  if (isPlaying) {
                                    audioPlayerState.pause();
                                  } else if (checkpoint.audioFilePath != null) {
                                    audioPlayerState.playFromPath(
                                      itemId: checkpoint.id,
                                      localPath: checkpoint.audioFilePath!,
                                    );
                                  }
                                },
                          icon: showLoading
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppColors.of(context).sequencerAccent,
                                  ),
                                )
                              : Icon(
                                  isPlaying ? Icons.pause : Icons.play_arrow,
                                  size: 22,
                                ),
                          color: AppColors.of(context).sequencerAccent,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                        );
                      },
                    ),
                  ),

                  // Info
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: isVerySmall ? 4 : 6,
                        vertical: 2,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _formatDateTime(checkpoint.createdAt),
                            style: TextStyle(
                              fontSize: isVerySmall ? 13 : 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.of(context).sequencerText,
                            ),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Text(
                                _formatDuration(checkpoint.audioDuration ?? 0),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppColors.of(context).sequencerLightText,
                                ),
                              ),
                              if (checkpoint.audioFilePath != null &&
                                  !isVerySmall) ...[
                                const SizedBox(width: 8),
                                Flexible(
                                  child: FutureBuilder<int>(
                                    future:
                                        _getFileSize(checkpoint.audioFilePath!),
                                    builder: (context, snapshot) {
                                      if (snapshot.hasData &&
                                          snapshot.data! > 0) {
                                        return Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.storage,
                                                size: 12,
                                                color: AppColors.of(context)
                                                    .sequencerLightText),
                                            const SizedBox(width: 3),
                                            Flexible(
                                              child: Text(
                                                _formatFileSize(snapshot.data!),
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: AppColors.of(context)
                                                      .sequencerLightText,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        );
                                      }
                                      return const SizedBox.shrink();
                                    },
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                  SizedBox(
                    width: isVerySmall ? 36 : 40,
                    height: 44,
                    child: PopupMenuButton<String>(
                      icon: Icon(Icons.more_vert,
                          size: 18, color: AppColors.of(context).sequencerLightText),
                      padding: EdgeInsets.zero,
                      color: AppColors.of(context).sequencerSurfaceRaised,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(1.0),
                        side: BorderSide(
                            color: AppColors.of(context).sequencerBorder, width: 0.5),
                      ),
                      onSelected: (value) {
                        if (value == 'delete') {
                          _handleDelete(checkpoint);
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'delete',
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.delete_outline,
                                  size: 16, color: AppColors.of(context).sequencerAccent),
                              const SizedBox(width: 10),
                              Text(
                                'Delete',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: AppColors.of(context).sequencerAccent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                    ],
                  ),
                ),

              // Progress (inset track, no dividing line)
              if (isPlaying || progress > 0)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  child: GestureDetector(
                    onTapDown: (details) {
                      final box = context.findRenderObject() as RenderBox?;
                      if (box != null && checkpoint.audioFilePath != null) {
                        final localX = details.localPosition.dx;
                        final width = box.size.width;
                        final seekPercent = (localX / width).clamp(0.0, 1.0);
                        final seekPosition = Duration(
                          milliseconds:
                              (duration.inMilliseconds * seekPercent).toInt(),
                        );
                        audioPlayerState.seek(seekPosition);
                      }
                    },
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: SizedBox(
                        height: 4,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(
                              color: AppColors.of(context).sequencerSurfaceRaised
                                  .withOpacity(0.45),
                            ),
                            FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: progress.clamp(0.0, 1.0),
                              child: ColoredBox(
                                color: AppColors.of(context).sequencerAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              // Add to library (secondary / outline) + Share (primary / filled)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: showTutorialPointers &&
                                cardIndex == 0 &&
                                (appState.showTakesAddPointer ||
                                    appState.showSecondTakeAddPointer)
                            ? appState.takesAddButtonTutorialKey
                            : null,
                        onPressed: checkpoint.audioFilePath == null ||
                                alreadyInLibrary
                            ? null
                            : () {
                                if (!appState.canInteractWithTutorialTarget(
                                    TutorialInteractionTarget.takesAddButton)) {
                                  return;
                                }
                                unawaited(_handleAddToLibrary(checkpoint));
                              },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          foregroundColor: AppColors.of(context).sequencerText,
                          disabledForegroundColor:
                              AppColors.of(context).sequencerLightText,
                          side: BorderSide(
                            color: checkpoint.audioFilePath == null ||
                                    alreadyInLibrary
                                ? AppColors.of(context).sequencerBorder
                                    .withValues(alpha: 0.45)
                                : AppColors.of(context).sequencerBorder,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                        child: Text(
                          alreadyInLibrary
                              ? 'IN LIBRARY'
                              : 'ADD TO LIBRARY',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.45,
                            color: alreadyInLibrary ||
                                    checkpoint.audioFilePath == null
                                ? AppColors.of(context).sequencerLightText
                                : AppColors.of(context).sequencerText,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: checkpoint.audioFilePath == null
                            ? null
                            : () => _handleShare(
                                  checkpoint,
                                  context,
                                  durationSeconds: checkpoint.audioDuration,
                                ),
                        style: ElevatedButton.styleFrom(
                          elevation: 0,
                          shadowColor: Colors.transparent,
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          backgroundColor: AppColors.of(context).sequencerPrimaryButton,
                          disabledBackgroundColor:
                              AppColors.of(context).sequencerSurfaceRaised,
                          foregroundColor: AppColors.of(context).filledActionText,
                          disabledForegroundColor:
                              AppColors.of(context).sequencerLightText,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                        child: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'SHARE',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.55,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          },
        ),
      ),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.of(context).sequencerAccent,
      ),
    );
  }

  Future<void> _shareResolvedAudio(
    String resolvedPath,
    BuildContext shareContext,
  ) async {
    if (!shareContext.mounted) return;
    await Share.shareXFiles(
      [XFile(resolvedPath, mimeType: resolvedPath.toLowerCase().endsWith('.wav')
          ? 'audio/wav' : 'audio/mpeg')],
      text: 'Check out my take!',
      sharePositionOrigin: getSharePositionOrigin(shareContext),
    );
  }

  Future<void> _renderAndShareVideo({
    required Checkpoint checkpoint,
    required String resolvedPath,
    required String visualSourceLabel,
    required BuildContext shareContext,
    double? durationSeconds,
    String? pickProgressMessage,
  }) async {
    if (!Platform.isIOS && !Platform.isAndroid) {
      _showMessage(
        'Video export is currently available on iOS and Android only.',
      );
      return;
    }

    try {
      await context.read<AudioPlayerState>().pause();
    } catch (_) {}

    ExportVisualMetadata? trackedVisual;
    try {
      final peeked =
          await _soundWaveformVideoExportService.tryPeekCachedPickedSource(
        audioPath: resolvedPath,
        durationSeconds: durationSeconds,
        aspect: kDefaultExportWaveAspectRatio,
      );
      late final PickedVideoVisualSource wave;
      if (peeked != null) {
        await _soundWaveformVideoExportService.acknowledgeCachedWavePick(peeked);
        wave = peeked;
      } else if (pickProgressMessage != null) {
        final built =
            await runWithDeferredBlockingProgressDialog<PickedVideoVisualSource>(
          context: context,
          message: pickProgressMessage,
          task: () => _soundWaveformVideoExportService.buildSoundWavePickedSource(
                audioPath: resolvedPath,
                durationSeconds: durationSeconds,
                aspect: kDefaultExportWaveAspectRatio,
              ),
        );
        if (!mounted) return;
        if (built == null) return;
        wave = built;
      } else {
        wave = await _soundWaveformVideoExportService.buildSoundWavePickedSource(
          audioPath: resolvedPath,
          durationSeconds: durationSeconds,
          aspect: kDefaultExportWaveAspectRatio,
        );
      }

      trackedVisual = await _exportVisualTrackingService.createManagedCopy(
        visualSource: wave,
        sourceLabel: visualSourceLabel,
      );
      final outputPath = await _videoExportService.exportVideo(
        audioPath: resolvedPath,
        visualSource: wave,
        targetDuration: durationSeconds == null
            ? null
            : Duration(milliseconds: (durationSeconds * 1000).round()),
      );
      if (!mounted) return;
      if (outputPath.isEmpty) {
        return;
      }
      if (!shareContext.mounted) return;
      await Share.shareXFiles(
        [XFile(outputPath, mimeType: 'video/mp4')],
        text: 'Check out my take!',
        sharePositionOrigin: getSharePositionOrigin(shareContext),
      );
      await _persistExportVisualForCheckpoint(
        checkpoint: checkpoint,
        visual: trackedVisual,
      );
      Future<void>.delayed(const Duration(seconds: 3), () async {
        try {
          final file = File(outputPath);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      });
    } catch (e) {
      if (trackedVisual != null) {
        await _exportVisualTrackingService.deleteIfUnreferenced(trackedVisual);
      }
      final msg = e is StateError ? e.message : 'Failed to render video: $e';
      _showMessage(msg);
    }
  }

  Future<void> _showVideoSourceSheet({
    required Checkpoint checkpoint,
    required String resolvedPath,
    required BuildContext shareContext,
    double? durationSeconds,
  }) async {
    if (!mounted) return;
    try {
      await context.read<AudioPlayerState>().pause();
    } catch (_) {}
    await _renderAndShareVideo(
      checkpoint: checkpoint,
      resolvedPath: resolvedPath,
      visualSourceLabel: 'sound_wave',
      shareContext: shareContext,
      durationSeconds: durationSeconds,
      pickProgressMessage: 'Rendering video...',
    );
  }

  Future<void> _handleShare(
    Checkpoint checkpoint,
    BuildContext shareContext, {
    double? durationSeconds,
  }) async {
    try {
      final filePath = checkpoint.audioFilePath;
      if (filePath == null) {
        _showMessage('Audio file not found');
        return;
      }
      final resolved = await LocalAudioPath.resolve(filePath);
      if (!mounted) return;
      if (resolved != null) {
        await SequencerBottomSheet.show<void>(
          context: context,
          builder: (sheetContext) {
            return SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SequencerBottomSheet.sectionLabel(context, 'Share as'),
                  ListTile(
                    leading: const Icon(Icons.graphic_eq_outlined),
                    title: const Text('Audio'),
                    dense: true,
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      await _shareResolvedAudio(resolved, shareContext);
                    },
                  ),
                  Divider(
                    height: 1,
                    thickness: 0.5,
                    color: AppColors.of(context).sequencerBorder,
                  ),
                  ListTile(
                    leading: const Icon(Icons.movie_creation_outlined),
                    title: const Text('Video'),
                    dense: true,
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      await _showVideoSourceSheet(
                        checkpoint: checkpoint,
                        resolvedPath: resolved,
                        shareContext: shareContext,
                        durationSeconds: durationSeconds,
                      );
                    },
                  ),
                ],
              ),
            );
          },
        );
      } else {
        _showMessage('Audio file not found');
      }
    } catch (e) {
      _showMessage('Failed to share: $e');
    }
  }

  Future<void> _persistExportVisualForCheckpoint({
    required Checkpoint checkpoint,
    required ExportVisualMetadata visual,
  }) async {
    final patternsState = context.read<PatternsState>();
    final libraryState = context.read<LibraryState>();

    final checkpointUpdated = await patternsState.updateCheckpointExportVisual(
      patternId: checkpoint.patternId,
      checkpointId: checkpoint.id,
      exportVisual: visual,
    );
    final libraryUpdated =
        await libraryState.updateExportVisualForSourceCheckpoint(
      checkpointId: checkpoint.id,
      exportVisual: visual,
    );
    if (!checkpointUpdated && !libraryUpdated) {
      await _exportVisualTrackingService.deleteIfUnreferenced(visual);
      return;
    }
    if (!mounted) return;
    setState(() {
      _refreshKey++;
    });
  }

  Future<void> _handleDelete(Checkpoint checkpoint) async {
    // Show confirmation dialog
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(1.0),
          side: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
        ),
        title: Text(
          'Delete Take',
          style: TextStyle(color: AppColors.of(context).sequencerText),
        ),
        content: Text(
          'Are you sure you want to delete this take?',
          style: TextStyle(color: AppColors.of(context).sequencerLightText),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(
              'Cancel',
              style: TextStyle(color: AppColors.of(context).sequencerLightText),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(
              'Delete',
              style: TextStyle(color: AppColors.of(context).sequencerAccent),
            ),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (!mounted) return;
      final patternsState = context.read<PatternsState>();
      await patternsState.deleteCheckpoint(checkpoint.id);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Take deleted'),
            backgroundColor: AppColors.of(context).sequencerAccent,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  String _formatDateTime(DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);

    // Within 48 hours: show relative time
    if (diff.inHours < 48) {
      if (diff.inSeconds < 10) {
        return 'just now';
      } else if (diff.inMinutes < 1) {
        return '${diff.inSeconds}s ago';
      } else if (diff.inHours < 1) {
        return '${diff.inMinutes}m ago';
      } else {
        return '${diff.inHours}h ago';
      }
    } else {
      // After 48 hours: regular date format
      final month = dateTime.month.toString().padLeft(2, '0');
      final day = dateTime.day.toString().padLeft(2, '0');
      final year = dateTime.year;
      final hour = dateTime.hour.toString().padLeft(2, '0');
      final minute = dateTime.minute.toString().padLeft(2, '0');
      return '$month/$day/$year $hour:$minute';
    }
  }

  String _formatDuration(double seconds) {
    final duration = Duration(seconds: seconds.toInt());
    final minutes = duration.inMinutes;
    final remainingSeconds = duration.inSeconds % 60;
    return '${minutes}:${remainingSeconds.toString().padLeft(2, '0')}';
  }

  Future<int> _getFileSize(String path) async {
    try {
      final file = File(path);
      return await file.length();
    } catch (e) {
      return 0;
    }
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<List<Checkpoint>> _filterExistingRecordings(
      List<Checkpoint> checkpoints) async {
    final results = await Future.wait(
      checkpoints.map((c) async {
        if (c.audioFilePath == null) {
          debugPrint(
              '💿 [RECORDINGS_OVERLAY] Checkpoint ${c.id} has no audio path');
          return null;
        }
        final resolved = await LocalAudioPath.resolve(c.audioFilePath!);
        if (resolved == null) {
          debugPrint(
              '💿 [RECORDINGS_OVERLAY] Audio file not found: ${c.audioFilePath}');
          return null;
        }
        await File(resolved).length();
        final updated = resolved == c.audioFilePath
            ? c
            : c.copyWith(audioFilePath: resolved);
        return updated;
      }),
    );
    final filtered = results.whereType<Checkpoint>().toList();
    return filtered;
  }
}

Rect? _resolveRectInDialog(GlobalKey targetKey, GlobalKey dialogKey) {
  final targetCtx = targetKey.currentContext;
  final dialogCtx = dialogKey.currentContext;
  if (targetCtx == null || dialogCtx == null) return null;
  try {
    final targetObj = targetCtx.findRenderObject();
    final dialogObj = dialogCtx.findRenderObject();
    if (targetObj is! RenderBox || dialogObj is! RenderBox) return null;
    if (!targetObj.attached || !dialogObj.attached || !targetObj.hasSize) {
      return null;
    }
    final targetGlobal = targetObj.localToGlobal(Offset.zero);
    final dialogGlobal = dialogObj.localToGlobal(Offset.zero);
    final topLeft = targetGlobal - dialogGlobal;
    return topLeft & targetObj.size;
  } catch (_) {
    return null;
  }
}

Offset _resolveArrowTarget({
  required Offset from,
  required Rect targetRect,
  required double edgePadding,
}) {
  final center = targetRect.center;
  final towardsText = from - center;
  if (towardsText.distanceSquared < 0.0001) return center;

  final halfW = targetRect.width / 2;
  final halfH = targetRect.height / 2;
  final scaleX = towardsText.dx.abs() < 0.0001
      ? double.infinity
      : halfW / towardsText.dx.abs();
  final scaleY = towardsText.dy.abs() < 0.0001
      ? double.infinity
      : halfH / towardsText.dy.abs();
  final scale = scaleX < scaleY ? scaleX : scaleY;
  final edgePoint = Offset(
    center.dx + towardsText.dx * scale,
    center.dy + towardsText.dy * scale,
  );
  final toCenter = center - edgePoint;
  final len = toCenter.distance;
  if (len < 0.0001) return edgePoint;
  final inset = edgePadding.clamp(0.0, 12.0).toDouble();
  return Offset(
    edgePoint.dx + (toCenter.dx / len) * inset,
    edgePoint.dy + (toCenter.dy / len) * inset,
  );
}

class _TakesTutorialPointersPainter extends CustomPainter {
  final Offset start;
  final List<Offset> targets;
  final Color color;

  _TakesTutorialPointersPainter({
    required this.start,
    required this.targets,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;

    for (final end in targets) {
      canvas.drawLine(start, end, linePaint);
      final direction = end - start;
      final angle = direction.direction;
      const arrowLength = 9.0;
      const arrowSpread = 0.58;
      final arrowPath = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(
          end.dx - arrowLength * cos(angle - arrowSpread),
          end.dy - arrowLength * sin(angle - arrowSpread),
        )
        ..moveTo(end.dx, end.dy)
        ..lineTo(
          end.dx - arrowLength * cos(angle + arrowSpread),
          end.dy - arrowLength * sin(angle + arrowSpread),
        );
      canvas.drawPath(arrowPath, linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _TakesTutorialPointersPainter oldDelegate) {
    return oldDelegate.start != start ||
        oldDelegate.targets != targets ||
        oldDelegate.color != color;
  }
}

class _TutorialSpotlightPainter extends CustomPainter {
  final List<Rect> targetRects;
  final Color scrimColor;

  _TutorialSpotlightPainter({
    required this.targetRects,
    required this.scrimColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final overlayPath = Path()..addRect(Offset.zero & size);
    for (final rect in targetRects) {
      final expanded = rect.inflate(6.0);
      overlayPath.addRRect(
        RRect.fromRectAndRadius(expanded, const Radius.circular(8)),
      );
    }
    overlayPath.fillType = PathFillType.evenOdd;
    canvas.drawPath(
      overlayPath,
      Paint()
        ..color = scrimColor
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(covariant _TutorialSpotlightPainter oldDelegate) {
    return oldDelegate.targetRects != targetRects ||
        oldDelegate.scrimColor != scrimColor;
  }
}

class _TakesTutorialTargetPulsePainter extends CustomPainter {
  final List<Rect> targetRects;
  final Color color;
  final double intensity;

  _TakesTutorialTargetPulsePainter({
    required this.targetRects,
    required this.color,
    required this.intensity,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final t = intensity.clamp(0.0, 1.0);
    for (final rect in targetRects) {
      final expanded = rect.inflate(2.0 + (2.0 * t));
      final rrect = RRect.fromRectAndRadius(expanded, const Radius.circular(8));
      final fill = Paint()
        ..style = PaintingStyle.fill
        ..color = color.withOpacity(0.08 + (0.14 * t));
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = color.withOpacity(0.35 + (0.45 * t));
      final glow = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.0 + (2.0 * t)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5)
        ..color = color.withOpacity(0.16 + (0.12 * t));

      canvas.drawRRect(rrect, glow);
      canvas.drawRRect(rrect, fill);
      canvas.drawRRect(rrect, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _TakesTutorialTargetPulsePainter oldDelegate) {
    return oldDelegate.targetRects != targetRects ||
        oldDelegate.color != color ||
        oldDelegate.intensity != intensity;
  }
}
