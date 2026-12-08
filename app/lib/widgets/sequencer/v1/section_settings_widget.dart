import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../utils/app_colors.dart';
import 'package:provider/provider.dart';
import '../../../state/app_state.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/playback.dart';
import '../../tutorial_pulse_widget.dart';

class SectionSettingsWidget extends StatefulWidget {
  final VoidCallback closeAction;
  final bool showCloseButton;

  const SectionSettingsWidget({
    super.key,
    required this.closeAction,
    this.showCloseButton = false,
  });

  @override
  State<SectionSettingsWidget> createState() => _SectionSettingsWidgetState();
}

class _SectionSettingsWidgetState extends State<SectionSettingsWidget> {
  // Simple variables for main layout areas (same as sound settings template)
  double _headerButtonsHeight = 0.45;     // 45% for header buttons area
  double _sliderTileHeightPercent = 0.50; // 50% for slider tile area
  double _spacingHeight = 0.02;           // 2% for spacing between areas

  @override
  Widget build(BuildContext context) {
    return Consumer2<TableState, PlaybackState>(
      builder: (context, tableState, playbackState, child) {
        final appState = context.watch<AppState>();
        return LayoutBuilder(
          builder: (context, constraints) {
            // Calculate responsive sizes based on available space - INHERIT from parent
            final panelHeight = constraints.maxHeight;
            
            // Padding & ratios
            final padding = panelHeight * 0.03;

            final innerHeight = panelHeight - padding * 2;
            final borderThickness = 1.0;
            final innerHeightAdj = innerHeight - borderThickness * 2;

            // Use the simple variables for layout calculations
            final headerHeight = innerHeightAdj * _headerButtonsHeight;

            final labelFontSize = (headerHeight * 0.25).clamp(8.0, 11.0);
            
            // Get current section index
            final int currentSection = tableState.uiSelectedSection;
            
            return Container(
              padding: EdgeInsets.all(padding),
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfaceBase,
                borderRadius: BorderRadius.circular(2), // Sharp corners
                border: Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 1,
                ),
                boxShadow: [
                  // Protruding effect
                  BoxShadow(
                    color: AppColors.of(context).sequencerShadow,
                    blurRadius: 3,
                    offset: const Offset(0, 2),
                  ),
                  BoxShadow(
                    color: AppColors.of(context).sequencerSurfaceRaised,
                    blurRadius: 1,
                    offset: const Offset(0, -1),
                  ),
                ],
              ),
              child: Column(
                children: [
                  // Header buttons area - controllable via _headerButtonsHeight
                  Expanded(
                    flex: (_headerButtonsHeight * 100).round(),
                    child: LayoutBuilder(
                      builder: (context, headerConstraints) {
                        return _buildScrollableHeader(
                          headerHeight,
                          labelFontSize,
                          headerConstraints.maxWidth,
                          currentSection,
                        );
                      },
                    ),
                  ),
                  
                  // Top spacer - controllable via _spacingHeight
                  Spacer(flex: (_spacingHeight * 100).round()),
                  
                  // Control tile area - controllable via _sliderTileHeightPercent
                  Expanded(
                    flex: (_sliderTileHeightPercent * 100).round(),
                    child: _buildLoopsControl(
                      playbackState,
                      currentSection,
                      padding,
                      appState,
                    ),
                  ),
                  
                  // Bottom spacer - controllable via _spacingHeight
                  Spacer(flex: (_spacingHeight * 100).round()),
                  
                  // Remaining space (auto-adjusts based on other areas)
                  Spacer(flex: ((1.0 - _headerButtonsHeight - _spacingHeight - _sliderTileHeightPercent - _spacingHeight) * 100).round().clamp(0, 100)),
                ],
              ),
            );
          },
        );
      },
    );
  }

  String _getContextLabel(int currentSection) {
    return 'Section ${currentSection + 1}';
  }

  Widget _buildScrollableHeader(double headerHeight, double labelFontSize, double availableWidth, int currentSection) {
    final chipHeight = headerHeight * 0.7;
    return Align(
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Context label tile showing which section is opened
            Padding(
              padding: EdgeInsets.only(right: availableWidth * 0.02),
              child: Container(
                width: availableWidth * 0.25, // 25% of available width
                height: chipHeight,
                padding: EdgeInsets.symmetric(
                  horizontal: availableWidth * 0.03,
                  vertical: headerHeight * 0.02,
                ),
                decoration: BoxDecoration(
                  color: AppColors.of(context).sequencerSurfaceBase,
                  borderRadius: BorderRadius.circular(2),
                  border: Border.all(color: AppColors.of(context).sequencerBorder, width: 1),
                ),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _getContextLabel(currentSection),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: AppColors.of(context).sequencerLightText,
                        fontSize: labelFontSize,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Same row as master VOL/BPM: mode chip to the right of context label
            Padding(
              padding: const EdgeInsets.only(right: 8.0),
              child: _buildLoopsModeLabelChip(chipHeight, labelFontSize),
            ),

            // Optional spacing before action buttons
            if (widget.showCloseButton)
              SizedBox(width: availableWidth * 0.04),
            
            // Close button (if enabled)
            if (widget.showCloseButton)
              SizedBox(
                width: availableWidth * 0.15, // 15% of available width
                child: GestureDetector(
                  onTap: widget.closeAction,
                  child: Container(
                    height: headerHeight * 0.7,
                    decoration: BoxDecoration(
                      color: AppColors.of(context).sequencerSurfacePressed,
                      borderRadius: BorderRadius.circular(2),
                      border: Border.all(
                        color: AppColors.of(context).sequencerBorder,
                        width: 0.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.of(context).sequencerShadow,
                          blurRadius: 1,
                          offset: const Offset(0, 0.5),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Icon(
                        Icons.close,
                        color: AppColors.of(context).sequencerLightText,
                        size: headerHeight * 0.35,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Same visual language as [SoundSettingsWidget._buildSettingsButton] when selected (VOL/BPM).
  Widget _buildLoopsModeLabelChip(double height, double fontSize) {
    return SizedBox(
      width: 80,
      height: height,
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.of(context).sequencerAccent,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(
            color: AppColors.of(context).sequencerBorder,
            width: 0.5,
          ),
          boxShadow: [
            BoxShadow(
              color: AppColors.of(context).sequencerShadow,
              blurRadius: 1.5,
              offset: const Offset(0, 1),
            ),
            BoxShadow(
              color: AppColors.of(context).sequencerSurfaceRaised,
              blurRadius: 0.5,
              offset: const Offset(0, -0.5),
            ),
          ],
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              'LOOPS',
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: AppColors.of(context).sequencerPageBackground,
                fontSize: fontSize,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoopsControl(
    PlaybackState playbackState,
    int currentSection,
    double padding,
    AppState appState,
  ) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: padding * 0.3, vertical: padding * 0.15),
      decoration: BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.of(context).sequencerShadow,
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: AppColors.of(context).sequencerSurfaceRaised,
            blurRadius: 1,
            offset: const Offset(0, -0.5),
          ),
        ],
      ),
      child: Builder(
        builder: (context) {
          // Get loops for the UI selected section (not necessarily the playing section)
          // Watch both currentSectionNotifier and currentSectionLoopsNumNotifier to update when section changes or loops change
          return ValueListenableBuilder<int>(
            valueListenable: playbackState.currentSectionNotifier,
            builder: (context, _, __) {
              return ValueListenableBuilder<int>(
                valueListenable: playbackState.currentSectionLoopsNumNotifier,
                builder: (context, __, ___) {
                  final loopCount = playbackState.getSectionLoopsNum(currentSection);
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      final maxH = constraints.maxHeight;
                      // Two arrows, the count and both gaps occupy 2.9 units.
                      final availableHeight = math.max(
                        0.0,
                        math.min(maxH - (padding * 0.3),
                            constraints.maxWidth / 2.9),
                      );
                      final buttonSize = availableHeight * 0.75;
                      final counterWidth = availableHeight * 0.80;
                      final counterHeight = availableHeight * 0.75;
                      final spacing = availableHeight * 0.3;

                      return Center(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildArrowButton(
                              context,
                              icon: Icons.chevron_left,
                              onTap: () {
                                if (!appState.canInteractWithTutorialTarget(
                                    TutorialInteractionTarget
                                        .sectionLoopsControl)) {
                                  return;
                                }
                                if (loopCount >
                                    PlaybackState.minLoopsPerSection) {
                                  playbackState.setSectionLoopsNum(
                                      currentSection, loopCount - 1);
                                  HapticFeedback.lightImpact();
                                }
                              },
                              enabled: loopCount >
                                  PlaybackState.minLoopsPerSection,
                              size: buttonSize,
                            ),
                            SizedBox(width: spacing),
                            Container(
                              width: counterWidth,
                              height: counterHeight,
                              decoration: BoxDecoration(
                                color: AppColors.of(context).sequencerSurfacePressed,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Center(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    '$loopCount',
                                    maxLines: 1,
                                    style: TextStyle(
                                      color: AppColors.of(context).sequencerAccent,
                                      fontSize: counterHeight * 0.75,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            SizedBox(width: spacing),
                            _buildArrowButton(
                              context,
                              icon: Icons.chevron_right,
                              onTap: () {
                                if (!appState.canInteractWithTutorialTarget(
                                    TutorialInteractionTarget
                                        .sectionLoopsControl)) {
                                  return;
                                }
                                if (loopCount <
                                    PlaybackState.maxLoopsPerSection) {
                                  playbackState.setSectionLoopsNum(
                                      currentSection, loopCount + 1);
                                  HapticFeedback.lightImpact();
                                }
                              },
                              enabled: loopCount <
                                  PlaybackState.maxLoopsPerSection,
                              size: buttonSize,
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildArrowButton(BuildContext context, {
    Key? key,
    required IconData icon,
    required VoidCallback onTap,
    required bool enabled,
    required double size,
    bool pulseHighlight = false,
  }) {
    final colors = AppColors.of(context);
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onTap : null,
      child: TutorialPulseWidget(
        enabled: pulseHighlight,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: enabled 
                ? AppColors.of(context).sequencerSurfaceRaised
                : AppColors.of(context).sequencerSurfacePressed,
            borderRadius: BorderRadius.circular(4),
            boxShadow: enabled ? [
              BoxShadow(
                color: AppColors.of(context).sequencerShadow,
                blurRadius: 2,
                offset: const Offset(0, 1),
              ),
            ] : null,
          ),
          child: Center(
            child: Icon(
              icon,
              color: enabled 
                  ? AppColors.of(context).sequencerAccent
                  : colors.isScore ? colors.sequencerLightText : colors.sequencerBorder,
              size: size * 0.70, // 70% of button size for bigger arrows
            ),
          ),
        ),
      ),
    );
  }
}

