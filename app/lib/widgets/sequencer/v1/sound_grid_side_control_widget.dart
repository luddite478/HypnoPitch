import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// duplicate import removed
import 'package:provider/provider.dart';
import '../../../state/app_state.dart';
import '../../../state/sequencer/edit.dart';
import '../../../state/sequencer/section_settings.dart';
import '../../../state/sequencer/multitask_panel.dart';
import '../../../state/sequencer/undo_redo.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/playback.dart';
import '../../../utils/app_colors.dart';
import 'selection_outline.dart';

enum SideControlSide { left, right }

class SoundGridSideControlWidget extends StatelessWidget {
  final SideControlSide side;
  final VoidCallback? onOpenNavMenu;
  final ValueChanged<Rect>? onTrackMenu;
  final VoidCallback? onSettings;

  const SoundGridSideControlWidget({
    super.key,
    this.side = SideControlSide.left,
    this.onOpenNavMenu,
    this.onTrackMenu,
    this.onSettings,
  });

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final sectionSettings = context.watch<SectionSettingsState>();
    final multitaskPanel = context.watch<MultitaskPanelState>();
    final playbackState = context.watch<PlaybackState>();
    final undoRedo = context.watch<UndoRedoState>();
    final tableState = context.watch<TableState>();
    final openNavMenu = onOpenNavMenu;
    final colors = AppColors.of(context);
    final sectionMenuSelected =
        multitaskPanel.currentMode == MultitaskPanelMode.sectionSettings;
    final activeRailFill = colors.usesSoftPads
        ? colors.sequencerSelectedPad
        : colors.sequencerPrimaryButton;
    return Builder(
      builder: (context) {
        return LayoutBuilder(
          builder: (context, constraints) {
            // Calculate responsive button size based on available space
            final availableHeight = constraints.maxHeight;
            final availableWidth = constraints.maxWidth;
            
            final bool hideButtons = sectionSettings.isSectionCreationOpen || tableState.sectionsCount == 0;

            // Use 90% of available height for buttons, leaving small margins
            final buttonsAreaHeight = availableHeight * 0.9;
            // Right side: 3 buttons divided evenly
            final int buttonCount = 3;

            // Button width should use most of available width
            final buttonWidth = availableWidth * 0.8;

            // Right side only: divide height evenly
            final buttonSpacing = buttonsAreaHeight * 0.05;
            final buttonHeight = (buttonsAreaHeight - ((buttonCount - 1) * buttonSpacing)) / buttonCount;

            // Icon size: for right side based on buttonHeight, for left side based on buttonWidth (square)
            final iconSize = side == SideControlSide.left
                ? (buttonWidth * 0.5).clamp(12.0, 24.0)
                : (buttonHeight * 0.5).clamp(14.0, 28.0);
            
            return Container(
              width: availableWidth,
              height: availableHeight,
              decoration: BoxDecoration(
                color: AppColors.of(context).isScore ? AppColors.of(context).sequencerPageBackground : AppColors.of(context).sequencerSurfaceBase,
                borderRadius: BorderRadius.circular(2), // Sharp corners
                border: colors.usesSoftPads ? null : Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 0.5,
                ),
                boxShadow: AppColors.of(context).isScore ? null : [
                  // Protruding effect
                  BoxShadow(
                    color: AppColors.of(context).sequencerShadow,
                    blurRadius: 2,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: hideButtons
                  ? const SizedBox.shrink()
                  : side == SideControlSide.left
                  // ── Left side: Expanded layout — no overflow possible ─────────
                  ? Column(
                      children: [
                        if (colors.usesSoftPads && onTrackMenu != null)
                          SizedBox(
                            height: availableHeight.clamp(0.0, 44.0),
                            child: Builder(
                              builder: (buttonContext) => _railButton(
                                buttonContext,
                                key: const ValueKey('track-menu'),
                                width: availableWidth,
                                onPressed: () => _openTrackMenu(buttonContext),
                                child: Center(
                                  child: Semantics(
                                    label: 'Track menu',
                                    button: true,
                                    child: Container(
                                      width: 28,
                                      height: 28,
                                      decoration: BoxDecoration(
                                        color: colors.sequencerSurfaceRaised,
                                        borderRadius: colors.padRadius(),
                                      ),
                                      child: Icon(
                                        Icons.more_horiz,
                                        size: 17,
                                        color: colors.sequencerText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          )
                        else Expanded(
                          child: onTrackMenu != null
                              ? Builder(
                                  builder: (buttonContext) => _railButton(
                                    buttonContext,
                                    key: const ValueKey('track-menu'),
                                    width: buttonWidth,
                                    backgroundColor: const Color(0xFF80454A),
                                    onPressed: () => _openTrackMenu(buttonContext),
                                    child: const SizedBox.expand(),
                                  ),
                                )
                              : _buildSquareButton(context,
                            key: appState.activeTutorialStep ==
                                        TutorialStep.sequencerBackToPatternHint
                                ? appState.patternMenuButtonTutorialKey
                                : null,
                            size: buttonWidth,
                            icon: Icons.menu,
                            color: AppColors.of(context).sequencerLightText,
                            onPressed: openNavMenu != null &&
                                    appState.canInteractWithTutorialTarget(
                              TutorialInteractionTarget.patternMenuButton,
                            )
                                ? () {
                                    HapticFeedback.lightImpact();
                                    openNavMenu();
                                  }
                                : null,
                          ),
                        ),
                        const SizedBox(height: 3),
                        // Sequencer: section / loop / redo / undo
                        Expanded(child: _SectionControlButton(
                          key: appState.activeTutorialStep ==
                                      TutorialStep.sequencerSectionLoopsHint
                              ? appState.sectionSettingsButtonTutorialKey
                              : null,
                          size: buttonWidth,
                          sectionNumber: tableState.uiSelectedSection + 1,
                          selectedFill:
                              sectionMenuSelected ? activeRailFill : null,
                          onPressed: () {
                            if (!appState.canInteractWithTutorialTarget(
                                TutorialInteractionTarget.sectionSettingsButton)) {
                              return;
                            }
                            HapticFeedback.lightImpact();
                            if (sectionMenuSelected) {
                              multitaskPanel.showPlaceholder();
                            } else {
                              context.read<EditState>().clearSelection();
                              multitaskPanel.showSectionSettings();
                            }
                          },
                        )),
                        const SizedBox(height: 3),
                        Expanded(child: _buildSquareButton(context,
                          key: appState.activeTutorialStep ==
                                      TutorialStep.sequencerSongModeHint
                              ? appState.songModeButtonTutorialKey
                              : null,
                          size: buttonWidth,
                          icon: Icons.repeat,
                          color: playbackState.songModeNotifier.value == false ? Colors.white : AppColors.of(context).sequencerLightText,
                          backgroundColor: playbackState.songModeNotifier.value == false
                              ? activeRailFill
                              : null,
                          onPressed: appState.canInteractWithTutorialTarget(
                            TutorialInteractionTarget.songModeButton,
                          )
                              ? () {
                                  HapticFeedback.lightImpact();
                                  playbackState
                                      .setSongMode(!playbackState.songModeNotifier.value);
                                }
                              : null,
                        )),
                        const SizedBox(height: 3),
                        Expanded(child: _buildSquareButton(context,
                          key: appState.activeTutorialStep ==
                                      TutorialStep.sequencerUndoRedoHint
                              ? appState.redoButtonTutorialKey
                              : null,
                          size: buttonWidth,
                          icon: Icons.redo,
                          color: undoRedo.canRedo ? AppColors.of(context).sequencerAccent : AppColors.of(context).sequencerLightText,
                          onPressed: undoRedo.canRedo
                              ? () {
                                  if (!appState.canInteractWithTutorialTarget(
                                      TutorialInteractionTarget.redoButton)) {
                                    return;
                                  }
                                  HapticFeedback.lightImpact();
                                  undoRedo.redo();
                                  appState.markRedoAction();
                                }
                              : null,
                        )),
                        const SizedBox(height: 3),
                        Expanded(child: _buildSquareButton(context,
                          key: appState.activeTutorialStep ==
                                      TutorialStep.sequencerUndoRedoHint
                              ? appState.undoButtonTutorialKey
                              : null,
                          size: buttonWidth,
                          icon: Icons.undo,
                          color: undoRedo.canUndo ? AppColors.of(context).sequencerAccent : AppColors.of(context).sequencerLightText,
                          onPressed: undoRedo.canUndo
                              ? () {
                                  if (!appState.canInteractWithTutorialTarget(
                                      TutorialInteractionTarget.undoButton)) {
                                    return;
                                  }
                                  HapticFeedback.lightImpact();
                                  undoRedo.undo();
                                  appState.markUndoAction();
                                }
                              : null,
                        )),
                      ],
                    )
                  // ── Right side: original fixed-height layout ──────────────────
                  : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Right Side: Previous, Next, Redo
                  _buildSideControlButton(context,
                    width: buttonWidth,
                    height: buttonHeight,
                    iconSize: iconSize,
                    icon: Icons.chevron_left,
                    color: tableState.sectionsCount > 1 
                        ? AppColors.of(context).sequencerLightText
                        : AppColors.of(context).sequencerLightText.withOpacity(0.5),
                    onPressed: tableState.sectionsCount > 1 
                        ? (appState.isTutorialRunning
                            ? null
                            : () {
                                HapticFeedback.lightImpact();
                                final previous =
                                    tableState.uiSelectedSection - 1;
                                if (previous >= 0) {
                                  playbackState.selectSection(previous);
                                }
                              })
                        : null,
                    tooltip: tableState.sectionsCount > 1 
                        ? 'Previous Section (${tableState.uiSelectedSection + 1}/${tableState.sectionsCount})'
                        : 'Only 1 Section',
                  ),
                  SizedBox(height: buttonSpacing),
                  _buildSideControlButton(context,
                    width: buttonWidth,
                    height: buttonHeight,
                    iconSize: iconSize,
                    icon: Icons.chevron_right,
                    color: AppColors.of(context).sequencerLightText,
                    onPressed: appState.isTutorialRunning
                        ? null
                        : () {
                            HapticFeedback.lightImpact();
                            if (tableState.uiSelectedSection == tableState.sectionsCount - 1) {
                              sectionSettings.openSectionCreationOverlay();
                            } else {
                              playbackState.selectSection(
                                  tableState.uiSelectedSection + 1);
                            }
                          },
                    tooltip: tableState.uiSelectedSection == tableState.sectionsCount - 1 
                        ? 'New Section'
                        : 'Next Section (${tableState.uiSelectedSection + 2}/${tableState.sectionsCount})',
                  ),
                  SizedBox(height: buttonSpacing),
                  _buildSideControlButton(context,
                    width: buttonWidth,
                    height: buttonHeight,
                    iconSize: iconSize,
                    icon: Icons.redo,
                    color: undoRedo.canRedo ? AppColors.of(context).sequencerAccent : AppColors.of(context).sequencerLightText,
                    onPressed: undoRedo.canRedo &&
                            appState.canInteractWithTutorialTarget(
                              TutorialInteractionTarget.redoButton,
                            )
                        ? () {
                            HapticFeedback.lightImpact();
                            undoRedo.redo();
                          }
                        : null,
                    tooltip: undoRedo.canRedo ? 'Redo' : 'Nothing to Redo',
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _openTrackMenu(BuildContext buttonContext) {
    HapticFeedback.lightImpact();
    final box = buttonContext.findRenderObject() as RenderBox;
    onTrackMenu!(box.localToGlobal(Offset.zero) & box.size);
  }

  Widget _buildSideControlButton(BuildContext context, {
    required double width,
    required double height,
    required double iconSize,
    required IconData icon,
    required Color color,
    required VoidCallback? onPressed,
    required String tooltip,
    Color? backgroundColor,
  }) {
    final isEnabled = onPressed != null;
    
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: backgroundColor ?? (isEnabled 
            ? AppColors.of(context).sequencerSurfaceRaised
            : AppColors.of(context).sequencerSurfacePressed),
        borderRadius: BorderRadius.circular(2), // Sharp corners
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 0.5,
        ),
        boxShadow: isEnabled
            ? [
                // Protruding effect for enabled buttons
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
              ]
            : [
                // Recessed effect for disabled buttons
                BoxShadow(
                  color: AppColors.of(context).sequencerShadow,
                  blurRadius: 1,
                  offset: const Offset(0, 0.5),
                ),
              ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(2),
          child: Container(
            padding: EdgeInsets.zero,
            child: Center(
              child: Icon(
                icon,
                color: color,
                size: iconSize,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Left-side panel button: fixed width, fills available height via Expanded
  Widget _buildSquareButton(BuildContext context, {
    Key? key,
    required double size,
    required IconData icon,
    required Color color,
    required VoidCallback? onPressed,
    Color? backgroundColor,
  }) {
    final iconSize = (size * 0.5).clamp(12.0, 22.0);
    return _railButton(
      context,
      key: key,
      width: size,
      onPressed: onPressed,
      backgroundColor: backgroundColor,
      animatePress: icon != Icons.repeat,
      child: Center(child: Icon(icon,
          color: AppColors.of(context).isScore && backgroundColor != null
              ? AppColors.of(context).filledActionText : color,
          size: iconSize,
      )),
    );
  }
}

Widget _railButton(
  BuildContext context, {
  Key? key,
  required double width,
  required VoidCallback? onPressed,
  required Widget child,
  Color? backgroundColor,
  bool animatePress = true,
}) {
  final colors = AppColors.of(context);
  final radius = colors.padRadius();
  final enabled = onPressed != null;
  return Container(
    key: key,
    width: width,
    height: double.infinity,
    decoration: BoxDecoration(
      color: backgroundColor ??
          (colors.isScore
              ? Colors.transparent
              : enabled
                  ? colors.sequencerSurfaceRaised
                  : colors.sequencerSurfacePressed),
      borderRadius: radius,
      border: colors.usesSoftPads ? null : colors.isScore
          ? Border(bottom: BorderSide(color: colors.sequencerBorder))
          : Border.all(color: colors.sequencerBorder, width: 0.5),
      boxShadow: colors.isScore
          ? null
          : [BoxShadow(color: colors.sequencerShadow, blurRadius: 1.5,
              offset: const Offset(0, 1))],
    ),
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onPressed,
        borderRadius: radius,
        splashFactory: animatePress ? null : NoSplash.splashFactory,
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (!states.contains(WidgetState.pressed)) return null;
          return animatePress
              ? colors.sequencerAccent.withValues(alpha: 0.22)
              : Colors.transparent;
        }),
        child: child,
      ),
    ),
  );
}

class _SectionControlButton extends StatelessWidget {
  final double size;
  final int sectionNumber;
  final Color? selectedFill;
  final VoidCallback onPressed;

  const _SectionControlButton({
    super.key,
    required this.size,
    required this.sectionNumber,
    required this.selectedFill,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final playbackState = context.watch<PlaybackState>();
    final colors = AppColors.of(context);
    final selected = selectedFill != null;
    final selectedText = colors.isScore ? colors.filledActionText : Colors.white;

    final button = _railButton(
      context,
      width: size,
      onPressed: onPressed,
      backgroundColor: selectedFill,
      animatePress: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final halfH = (constraints.maxHeight - 1) / 2;
          final topFontSize = (halfH * 0.52).clamp(10.0, 22.0);
          final bottomFontSize =
              (halfH * 0.38).clamp(7.0, 16.0);
          final dividerColor =
              AppColors.of(context).sequencerBorder.withValues(alpha: 0.55);
          return Column(
            children: [
              Expanded(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 2),
                      child: Text(
                        '$sectionNumber',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        style: TextStyle(
                          color:
                              selected ? selectedText : colors.sequencerLightText,
                          fontSize: topFontSize,
                          fontWeight: colors.usesSoftPads ? FontWeight.w600 : FontWeight.w700,
                          fontFamily: colors.usesSoftPads ? 'Space Grotesk' : null,
                          height: 1.0,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (!colors.usesSoftPads)
                Container(
                  height: 1,
                  width: double.infinity,
                  color: dividerColor,
                ),
              Expanded(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 2),
                      child: ValueListenableBuilder<bool>(
                        valueListenable:
                            playbackState.songModeNotifier,
                        builder: (context, isSongMode, __) {
                          return ValueListenableBuilder<int>(
                            valueListenable: isSongMode
                                ? playbackState.currentSectionLoopNotifier
                                : playbackState.loopModePassNotifier,
                            builder:
                                (context, currentLoopZeroBased, __) {
                              return ValueListenableBuilder<int>(
                                valueListenable: playbackState
                                    .currentSectionLoopsNumNotifier,
                                builder: (context, totalLoops, ___) {
                                  final total = totalLoops.clamp(1, PlaybackState.maxLoopsPerSection);
                                  final displayCurrent = isSongMode
                                      ? (currentLoopZeroBased + 1).clamp(1, total)
                                      : currentLoopZeroBased % total + 1;
                                  final label = '$displayCurrent/$total';
                                  final color = selected
                                      ? selectedText
                                      : colors.usesSoftPads
                                          ? colors.sequencerLightText
                                          : Color.lerp(
                                              colors.menuErrorColor,
                                              colors.sequencerLightText,
                                              0.5,
                                            )!;
                                  return Text(
                                    label,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.visible,
                                    style: TextStyle(
                                      color: color,
                                      fontSize: colors.usesSoftPads ? 11 : bottomFontSize,
                                      fontFamily: colors.usesSoftPads ? colors.monoFamily : null,
                                      fontWeight: FontWeight.w600,
                                      height: 1.0,
                                      letterSpacing: 0.2,
                                    ),
                                  );
                                },
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    Widget face = button;
    if (selected) {
      face = colors.usesSoftPads
          ? CustomPaint(
              foregroundPainter: PewterSelectionPainter(
                radius: colors.padRadius().topLeft.x,
              ),
              child: button,
            )
          : DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(border: selectionOutlineBorder()),
              child: button,
            );
    }
    return Semantics(
      label: 'Section menu',
      button: true,
      selected: selected,
      child: face,
    );
  }
}
