import 'dart:async';
import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../models/export_visual_metadata.dart';
import '../services/export/video_export_service.dart';
import '../utils/app_colors.dart';

/// Plays the same muxed result as Share → Video: take audio + attached visual via [VideoExportService].
Future<void> showExportVisualPreview(
  BuildContext context, {
  required ExportVisualMetadata visual,
  required String takeAudioPath,
  double? durationSeconds,
  VideoExportService? videoExport,
}) async {
  final visualFile = File(visual.path);
  if (!await visualFile.exists()) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Visual file is missing.')),
      );
    }
    return;
  }

  final audioFile = File(takeAudioPath);
  if (!await audioFile.exists()) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Audio file is missing.')),
      );
    }
    return;
  }

  if (!Platform.isIOS && !Platform.isAndroid) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Preview is available on iOS and Android.'),
        ),
      );
    }
    return;
  }

  if (!context.mounted) return;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(1.0),
          side: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
        ),
        content: Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: AppColors.of(context).sequencerAccent,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                'Preparing preview…',
                style: TextStyle(
                  color: AppColors.of(context).sequencerText,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  final service = videoExport ?? VideoExportService();
  String? outputPath;
  try {
    final source = PickedVideoVisualSource(
      path: visual.path,
      type: visual.type == ExportVisualType.photo
          ? VideoVisualSourceType.photo
          : VideoVisualSourceType.video,
    );
    outputPath = await service.exportVideo(
      audioPath: takeAudioPath,
      visualSource: source,
      targetDuration: durationSeconds == null
          ? null
          : Duration(milliseconds: (durationSeconds * 1000).round()),
    );
  } catch (e) {
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is StateError ? e.message : 'Could not build preview: $e',
          ),
        ),
      );
    }
    return;
  }

  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();

  await showDialog<void>(
    context: context,
    builder: (ctx) => _MuxedVideoPreviewDialog(
      path: outputPath!,
    ),
  );

  Future<void>.delayed(const Duration(seconds: 3), () async {
    try {
      final f = File(outputPath!);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  });
}

class _MuxedVideoPreviewDialog extends StatefulWidget {
  const _MuxedVideoPreviewDialog({required this.path});

  final String path;

  @override
  State<_MuxedVideoPreviewDialog> createState() =>
      _MuxedVideoPreviewDialogState();
}

class _MuxedVideoPreviewDialogState extends State<_MuxedVideoPreviewDialog> {
  late final VideoPlayerController _controller;
  var _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.file(File(widget.path));
    _controller.initialize().then((_) {
      if (mounted) {
        setState(() {
          _ready = true;
        });
        unawaited(_controller.play());
      }
    }).catchError((Object e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
        });
      }
    });
    _controller.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _togglePlay() {
    if (!_controller.value.isInitialized) return;
    if (_controller.value.isPlaying) {
      _controller.pause();
    } else {
      _controller.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(1.0),
        side: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.95,
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(Icons.close, color: AppColors.of(context).sequencerText),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Could not play preview',
                  style: TextStyle(
                    color: AppColors.of(context).sequencerAccent,
                    fontSize: 14,
                  ),
                ),
              )
            else if (!_ready)
              Padding(
                padding: EdgeInsets.all(48),
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: AppColors.of(context).sequencerAccent,
                  ),
                ),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final mq = MediaQuery.sizeOf(context);
                  final boundW = min(
                    constraints.maxWidth,
                    mq.width * 0.92,
                  );
                  final rawAr = _controller.value.isInitialized
                      ? _controller.value.aspectRatio
                      : 16 / 9;
                  final ar = rawAr > 0 ? rawAr : 16 / 9;
                  final maxVideoH = mq.height * 0.62;
                  var dispW = boundW;
                  var dispH = dispW / ar;
                  if (dispH > maxVideoH) {
                    dispH = maxVideoH;
                    dispW = dispH * ar;
                  }
                  final videoSize = _controller.value.size;
                  final sourceW = videoSize.width > 0 ? videoSize.width : ar * 1000;
                  final sourceH = videoSize.height > 0 ? videoSize.height : 1000.0;
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: SizedBox(
                      width: dispW,
                      height: dispH,
                      child: ColoredBox(
                        color: Colors.black,
                        child: GestureDetector(
                          onTap: _togglePlay,
                          child: ClipRect(
                            child: FittedBox(
                              fit: BoxFit.contain,
                              child: SizedBox(
                                width: sourceW,
                                height: sourceH,
                                child: VideoPlayer(_controller),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            if (_ready && _error == null) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Text(
                  'Tap video to play or pause',
                  style: TextStyle(
                    color: AppColors.of(context).sequencerLightText,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
