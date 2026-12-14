import 'package:flutter/material.dart';

import '../utils/app_colors.dart';

/// Sequencer-styled bottom sheet: same surface, border, and text colors as
/// [AlertDialog] usage in the sequencer (e.g. take delete confirmation).
class SequencerBottomSheet {
  SequencerBottomSheet._();

  static const RoundedRectangleBorder shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(1)),
    side: BorderSide(color: AppColors.sequencerBorder, width: 0.5),
  );

  static ThemeData _sheetTheme(BuildContext context, ThemeData base) {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.of(context).sequencerAccent,
      brightness: Brightness.dark,
    );
    return base.copyWith(
      canvasColor: AppColors.of(context).sequencerSurfaceRaised,
      scaffoldBackgroundColor: AppColors.of(context).sequencerSurfaceRaised,
      textTheme: base.textTheme.copyWith(
        titleLarge: TextStyle(
          color: AppColors.of(context).sequencerText,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
        titleMedium: TextStyle(
          color: AppColors.of(context).sequencerText,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(
          color: AppColors.of(context).sequencerLightText,
          fontSize: 15,
          height: 1.35,
        ),
      ),
      colorScheme: scheme.copyWith(
        surface: AppColors.of(context).sequencerSurfaceRaised,
        onSurface: AppColors.of(context).sequencerText,
        onSurfaceVariant: AppColors.of(context).sequencerLightText,
        outline: AppColors.of(context).sequencerBorder,
        primary: AppColors.of(context).sequencerAccent,
        onPrimary: AppColors.of(context).sequencerText,
      ),
      listTileTheme: ListTileThemeData(
        minVerticalPadding: 10,
        iconColor: AppColors.of(context).sequencerText,
        textColor: AppColors.of(context).sequencerText,
        selectedColor: AppColors.of(context).sequencerText,
        selectedTileColor: AppColors.of(context).sequencerSurfacePressed,
        titleTextStyle: TextStyle(
          color: AppColors.of(context).sequencerText,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
        dragHandleColor: AppColors.of(context).sequencerLightText,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(1)),
          side: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.of(context).sequencerText,
          iconColor: AppColors.of(context).sequencerText,
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
          side: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
        ),
      ),
    );
  }

  static Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool showDragHandle = true,
    bool isScrollControlled = false,
  }) {
    final base = Theme.of(context);
    return showModalBottomSheet<T>(
      context: context,
      showDragHandle: showDragHandle,
      isScrollControlled: isScrollControlled,
      backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
      shape: AppColors.of(context).isScore
          ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(6))
          : shape,
      clipBehavior: Clip.antiAlias,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (sheetContext) {
        return Theme(
          data: _sheetTheme(context, base),
          child: builder(sheetContext),
        );
      },
    );
  }

  /// Small caps section label, aligned with library date headers / tab labels.
  static Widget sectionLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          text.toUpperCase(),
          style: TextStyle(
            color: AppColors.of(context).sequencerLightText,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.9,
          ),
        ),
      ),
    );
  }
}
