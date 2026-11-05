import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../state/sequencer/bus_drive.dart';
import '../../../state/sequencer/slider_overlay.dart';
import '../../../utils/app_colors.dart';
import 'generic_slider.dart';

class BusDriveControl extends StatelessWidget {
  final bool gain;
  final BusDriveSettings settings;
  final double height;
  final String contextLabel;
  final void Function(BusDriveSettings, bool commit) onChanged;

  const BusDriveControl({
    super.key,
    required this.gain,
    required this.settings,
    required this.height,
    required this.contextLabel,
    required this.onChanged,
  });

  BusDriveSettings _next(double value) => BusDriveSettings.normalized(
      gain ? value : settings.gainDb, gain ? settings.distortion : value);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(
          color: AppColors.sequencerSurfaceRaised,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: AppColors.sequencerBorder, width: 1),
        ),
        child: GenericSlider(
          key: ValueKey('$contextLabel:${gain ? 'gain' : 'distortion'}'),
          value: gain ? settings.gainDb : settings.distortion,
          min: gain ? BusDriveSettings.minGainDb : 0,
          max: gain ? BusDriveSettings.maxGainDb : 1,
          divisions: gain ? 48 : 100,
          type: gain ? SliderType.gain : SliderType.distortion,
          onChanged: (value) => onChanged(_next(value), false),
          onChangeEnd: (value) => onChanged(_next(value), true),
          height: height,
          sliderOverlay: context.read<SliderOverlayState>(),
          contextLabel: contextLabel,
        ),
      );
}
