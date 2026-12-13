import 'package:flutter/material.dart';
import '../../../state/sequencer/recording_waveform.dart';
import '../../../utils/app_colors.dart';
import '../../../utils/sample_offset_calculator.dart';

/// UI controls for adjusting sample offset timing
///
/// Provides nudge buttons for fine-tuning sample start position
/// with millisecond precision. Shows current offset in ms and frames.
class OffsetControlsWidget extends StatelessWidget {
  final RecordingWaveformState waveformState;
  final int layer;
  final int section;

  const OffsetControlsWidget({
    Key? key,
    required this.waveformState,
    required this.layer,
    required this.section,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final mutedText =
        colors.usesSoftPads ? colors.sequencerLightText : Colors.grey[600];
    final valueText =
        colors.usesSoftPads ? colors.sequencerText : Colors.orange;
    return ListenableBuilder(
      listenable: waveformState,
      builder: (context, _) {
        final offsetFrames = waveformState.getOffset(layer, section);
        final offsetMs =
            SampleOffsetCalculator.framesToTime(offsetFrames).inMilliseconds;

        return Container(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Sample Offset',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                'Adjust the timing of when the sample starts playing',
                style: TextStyle(fontSize: 12, color: mutedText),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.usesSoftPads
                      ? colors.sequencerSurfaceBase
                      : Colors.grey[900],
                  borderRadius: colors.panelRadius(8),
                ),
                child: Column(
                  children: [
                    Text(
                      '${offsetMs > 0 ? '+' : ''}${offsetMs}ms',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: valueText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$offsetFrames frames @ 48kHz',
                      style: TextStyle(
                          fontSize: 12,
                          color: colors.usesSoftPads
                              ? mutedText
                              : Colors.grey[500]),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Nudge:',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _offsetButton(colors, '◀◀◀', -100),
                  _offsetButton(colors, '◀◀', -10),
                  _offsetButton(colors, '◀', -1),
                  _offsetButton(colors, 'RESET', 0),
                  _offsetButton(colors, '▶', 1),
                  _offsetButton(colors, '▶▶', 10),
                  _offsetButton(colors, '▶▶▶', 100),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final label in [
                    '-100ms',
                    '-10ms',
                    '-1ms',
                    '0',
                    '+1ms',
                    '+10ms',
                    '+100ms'
                  ])
                    Text(label,
                        style: TextStyle(fontSize: 10, color: mutedText)),
                ],
              ),
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 8),
              Text(
                'Info',
                style: TextStyle(
                    fontSize: 12,
                    color: colors.usesSoftPads ? mutedText : Colors.grey[500]),
              ),
              const SizedBox(height: 4),
              Text(
                '• Positive values delay the sample\n'
                '• Negative values start the sample earlier\n'
                '• Precision: 1 frame = 0.02ms @ 48kHz',
                style: TextStyle(fontSize: 11, color: mutedText),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _offsetButton(AppAppearance colors, String label, int deltaMs) {
    final isReset = deltaMs == 0;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: ElevatedButton(
          onPressed: isReset
              ? () => waveformState.setOffset(layer, section, 0)
              : () => waveformState.nudgeOffset(layer, section, deltaMs),
          style: ElevatedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 12),
            backgroundColor: colors.usesSoftPads
                ? colors.sequencerSurfaceRaised
                : isReset
                    ? Colors.orange
                    : Colors.grey[800],
            foregroundColor: colors.usesSoftPads ? colors.sequencerText : null,
            elevation: colors.usesSoftPads ? 0 : null,
            shape: colors.usesSoftPads
                ? RoundedRectangleBorder(borderRadius: colors.padRadius())
                : null,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label,
                style: TextStyle(
                  fontSize: isReset ? 12 : 14,
                  fontWeight: FontWeight.bold,
                )),
          ),
        ),
      ),
    );
  }
}
