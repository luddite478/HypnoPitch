import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/app_colors.dart';

enum AppThemeChoice {
  classic('classic', 'Classic'),
  charcoalScore('charcoal_score', 'Charcoal Score');

  const AppThemeChoice(this.storageValue, this.label);

  final String storageValue;
  final String label;
}

class AppThemeState extends ChangeNotifier {
  AppThemeState(this._preferences, [this._choice = AppThemeChoice.classic]);

  static const preferenceKey = 'hypnopitch.appearance';
  final SharedPreferencesAsync _preferences;
  AppThemeChoice _choice;
  bool _saving = false;
  AppThemeChoice get choice => _choice;
  bool get saving => _saving;

  static Future<AppThemeState> load(
      {SharedPreferencesAsync? preferences}) async {
    final store = preferences ?? SharedPreferencesAsync();
    try {
      final value = await store.getString(preferenceKey);
      final choice = AppThemeChoice.values.firstWhere(
        (choice) => choice.storageValue == value,
        orElse: () => AppThemeChoice.classic,
      );
      return AppThemeState(store, choice);
    } catch (_) {
      return AppThemeState(store);
    }
  }

  Future<bool> select(AppThemeChoice next) async {
    if (_saving || _choice == next) return true;
    _saving = true;
    notifyListeners();
    try {
      await _preferences.setString(preferenceKey, next.storageValue);
      _choice = next;
      return true;
    } catch (_) {
      return false;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }
}

final classicTheme = ThemeData(
  colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
  useMaterial3: true,
  extensions: const [AppAppearance.classic],
);

final charcoalScoreTheme = _buildScoreTheme(AppAppearance.score);
final softPadScoreTheme = _buildScoreTheme(AppAppearance.softPadScore);

ThemeData _buildScoreTheme(AppAppearance appearance) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFFC8C8C4),
    brightness: Brightness.dark,
  ).copyWith(
    primary: appearance.sequencerAccent,
    onPrimary: appearance.sequencerOnAccent,
    primaryContainer: appearance.sequencerSurfaceRaised,
    onPrimaryContainer: appearance.sequencerText,
    secondary: appearance.sequencerLightText,
    surface: appearance.sequencerPageBackground,
    surfaceContainerLowest: appearance.sequencerPageBackground,
    surfaceContainerLow: appearance.sequencerCellEmpty,
    surfaceContainer: appearance.sequencerSurfaceBase,
    surfaceContainerHigh: appearance.sequencerSurfaceRaised,
    onSurface: appearance.sequencerText,
    onSurfaceVariant: appearance.sequencerLightText,
    outline: appearance.sequencerLightText,
    outlineVariant: appearance.sequencerBorder,
    error: appearance.menuErrorColor,
  );
  final theme = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: 'Geist',
    scaffoldBackgroundColor: scheme.surface,
    extensions: [appearance],
    cardTheme: CardThemeData(
      color: scheme.surfaceContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
    ),
  );
  return theme.copyWith(
    dialogTheme: appearance.usesSoftPads
        ? DialogThemeData(
            backgroundColor: scheme.surface,
            surfaceTintColor: Colors.transparent,
            shadowColor: Colors.black.withValues(alpha: .55),
            elevation: 8,
            shape: RoundedRectangleBorder(
              borderRadius: appearance.panelRadius(),
              side: BorderSide(color: scheme.outlineVariant),
            ),
            titleTextStyle: theme.textTheme.titleMedium?.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
            contentTextStyle: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          )
        : null,
    filledButtonTheme: appearance.usesSoftPads
        ? FilledButtonThemeData(
            style: FilledButton.styleFrom(
              backgroundColor: appearance.sequencerSelectedPad,
              foregroundColor: scheme.onSurface,
              disabledBackgroundColor: appearance.sequencerInactivePad,
              disabledForegroundColor: scheme.onSurfaceVariant,
              shape:
                  RoundedRectangleBorder(borderRadius: appearance.padRadius()),
            ),
          )
        : null,
    textButtonTheme: appearance.usesSoftPads
        ? TextButtonThemeData(
            style: TextButton.styleFrom(
              foregroundColor: scheme.onSurface,
              shape:
                  RoundedRectangleBorder(borderRadius: appearance.padRadius()),
            ),
          )
        : null,
    textTheme: theme.textTheme.copyWith(
      headlineLarge:
          theme.textTheme.headlineLarge?.copyWith(fontFamily: 'Space Grotesk'),
      headlineMedium:
          theme.textTheme.headlineMedium?.copyWith(fontFamily: 'Space Grotesk'),
      headlineSmall:
          theme.textTheme.headlineSmall?.copyWith(fontFamily: 'Space Grotesk'),
      titleLarge:
          theme.textTheme.titleLarge?.copyWith(fontFamily: 'Space Grotesk'),
    ),
  );
}
