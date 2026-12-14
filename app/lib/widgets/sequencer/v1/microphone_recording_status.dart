import 'package:flutter/material.dart';

import '../../../utils/app_colors.dart';

/// Fits the existing cell controller tile, including on the smallest phones.
class MicrophoneRecordingStatus extends StatelessWidget {
  final String message;
  final double level;
  final bool recording;
  final bool calibrating;
  final bool processing;
  final double? processingProgress;

  const MicrophoneRecordingStatus({
    super.key,
    required this.message,
    required this.level,
    required this.recording,
    required this.calibrating,
    this.processing = false,
    this.processingProgress,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = calibrating
        ? (colors.isScore ? colors.sequencerAccent : Colors.amber)
        : recording
            ? (colors.isScore ? colors.sequencerRecordActive : Colors.redAccent)
            : colors.sequencerLightText;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: colors.softParameterWell ??
          BoxDecoration(
            color: colors.sequencerSurfaceRaised,
            borderRadius: colors.padRadius(),
            border: Border.all(color: colors.sequencerBorder, width: 0.5),
          ),
      child: LayoutBuilder(builder: (context, constraints) {
        return Row(
          children: [
            Icon(
                processing
                    ? Icons.hourglass_top
                    : recording
                        ? Icons.fiber_manual_record
                        : Icons.mic,
                color: processing ? colors.sequencerAccent : color,
                size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(message,
                          maxLines: constraints.maxHeight < 36 ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: colors.sequencerText, fontSize: 11)),
                    ),
                  ),
                  const SizedBox(height: 3),
                  LinearProgressIndicator(
                    value: processing
                        ? processingProgress?.clamp(0.0, 1.0)
                        : (level * 3).clamp(0.0, 1.0),
                    minHeight: 3,
                    color: processing ? colors.sequencerAccent : color,
                    backgroundColor: colors.sequencerSurfacePressed,
                  ),
                ],
              ),
            ),
          ],
        );
      }),
    );
  }
}
