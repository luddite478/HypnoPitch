import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../utils/app_colors.dart';
import '../../pattern_recordings_overlay.dart';

/// Recording choices for the selected cell, using the same frame as Takes.
class MicrophoneSampleSettingsOverlay extends StatelessWidget {
  final int model;
  final String? routeError;
  final bool wiredInput, wiredOutput, wiredInputAvailable, wiredOutputAvailable;
  final bool canChangeRoute;
  final ValueChanged<bool>? onInputChanged, onOutputChanged;
  final List<int> availableModels;
  final bool canChangeModel;
  final ValueChanged<int> onModelChanged;

  const MicrophoneSampleSettingsOverlay({
    super.key,
    required this.model,
    this.routeError,
    required this.availableModels,
    required this.canChangeModel,
    required this.onModelChanged,
    this.wiredInput = false,
    this.wiredOutput = false,
    this.wiredInputAvailable = false,
    this.wiredOutputAvailable = false,
    this.canChangeRoute = false,
    this.onInputChanged,
    this.onOutputChanged,
  });

  static const modelLabels = <int, String>{
    2: 'Echo canceling',
    9: 'Vocal separation',
    10: 'No processing',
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
              color: AppColors.of(context).sequencerSurfaceRaised,
              borderRadius: BorderRadius.circular(1),
              border: Border.all(color: AppColors.of(context).sequencerBorder, width: 0.5),
            ),
            child: Column(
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
                      Icon(Icons.mic,
                          color: AppColors.of(context).sequencerAccent, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Microphone settings',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: AppColors.of(context).sequencerText,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close microphone settings',
                        icon: Icon(Icons.close,
                            color: AppColors.of(context).sequencerText),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: _sectionLabel(context, 'VOICE ISOLATION', bottomPadding: 0),
                          ),
                          IconButton(
                            tooltip: 'About voice isolation',
                            iconSize: 16,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(Icons.info_outline,
                                color: AppColors.of(context).sequencerLightText),
                            onPressed: () => _showVoiceIsolationInfo(context),
                          ),
                        ],
                      ),
                      for (final entry in modelLabels.entries)
                        if (availableModels.contains(entry.key))
                          _choice(context,
                            label: entry.value,
                            selected: model == entry.key,
                            onTap: canChangeModel
                                ? () => onModelChanged(entry.key)
                                : null,
                          ),
                      const SizedBox(height: 20),
                      if (routeError != null)
                        Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(routeError!,
                                style: TextStyle(
                                    color: AppColors.of(context).sequencerText,
                                    fontSize: 13))),
                      _sectionLabel(context, 'INPUT'),
                      _choice(context,
                          label: 'Built-in microphone',
                          selected: !wiredInput,
                          onTap: canChangeRoute
                              ? () => onInputChanged?.call(false)
                              : null),
                      _choice(context,
                          label: wiredInputAvailable
                              ? 'Wired microphone'
                              : 'Wired microphone · not connected',
                          selected: wiredInput,
                          onTap: canChangeRoute && wiredInputAvailable
                              ? () => onInputChanged?.call(true)
                              : null),
                      const SizedBox(height: 20),
                      _sectionLabel(context, 'OUTPUT'),
                      _choice(context,
                          label: 'Speaker',
                          selected: !wiredOutput,
                          onTap: canChangeRoute
                              ? () => onOutputChanged?.call(false)
                              : null),
                      _choice(context,
                          label: wiredOutputAvailable
                              ? 'Wired headphones'
                              : 'Wired headphones · not connected',
                          selected: wiredOutput,
                          onTap: canChangeRoute && wiredOutputAvailable
                              ? () => onOutputChanged?.call(true)
                              : null),
                      const SizedBox(height: 12),
                      Text(
                          'Bluetooth headphones are not supported currently.',
                          style: TextStyle(
                              color: AppColors.of(context).sequencerLightText,
                              fontSize: 12)),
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

  void _showVoiceIsolationInfo(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
        title: Text('Voice isolation',
            style: TextStyle(color: AppColors.of(context).sequencerText)),
        content: Text(
          'Echo canceling works best for reducing sound from your speakers. '
          'Vocal separation can bring out your voice, but other vocals playing '
          'nearby can leak into the new track. Choose No processing to record '
          'the sounds around you.',
          style: TextStyle(color: AppColors.of(context).sequencerText),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text('Done',
                style: TextStyle(color: AppColors.of(context).sequencerText)),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String label, {double bottomPadding = 8}) => Padding(
        padding: EdgeInsets.only(bottom: bottomPadding),
        child: Text(label,
            style: TextStyle(
              color: AppColors.of(context).sequencerLightText,
              fontWeight: FontWeight.w600,
              fontSize: 11,
              letterSpacing: 0.8,
            )),
      );

  Widget _choice(BuildContext context, {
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
                ? AppColors.of(context).sequencerSurfacePressed
                : AppColors.of(context).sequencerSurfaceBase,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(2),
              side: BorderSide(
                color: selected
                    ? AppColors.of(context).sequencerAccent
                    : AppColors.of(context).sequencerBorder,
                width: 0.5,
              ),
            ),
            child: ListTile(
              dense: true,
              title: Text(label,
                  style: TextStyle(
                      color: AppColors.of(context).sequencerText, fontSize: 14)),
              trailing: selected
                  ? Icon(Icons.check,
                      size: 18, color: AppColors.of(context).sequencerLightText)
                  : null,
              onTap: onTap,
            ),
          ),
        ),
      );
}
