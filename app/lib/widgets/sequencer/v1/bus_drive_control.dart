import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../state/sequencer/bus_drive.dart';
import '../../../state/sequencer/slider_overlay.dart';
import '../../../utils/app_colors.dart';
import 'generic_slider.dart';

class BusDriveControl extends StatelessWidget {
  final BusDriveSettings settings;
  final double height;
  final String contextLabel;
  final void Function(BusDriveSettings, bool commit) onChanged;

  const BusDriveControl({
    super.key,
    required this.settings,
    required this.height,
    required this.contextLabel,
    required this.onChanged,
  });

  BusDriveSettings _next(double value) =>
      BusDriveSettings.normalized(settings.gainDb, value);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
          color: AppColors.of(context).sequencerSurfaceRaised,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: AppColors.of(context).sequencerBorder, width: 1),
        ),
        child: GenericSlider(
          key: ValueKey('$contextLabel:distortion'),
          value: settings.distortion,
          min: 0,
          max: 1,
          divisions: 100,
          type: SliderType.distortion,
          onChanged: (value) => onChanged(_next(value), false),
          onChangeEnd: (value) => onChanged(_next(value), true),
          height: height,
          sliderOverlay: context.read<SliderOverlayState>(),
          contextLabel: contextLabel,
        ),
      );
}
