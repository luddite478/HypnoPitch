import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../utils/app_colors.dart';
import '../../pattern_recordings_overlay.dart';

/// Recording choices for the selected cell, using the same frame as Takes.
class MicrophoneSampleSettingsOverlay extends StatelessWidget {
  final int model;
  final List<int> availableModels;
  final bool canChangeModel;
  final ValueChanged<int> onModelChanged;

  const MicrophoneSampleSettingsOverlay({
    super.key,
    required this.model,
    required this.availableModels,
    required this.canChangeModel,
    required this.onModelChanged,
  });

  static const modelLabels = <int, String>{
    2: 'DTLN 512',
    9: 'NKF → Vocals',
    0: 'Enhanced',
    1: 'Echo only',
    3: 'Vocals',
    4: 'DTLN → Vocals',
    5: 'Filter only',
    6: 'Filter → Vocals',
    7: 'Calibrate → Vocals',
    8: 'NKF',
  };

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.zero,
      child: LayoutBuilder(builder: (context, constraints) {
        return Center(
          child: Container(
            width: screen.width * PatternRecordingsOverlay.kDialogWidthFactor,
            height: math.min((screen.height * 0.8).clamp(400.0, 700.0),
                constraints.maxHeight),
            decoration: BoxDecoration(
              color: AppColors.sequencerSurfaceRaised,
              borderRadius: BorderRadius.circular(1),
              border: Border.all(color: AppColors.sequencerBorder, width: 0.5),
            ),
            child: Column(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  decoration: const BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                          color: AppColors.sequencerBorder, width: 0.5),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.mic,
                          color: AppColors.sequencerAccent, size: 20),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Microphone settings',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: AppColors.sequencerText,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close microphone settings',
                        icon: const Icon(Icons.close,
                            color: AppColors.sequencerText),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      _sectionLabel('VOICE ISOLATION'),
                      for (final entry in modelLabels.entries)
                        if (availableModels.contains(entry.key))
                          _choice(
                            label: entry.value,
                            selected: model == entry.key,
                            onTap: canChangeModel
                                ? () => onModelChanged(entry.key)
                                : null,
                          ),
                      if (!canChangeModel)
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: Text(
                            'Stop playback and wait for the take to finish to change the model.',
                            style: TextStyle(
                                color: AppColors.sequencerLightText,
                                fontSize: 12),
                          ),
                        ),
                      const SizedBox(height: 20),
                      _sectionLabel('INPUT'),
                      _choice(label: 'Built-in microphone', selected: true),
                      const SizedBox(height: 20),
                      _sectionLabel('OUTPUT'),
                      _choice(label: 'Phone speakers', selected: true),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  Widget _sectionLabel(String label) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(label,
            style: const TextStyle(
              color: AppColors.sequencerLightText,
              fontWeight: FontWeight.w600,
              fontSize: 11,
              letterSpacing: 0.8,
            )),
      );

  Widget _choice({
    required String label,
    required bool selected,
    VoidCallback? onTap,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Semantics(
          selected: selected,
          child: Material(
            color: selected
                ? AppColors.sequencerSurfacePressed
                : AppColors.sequencerSurfaceBase,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(2),
              side: BorderSide(
                color: selected
                    ? AppColors.sequencerAccent
                    : AppColors.sequencerBorder,
                width: 0.5,
              ),
            ),
            child: ListTile(
              dense: true,
              title: Text(label,
                  style: const TextStyle(
                      color: AppColors.sequencerText, fontSize: 14)),
              trailing: selected
                  ? const Icon(Icons.check,
                      size: 18, color: AppColors.sequencerLightText)
                  : null,
              onTap: onTap,
            ),
          ),
        ),
      );
}
