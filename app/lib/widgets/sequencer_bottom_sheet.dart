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

  static ThemeData _sheetTheme(ThemeData base) {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.sequencerAccent,
      brightness: Brightness.dark,
    );
    return base.copyWith(
      canvasColor: AppColors.sequencerSurfaceRaised,
      scaffoldBackgroundColor: AppColors.sequencerSurfaceRaised,
      textTheme: base.textTheme.copyWith(
        titleLarge: const TextStyle(
          color: AppColors.sequencerText,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
        titleMedium: const TextStyle(
          color: AppColors.sequencerText,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: const TextStyle(
          color: AppColors.sequencerLightText,
          fontSize: 15,
          height: 1.35,
        ),
      ),
      colorScheme: scheme.copyWith(
        surface: AppColors.sequencerSurfaceRaised,
        onSurface: AppColors.sequencerText,
        onSurfaceVariant: AppColors.sequencerLightText,
        outline: AppColors.sequencerBorder,
        primary: AppColors.sequencerAccent,
        onPrimary: AppColors.sequencerText,
      ),
      listTileTheme: const ListTileThemeData(
        minVerticalPadding: 10,
        iconColor: AppColors.sequencerText,
        textColor: AppColors.sequencerText,
        selectedColor: AppColors.sequencerText,
        selectedTileColor: AppColors.sequencerSurfacePressed,
        titleTextStyle: TextStyle(
          color: AppColors.sequencerText,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.sequencerSurfaceRaised,
        dragHandleColor: AppColors.sequencerLightText,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(1)),
          side: BorderSide(color: AppColors.sequencerBorder, width: 0.5),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.sequencerText,
          iconColor: AppColors.sequencerText,
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
          side: const BorderSide(color: AppColors.sequencerBorder, width: 0.5),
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
      backgroundColor: AppColors.sequencerSurfaceRaised,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (sheetContext) {
        return Theme(
          data: _sheetTheme(base),
          child: builder(sheetContext),
        );
      },
    );
  }

  /// Small caps section label, aligned with library date headers / tab labels.
  static Widget sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            color: AppColors.sequencerLightText,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.9,
          ),
        ),
      ),
    );
  }
}
