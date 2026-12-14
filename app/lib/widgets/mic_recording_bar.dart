import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../state/sequencer/edit.dart';
import '../state/sequencer/mic_recording.dart';
import '../state/sequencer/playback.dart';
import '../utils/app_colors.dart';

class MicRecordingBar extends StatelessWidget {
  const MicRecordingBar({super.key});

  static const _modelLabels = {
    0: 'ENHANCED',
    1: 'ECHO ONLY',
    2: 'DTLN 512',
    3: 'VOCALS',
    4: 'DTLN → VOCALS',
    5: 'FILTER ONLY',
    6: 'FILTER → VOCALS',
    7: 'CALIBRATE → VOCALS',
    8: 'NKF',
    9: 'NKF → VOCALS',
  };

  @override
  Widget build(BuildContext context) {
    final mic = context.watch<MicRecordingState>();
    context.watch<EditState>();
    final playback = context.watch<PlaybackState>();
    return Material(
      color: AppColors.of(context).sequencerSurfaceRaised,
      elevation: 4,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            SizedBox(
              height: 36,
              child: TextButton.icon(
                onPressed: mic.preparing || mic.busy
                    ? null
                    : () {
                        if (mic.enabled) {
                          mic.disable();
                        } else {
                          mic.prepare();
                        }
                      },
                icon: Icon(mic.enabled ? Icons.mic : Icons.mic_none, size: 18),
                label: Text(
                    mic.preparing
                        ? 'SETUP…'
                        : mic.enabled
                            ? 'NEURAL MIC r11'
                            : 'MIC TEST r11',
                    style: const TextStyle(fontSize: 10)),
              ),
            ),
            Expanded(
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(
                      mic.calibrating
                          ? 'STAY QUIET · calibrating one loop · keep phone still'
                          : mic.recording
                              ? '${mic.model == 7 ? "SING NOW · " : ""}Recording ${mic.seconds.toStringAsFixed(1)}s · Stop to save'
                              : (mic.message ??
                                  'MIC TEST → select cell → Play records → Stop saves'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: AppColors.of(context).sequencerText, fontSize: 10)),
                  if (mic.enabled)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: LinearProgressIndicator(
                          value: (mic.level * 3).clamp(0.0, 1.0),
                          minHeight: 3,
                          color: mic.calibrating
                              ? Colors.amber
                              : mic.recording
                                  ? Colors.redAccent
                                  : Colors.green),
                    ),
                ])),
            const SizedBox(width: 6),
            SizedBox(
                height: 36,
                child: TextButton(
                  style: TextButton.styleFrom(
                      foregroundColor: mic.recording || mic.armed
                          ? Colors.redAccent
                          : AppColors.of(context).sequencerText),
                  onPressed: mic.enabled && !mic.busy ? mic.toggleArmed : null,
                  child: Text(
                      mic.calibrating
                          ? 'STAY QUIET'
                          : mic.recording
                              ? 'RECORDING'
                              : mic.busy
                                  ? 'CLEANING…'
                                  : mic.armed
                                      ? 'ARMED'
                                      : 'ARM MIC',
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.bold)),
                )),
          ]),
          if (mic.enabled || mic.phase == 8)
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              PopupMenuButton<int>(
                enabled: !mic.busy && !playback.isPlaying,
                tooltip: 'Voice cleanup model',
                initialValue: mic.model,
                onSelected: mic.setModel,
                itemBuilder: (_) => const <PopupMenuItem<int>>[
                  PopupMenuItem(
                      value: 9,
                      child: Text('NKF → Vocals · adaptive echo + vocals')),
                  PopupMenuItem(
                      value: 8, child: Text('NKF · adaptive echo test')),
                  PopupMenuItem(
                      value: 7,
                      child: Text('Calibrate → Vocals · one quiet loop')),
                  PopupMenuItem(
                      value: 6,
                      child: Text('Filter → Vocals · gentle subtraction')),
                  PopupMenuItem(
                      value: 5,
                      child: Text('Filter only · no voice suppression')),
                  PopupMenuItem(
                      value: 3, child: Text('Vocals · music stem separation')),
                  PopupMenuItem(
                      value: 4,
                      child: Text('DTLN → Vocals · two-stage cleanup')),
                  PopupMenuItem(
                      value: 2, child: Text('DTLN 512 · heavier model test')),
                  PopupMenuItem(
                      value: 1,
                      child: Text('Echo only · preserve voice (iOS 18+)')),
                  PopupMenuItem(
                      value: 0, child: Text('Enhanced · previous model')),
                ].where((entry) => mic.isModelAvailable(entry.value!)).toList(),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Text('${_modelLabels[mic.model] ?? 'ENHANCED'} ▾',
                      style: TextStyle(
                          fontSize: 10, color: AppColors.of(context).sequencerLightText)),
                ),
              ),
              PopupMenuButton<int>(
                enabled: !mic.busy && !playback.isPlaying,
                tooltip: 'Speaker level during recording',
                initialValue: mic.backingDb,
                onSelected: mic.setBackingDb,
                itemBuilder: (_) => const [
                  PopupMenuItem(value: -18, child: Text('Very quiet (−18 dB)')),
                  PopupMenuItem(value: -12, child: Text('Quiet (−12 dB)')),
                  PopupMenuItem(value: -6, child: Text('Quieter (−6 dB)')),
                  PopupMenuItem(value: 0, child: Text('Original level (0 dB)')),
                ],
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Text(
                    'REC BACKING ${mic.backingDb} dB ▾',
                    style: TextStyle(
                      fontSize: 10,
                      color: !mic.busy && !playback.isPlaying
                          ? AppColors.of(context).sequencerLightText
                          : AppColors.of(context).sequencerText.withValues(alpha: 0.5),
                    ),
                  ),
                ),
              ),
            ]),
        ]),
      ),
    );
  }
}
