import 'package:flutter/material.dart';
import '../../../utils/app_colors.dart';

enum SequencerBodyOverlayMenuType {
  sectionSettings,
  sectionCreation,
  recording,
  sampleBrowser,
}

class SequencerBodyOverlayMenu extends StatelessWidget {
  final SequencerBodyOverlayMenuType type;
  final Widget child;

  const SequencerBodyOverlayMenu({
    super.key,
    required this.type,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final Color backgroundColor = switch (type) {
      // Section settings keeps slight transparency
      SequencerBodyOverlayMenuType.sectionSettings => AppColors.of(context).sequencerPageBackground.withOpacity(0.7),
      SequencerBodyOverlayMenuType.sectionCreation => AppColors.of(context).sequencerPageBackground,
      SequencerBodyOverlayMenuType.recording => AppColors.of(context).sequencerPageBackground.withOpacity(0.7),
      // Sample browser should be fully opaque to prevent grid bleed-through
      SequencerBodyOverlayMenuType.sampleBrowser => AppColors.of(context).sequencerPageBackground,
    };

    return Container(
      color: backgroundColor,
      child: child,
    );
  }
} 