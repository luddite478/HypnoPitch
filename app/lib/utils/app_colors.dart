import 'package:flutter/material.dart';

/// Centralized color management for the HypnoPitch app
///
/// Contains two main color palettes:
/// 1. Sequencer colors - Dark theme for sequencer screens and widgets
/// 2. Menu colors - Black-white/dark-light gray theme for menu screens
class AppColors {
  static AppAppearance of(BuildContext context) =>
      Theme.of(context).extension<AppAppearance>() ?? AppAppearance.classic;

  // Sequencer colors - dark theme for music production interface
  static const Color sequencerPageBackground =
      Color(0xFF3A3A3A); // Dark gray background
  static const Color sequencerSurfaceBase =
      Color(0xFF4A4A47); // Gray-beige base surface
  static const Color sequencerSurfaceRaised =
      Color(0xFF525250); // Protruding surface color
  static const Color sequencerSurfacePressed =
      Color(0xFF424240); // Pressed/active surface
  static const Color sequencerText =
      Color(0xFFE8E6E0); // Light text for contrast
  static const Color sequencerLightText = Color(0xFFB8B6B0); // Muted light text
  static const Color sequencerAccent =
      Color(0xFF8B7355); // Brown accent for highlights
  static const Color sequencerMicColumnTint = Color(0xFF96A8FF);
  static const Color sequencerControlGroup = Color(0xFF5E5E58);
  static const Color sequencerMajorControl = sequencerSurfaceRaised;
  static const Color sequencerMajorControlText = sequencerText;
  static const Color sequencerMajorControlBorder = sequencerBorder;
  static const Color sequencerBorder = Color(0xFF5A5A57); // Subtle borders
  static const Color sequencerShadow =
      Color(0xFF2A2A2A); // Dark shadows for depth
  static const Color sequencerCellEmpty = Color.fromARGB(
      255, 67, 67, 64); // Empty grid cells (matches pattern preview)
  static const Color sequencerCellEmptyAlternate =
      Color.fromARGB(255, 70, 70, 67); // Same as cellEmpty for consistency
  static const Color sequencerCellFilled =
      Color(0xFF5C5A55); // Filled grid cells
  static const Color sequencerSecondaryButton =
      Color(0xFF6A6A67); // Grayed out secondary buttons
  static const Color sequencerSecondaryButtonAlt =
      Color(0xFF5A5A57); // Alternative secondary button
  static const Color sequencerPrimaryButton =
      Color(0xFF9B8365); // Lighter main action button
  static const Color sequencerActionIdle = Color(0xFFD3D3D3);
  static const Color sequencerActionIdleText = Color(0xFF3A3A3A);
  static const Color sequencerActionIdleBorder = Color(0xFFBDBDBD);
  static const Color sequencerRecordArmed = Color(0xFF7D4141);
  static const Color sequencerRecordActive = Color(0xFFC62828);
  static const Color tutorialPulseColor = Color.fromARGB(
      255, 65, 185, 255); // Shared tutorial pulse/highlight color
  static const Color tutorialArrowColor =
      Color.fromARGB(235, 32, 13, 173); // Shared tutorial arrow color
  static const Color tutorialTextOverlayColor = Color.fromARGB(
      235, 78, 58, 228); // Shared tutorial text-card background color

  // Selection visuals
  static const Color sequencerSelectionBorder =
      Color(0xFFFFFFFF); // White border for selected items

  // Icon backgrounds
  static const Color sequencerIconBackground =
      Color(0xFF545454); // Background for FAB and icons

  // Menu colors - black-white/dark-light gray theme for navigation and content screens
  static const Color menuPageBackground =
      Color(0xFFF8F8F8); // Light gray background
  static const Color menuEntryBackground =
      Color(0xFFFFFFFF); // White entry background
  static const Color menuText = Color(0xFF1A1A1A); // Dark gray/black text
  static const Color menuLightText = Color(0xFF666666); // Medium gray text
  static const Color menuBorder = Color(0xFFE0E0E0); // Light gray border
  static const Color menuOnlineIndicator = Color(0xFF4CAF50); // Green indicator
  static const Color menuOnlineIndicatorActive =
      Color(0xFF7629C3); // Purple for active/online states
  static const Color menuErrorColor = Color(0xFFDC2626); // Red for errors

  // Button colors for menu screens
  static const Color menuPrimaryButton =
      Color(0xFF1A1A1A); // Dark primary button
  static const Color menuPrimaryButtonText =
      Color(0xFFFFFFFF); // White text on dark button
  static const Color menuSecondaryButton =
      Color(0xFFFFFFFF); // White secondary button
  static const Color menuSecondaryButtonText =
      Color(0xFF1A1A1A); // Dark text on light button
  static const Color menuSecondaryButtonBorder =
      Color(0xFF1A1A1A); // Dark border for secondary button

  // Legacy button colors for gradual migration
  static const Color menuButtonBackground =
      Color(0xFFF0F0F0); // Light gray for subtle buttons
  static const Color menuButtonBorder =
      Color(0xFFD0D0D0); // Gray border for subtle buttons

  // Checkpoint-specific colors
  static const Color menuCheckpointBackground =
      Color(0xFFF5F5F5); // Checkpoint cards
  static const Color menuCurrentUserCheckpoint =
      Color(0xFFEEEEEE); // Current user checkpoints

  // Sample Bank Colors - Vibrant Diverse Palette (26 unique colors for bank slots 0–25)
  // High color diversity with vibrant saturation across full spectrum
  static const List<Color> sampleBankPalette = [
    Color(0xFF8B3A28), // A - Burnt Sienna
    Color(0xFF2A6B4A), // B - Emerald
    Color(0xFFB54A28), // C - Rust Orange
    Color(0xFF2A4A7B), // D - Royal Blue
    Color(0xFF8B8B28), // E - Golden Olive
    Color(0xFF8B2A5A), // F - Burgundy
    Color(0xFF2A6B8B), // G - Teal
    Color(0xFF4A8B2A), // H - Lime Green
    Color(0xFFA53A3A), // I - Crimson
    Color(0xFF2A8B6B), // J - Jade
    Color(0xFF6B2A8B), // K - Purple
    Color(0xFF3A6B3A), // L - Forest Green
    Color(0xFFB56B2A), // M - Amber
    Color(0xFF2A5A7B), // N - Ocean Blue
    Color(0xFFC59B3A), // O - Gold
    Color(0xFF4A3A8B), // P - Indigo
    Color(0xFF2A7B7B), // Q - Cyan
    Color(0xFF8B3A7B), // R - Orchid
    Color(0xFF6B8B2A), // S - Chartreuse
    Color(0xFF2A5A3A), // T - Deep Green
    Color(0xFFB55A3A), // U - Terracotta
    Color(0xFF3A4A8B), // V - Sapphire
    Color(0xFF6B4A8B), // W - Violet
    Color(0xFF2A8B5A), // X - Sea Green
    Color(0xFFB58B3A), // Y - Honey
    Color(0xFF3A6B6B), // Z - Seafoam
  ];
}

/// The editor has visual roles beyond Material's color scheme.
@immutable
class AppAppearance extends ThemeExtension<AppAppearance> {
  const AppAppearance._(this.isScore, {this.usesSoftPads = false});

  static const classic = AppAppearance._(false);
  static const score = AppAppearance._(true);
  static const softPadScore = AppAppearance._(true, usesSoftPads: true);
  final bool isScore;
  final bool usesSoftPads;

  double get scoreRailWidth => usesSoftPads ? 34 : 31;
  double get scoreRailGap => usesSoftPads ? 0 : 3;
  double get scoreGutterWidth => usesSoftPads ? 24 : 28;
  double get scoreGridSidePadding => 6;
  double get scoreColumnGap => 4;
  double get scoreRowHeight => 32;
  double get scoreRowGap => 8;
  double get scoreEditHeight => usesSoftPads ? 56 : 60;
  double get scoreTransportHeight => usesSoftPads ? 52 : 56;
  double get scorePanelHeight => 104;

  Color get filledActionText => isScore ? sequencerActionIdleText : sequencerText;
  Color get sequencerOnAccent =>
      isScore ? const Color(0xFF1A1A18) : sequencerPageBackground;
  Color get sequencerInactivePad => usesSoftPads
      ? sequencerCellEmpty
      : sequencerSurfaceRaised;
  Color get sequencerSelectedPad => usesSoftPads
      ? sequencerSurfaceRaised
      : sequencerAccent;
  Color get sequencerPadText =>
      usesSoftPads ? sequencerLightText : sequencerText;
  BorderRadius padRadius([double previous = 2]) =>
      BorderRadius.circular(usesSoftPads ? 6 : previous);
  BorderRadius panelRadius([double previous = 2]) =>
      BorderRadius.circular(usesSoftPads ? 10 : previous);
  BoxDecoration? get softParameterWell => usesSoftPads
      ? BoxDecoration(color: sequencerInactivePad, borderRadius: padRadius())
      : null;

  Color get scoreFooter => const Color(0xFF282828);
  Color get scoreFooterText => const Color(0xFFB8B8B4);
  Color get scoreEventText => const Color(0xFFF4F1F5);
  String? get monoFamily => isScore ? 'Geist Mono' : null;

  Color eventFill(Color identity, {double volume = 1.0}) {
    if (!isScore) return identity;
    return _scoreEventShade(_scoreEventPigment(identity), _eventLevel(volume));
  }

  /// Fade the sample's tint toward the quiet side of the stereo field.
  /// Centered events use the flat fill at the same volume.
  LinearGradient? scoreEventPanGradient(
    Color identity, {
    required double volume,
    required double pan,
  }) {
    // A negative pan value means the cell uses the default center position.
    if (!isScore || !pan.isFinite || pan < 0 || pan == 0.5) return null;
    final level = _eventLevel(volume);
    if (level == 0) return null;

    final bias = pan.clamp(0.0, 1.0) * 2 - 1;
    final strength = bias.abs();
    final pigment = _scoreEventPigment(identity);
    const fullPanAttenuation = [1.0, 0.95, 0.40, 0.38];
    return LinearGradient(
      begin: bias < 0 ? Alignment.centerLeft : Alignment.centerRight,
      end: bias < 0 ? Alignment.centerRight : Alignment.centerLeft,
      stops: const [0.0, 0.42, 0.58, 1.0],
      colors: [
        for (final attenuation in fullPanAttenuation)
          _scoreEventShade(pigment, level * (1 - strength * (1 - attenuation))),
      ],
    );
  }

  double _eventLevel(double volume) =>
      volume.isFinite ? volume.clamp(0.0, 1.0) : 1.0;

  Color _scoreEventPigment(Color identity) {
    final hsl = HSLColor.fromColor(identity);
    return hsl
        .withSaturation(hsl.saturation.clamp(0.08, 0.23))
        .withLightness(usesSoftPads ? 0.36 : 0.35)
        .toColor();
  }

  Color _scoreEventShade(Color pigment, double level) =>
      Color.alphaBlend(pigment.withValues(alpha: level), sequencerCellEmpty);

  @override
  AppAppearance copyWith({bool? isScore}) => AppAppearance._(
        isScore ?? this.isScore,
        usesSoftPads: (isScore ?? this.isScore) && usesSoftPads,
      );

  @override
  AppAppearance lerp(covariant AppAppearance? other, double t) =>
      t < 0.5 ? this : other ?? this;

  Color get sequencerPageBackground =>
      isScore ? const Color(0xFF222222) : AppColors.sequencerPageBackground;
  Color get sequencerSurfaceBase => usesSoftPads
      ? sequencerCellEmpty
      : isScore ? const Color(0xFF282828) : AppColors.sequencerSurfaceBase;
  Color get sequencerSurfaceRaised =>
      usesSoftPads ? const Color(0xFF2E2E2E)
          : isScore ? const Color(0xFF2D2D2D) : AppColors.sequencerSurfaceRaised;
  Color get sequencerSurfacePressed =>
      isScore ? const Color(0xFF353535) : AppColors.sequencerSurfacePressed;
  Color get sequencerText =>
      isScore ? const Color(0xFFD6D6D2) : AppColors.sequencerText;
  Color get sequencerLightText =>
      isScore ? const Color(0xFF989894) : AppColors.sequencerLightText;
  Color get sequencerAccent =>
      isScore ? const Color(0xFFC8C8C4) : AppColors.sequencerAccent;
  Color get sequencerMicColumnTint => AppColors.sequencerMicColumnTint;
  Color get sequencerControlGroup => usesSoftPads
      ? sequencerCellEmpty
      : isScore ? const Color(0xFF353535) : AppColors.sequencerControlGroup;
  Color get sequencerMajorControl =>
      usesSoftPads ? sequencerInactivePad
          : isScore ? const Color(0xFF2D2D2D) : AppColors.sequencerMajorControl;
  Color get sequencerMajorControlText =>
      usesSoftPads ? sequencerLightText
          : isScore ? const Color(0xFFD6D6D2) : AppColors.sequencerMajorControlText;
  Color get sequencerMajorControlBorder =>
      usesSoftPads ? Colors.transparent
          : isScore ? const Color(0xFF353535) : AppColors.sequencerMajorControlBorder;
  Color get sequencerBorder =>
      isScore ? const Color(0xFF353535) : AppColors.sequencerBorder;
  Color get sequencerShadow =>
      isScore ? Colors.transparent : AppColors.sequencerShadow;
  Color get sequencerCellEmpty =>
      isScore ? const Color(0xFF252525) : AppColors.sequencerCellEmpty;
  Color get sequencerCellEmptyAlternate =>
      isScore ? const Color(0xFF252525) : AppColors.sequencerCellEmptyAlternate;
  Color get sequencerCellFilled =>
      isScore ? const Color(0xFF353535) : AppColors.sequencerCellFilled;
  Color get sequencerSecondaryButton =>
      isScore ? const Color(0xFF696965) : AppColors.sequencerSecondaryButton;
  Color get sequencerSecondaryButtonAlt =>
      isScore ? const Color(0xFF989894) : AppColors.sequencerSecondaryButtonAlt;
  Color get sequencerPrimaryButton =>
      isScore ? const Color(0xFFC8C8C4) : AppColors.sequencerPrimaryButton;
  Color get sequencerActionIdle => usesSoftPads ? sequencerSelectedPad
      : isScore ? const Color(0xFFC8C8C4) : AppColors.sequencerActionIdle;
  Color get sequencerActionIdleText =>
      usesSoftPads ? sequencerText
          : isScore ? const Color(0xFF1A1A18) : AppColors.sequencerActionIdleText;
  Color get sequencerActionIdleBorder =>
      usesSoftPads ? Colors.transparent
          : isScore ? const Color(0xFF696965) : AppColors.sequencerActionIdleBorder;
  Color get sequencerRecordArmed =>
      isScore ? const Color(0xFF9A3434) : AppColors.sequencerRecordArmed;
  Color get sequencerRecordActive =>
      isScore ? const Color(0xFFD66666) : AppColors.sequencerRecordActive;
  Color get tutorialPulseColor => AppColors.tutorialPulseColor;
  Color get tutorialArrowColor => AppColors.tutorialArrowColor;
  Color get tutorialTextOverlayColor => AppColors.tutorialTextOverlayColor;
  Color get sequencerSelectionBorder =>
      isScore ? const Color(0xFFC8C8C4) : AppColors.sequencerSelectionBorder;
  Color get sequencerIconBackground =>
      isScore ? const Color(0xFF2D2D2D) : AppColors.sequencerIconBackground;
  Color get menuPageBackground =>
      isScore ? const Color(0xFF222222) : AppColors.menuPageBackground;
  Color get menuEntryBackground =>
      isScore ? const Color(0xFF282828) : AppColors.menuEntryBackground;
  Color get menuText => isScore ? const Color(0xFFD6D6D2) : AppColors.menuText;
  Color get menuLightText =>
      isScore ? const Color(0xFF989894) : AppColors.menuLightText;
  Color get menuBorder =>
      isScore ? const Color(0xFF353535) : AppColors.menuBorder;
  Color get menuOnlineIndicator => AppColors.menuOnlineIndicator;
  Color get menuOnlineIndicatorActive => AppColors.menuOnlineIndicatorActive;
  Color get menuErrorColor =>
      isScore ? const Color(0xFFD66666) : AppColors.menuErrorColor;
  Color get menuPrimaryButton =>
      isScore ? const Color(0xFFC8C8C4) : AppColors.menuPrimaryButton;
  Color get menuPrimaryButtonText =>
      isScore ? const Color(0xFF1A1A18) : AppColors.menuPrimaryButtonText;
  Color get menuSecondaryButton =>
      isScore ? const Color(0xFF282828) : AppColors.menuSecondaryButton;
  Color get menuSecondaryButtonText =>
      isScore ? const Color(0xFFD6D6D2) : AppColors.menuSecondaryButtonText;
  Color get menuSecondaryButtonBorder =>
      isScore ? const Color(0xFFC8C8C4) : AppColors.menuSecondaryButtonBorder;
  Color get menuButtonBackground =>
      isScore ? const Color(0xFF2D2D2D) : AppColors.menuButtonBackground;
  Color get menuButtonBorder =>
      isScore ? const Color(0xFF353535) : AppColors.menuButtonBorder;
  Color get menuCheckpointBackground =>
      isScore ? const Color(0xFF282828) : AppColors.menuCheckpointBackground;
  Color get menuCurrentUserCheckpoint =>
      isScore ? const Color(0xFF2D2D2D) : AppColors.menuCurrentUserCheckpoint;
}
