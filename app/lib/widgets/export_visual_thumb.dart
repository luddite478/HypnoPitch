import 'dart:io';

import 'package:flutter/material.dart';

import '../models/export_visual_metadata.dart';
import '../utils/app_colors.dart';

/// Single tappable control for an attached export visual: clapper icon in a bordered button.
/// No thumbnail image and no secondary badge icons.
class ExportVisualClapperButton extends StatelessWidget {
  const ExportVisualClapperButton({
    super.key,
    required this.visual,
    required this.onPressed,
    this.width = 40,
    this.height = 36,
    this.iconSize = 22,
  });

  final ExportVisualMetadata? visual;
  final VoidCallback onPressed;
  final double width;
  final double height;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final current = visual;
    if (current == null) return const SizedBox.shrink();

    return FutureBuilder<bool>(
      future: File(current.path).exists(),
      builder: (context, snapshot) {
        if (!(snapshot.data ?? false)) {
          return const SizedBox.shrink();
        }
        return Material(
          color: AppColors.of(context).sequencerSurfacePressed,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: onPressed,
            child: Container(
              width: width,
              height: height,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 0.5,
                ),
              ),
              child: Icon(
                Icons.movie_creation,
                size: iconSize,
                color: AppColors.of(context).sequencerText,
              ),
            ),
          ),
        );
      },
    );
  }
}
