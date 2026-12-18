import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../../utils/app_colors.dart';
import '../../../config/feature_flags.dart';
import '../../../state/sequencer/edit.dart';
import '../../../state/sequencer/multitask_panel.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/sample_bank.dart';
import '../../../state/sequencer/ui_selection.dart';
import '../../../state/app_state.dart';
import '../../../ffi/table_bindings.dart' show CellData;
import '../../tutorial_pulse_widget.dart';

class EditButtonsWidget extends StatelessWidget {
  const EditButtonsWidget({super.key});

  // Percent-based sizing configuration for layouts
  static const double _v1ButtonSizePercent = 0.6; // of container height
  static const double _v1HorizontalPaddingPercent = 0.1; // of container height

  // V2 percent-based configuration
  static const double _v2ButtonHeightPercent = 0.7; // of container height
  static const double _v2RightPaddingPercent = 0.03; // of container width
  static const double _v2ButtonHorizontalPaddingPercent =
      0.035; // of container height
  static const double _v2ButtonSpacingPercent = 0.015; // of container width
  static const double _v2TextFontScale = 0.23; // of button height
  static const double _v2PerButtonWidthPercent = 0.162; // of container width

  @override
  Widget build(BuildContext context) {
    return Consumer4<TableState, EditState, SampleBankState, UiSelectionState>(
      builder: (context, tableState, editState, sampleBankState, uiSelection,
          child) {
        final appState = context.watch<AppState>();
        if (appState.activeTutorialStep == TutorialStep.sequencerSelectModeHint &&
            editState.selectedCells.length > 1) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            context.read<AppState>().verifyMultiSelectStep();
          });
        }
        if ((appState.activeTutorialStep ==
                    TutorialStep.sequencerJumpPasteHint ||
                appState.activeTutorialStep ==
                    TutorialStep.sequencerJumpValueTwoHint) &&
            editState.stepInsertSize == 2) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            context.read<AppState>().markJumpValueSetToTwo();
          });
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            final panelHeight = constraints.maxHeight;
            final panelWidth = constraints.maxWidth;

            final colors = AppColors.of(context);
            if (colors.isScore || tableState.uiEditButtonsLayoutMode ==
                EditButtonsLayoutMode.v2) {
              final pasteSection =
                  uiSelection.isSection ? uiSelection.selectedSection : null;
              final canPaste = pasteSection != null
                  ? tableState.canPasteSection(pasteSection)
                  : editState.hasClipboardData && editState.hasSelection;
              // V2: Text buttons, equal size via percents, right-aligned, with small inactive left chevron
              final buttonHeight = colors.isScore ? 48.0 :
                  (panelHeight * _v2ButtonHeightPercent).clamp(20.0, 64.0);
              final textFontSize = colors.isScore ? 11.0 :
                  (buttonHeight * _v2TextFontScale).clamp(10.0, 22.0);
              final buttonHPad =
                  (panelHeight * _v2ButtonHorizontalPaddingPercent)
                      .clamp(6.0, 18.0);
              final spacing = colors.isScore ? 6.0 :
                  (panelWidth * _v2ButtonSpacingPercent).clamp(4.0, 16.0);
              final inset = colors.scoreRailWidth + colors.scoreRailGap + 6;
              final buttonWidth = colors.isScore
                  ? ((panelWidth - inset - 6 - 4 * spacing) / 5).clamp(0.0, double.infinity)
                  : panelWidth * _v2PerButtonWidthPercent;

              return Container(
                padding:
                    EdgeInsets.only(right: colors.isScore ? 6 : panelWidth * _v2RightPaddingPercent),
                decoration: BoxDecoration(
                  color: colors.isScore ? colors.sequencerPageBackground : colors.sequencerSurfaceBase,
                  borderRadius: BorderRadius.circular(2),
                  border: colors.usesSoftPads ? null : colors.isScore ? Border(top: BorderSide(color: colors.sequencerBorder)) : Border.all(
                    color: AppColors.of(context).sequencerBorder,
                    width: 0.5,
                  ),
                  boxShadow: colors.isScore ? null : [
                    BoxShadow(
                      color: AppColors.of(context).sequencerShadow,
                      blurRadius: 2,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Spacer(),
                    SizedBox(
                      width: buttonWidth,
                      child: _buildTextActionButton(context,
                        key: appState.selectModeButtonTutorialKey,
                        label: 'SELECT',
                        height: buttonHeight,
                        fontSize: textFontSize,
                        enabled: appState.canInteractWithTutorialTarget(
                          TutorialInteractionTarget.selectModeButton,
                        ),
                        // Long press is handled outside [InkWell] so the platform
                        // long-press click sound is not played (haptics in callback).
                        suppressLongPressPlatformSound: true,
                        onPressed: () {
                          if (!appState.canInteractWithTutorialTarget(
                              TutorialInteractionTarget.selectModeButton)) {
                            return;
                          }
                          HapticFeedback.lightImpact();
                          final wasInSelectionMode = editState.isInSelectionMode;
                          final multitaskPanel =
                              Provider.of<MultitaskPanelState>(context,
                                  listen: false);
                          if (editState.isInSelectionMode) {
                            // Toggle off when SELECT is already active.
                            editState.toggleSelectionMode();
                            multitaskPanel.showPlaceholder();
                          } else {
                            // Single tap: enter selection mode only (no panel).
                            editState.toggleSelectionMode();
                          }
                          appState.completeSelectModeInfoStep();
                          if (wasInSelectionMode &&
                              !editState.isInSelectionMode) {
                            appState.verifyDisableSelectModeStep();
                          }
                        },
                        onLongPressed: () {
                          if (!appState.canInteractWithTutorialTarget(
                              TutorialInteractionTarget.selectModeButton)) {
                            return;
                          }
                          HapticFeedback.lightImpact();
                          final multitaskPanel =
                              Provider.of<MultitaskPanelState>(context,
                                  listen: false);
                          if (editState.isInSelectionMode) {
                            multitaskPanel.showSelectSettings();
                          } else {
                            editState.toggleSelectionMode();
                            multitaskPanel.showSelectSettings();
                          }
                          appState.completeSelectModeInfoStep();
                        },
                        isActive: editState.isInSelectionMode,
                        horizontalPadding: buttonHPad,
                      ),
                    ),
                    SizedBox(width: spacing),
                    SizedBox(
                      width: buttonWidth,
                      child: TutorialPulseWidget(
                        enabled: appState.activeTutorialStep ==
                                TutorialStep.sequencerJumpValueTwoHint,
                        borderRadius: BorderRadius.circular(2),
                        child: _JumpTextActionButton(
                          key: appState.jumpButtonTutorialKey,
                          label: 'JUMP ${editState.stepInsertSize}',
                          isActive: editState.isStepInsertMode,
                          height: buttonHeight,
                          fontSize: textFontSize,
                          horizontalPadding: buttonHPad,
                          enabled: appState.canInteractWithTutorialTarget(
                            TutorialInteractionTarget.jumpButton,
                          ),
                          onPressed: () {
                            if (!appState.canInteractWithTutorialTarget(
                                TutorialInteractionTarget.jumpButton)) {
                              return;
                            }
                            HapticFeedback.lightImpact();
                            final multitaskPanel =
                                Provider.of<MultitaskPanelState>(context,
                                    listen: false);
                            if (multitaskPanel.currentMode ==
                                MultitaskPanelMode.stepInsertSettings) {
                              multitaskPanel.showPlaceholder();
                              if (editState.isStepInsertMode) {
                                editState.toggleStepInsertMode();
                              }
                            } else {
                              if (!editState.isStepInsertMode) {
                                editState.toggleStepInsertMode();
                              }
                              multitaskPanel.showStepInsertSettings();
                            }
                            appState.markJumpAction();
                          },
                        ),
                      ),
                    ),
                    SizedBox(width: spacing),
                    SizedBox(
                      width: buttonWidth,
                      child: _buildTextActionButton(context,
                        key: appState.deleteButtonTutorialKey,
                        label: 'DEL',
                        height: buttonHeight,
                        fontSize: textFontSize,
                        enabled: editState.hasSelection ||
                            uiSelection.isSampleBank ||
                            uiSelection.isSection,
                        onPressed: (editState.hasSelection ||
                                uiSelection.isSampleBank ||
                                uiSelection.isSection)
                            ? () {
                                if (!appState.canInteractWithTutorialTarget(
                                    TutorialInteractionTarget.deleteButton)) {
                                  return;
                                }
                                HapticFeedback.lightImpact();
                                if (uiSelection.isSampleBank) {
                                  final slot = uiSelection.selectedSampleSlot ??
                                      sampleBankState.activeSlot;
                                  sampleBankState.unloadSample(slot);
                                  uiSelection.clear();
                                } else if (uiSelection.isSection) {
                                  _deleteSectionWithConfirmation(
                                      context, tableState, uiSelection);
                                } else {
                                  final selectedCellsAbs =
                                      editState.getSelectedAbsoluteCells();
                                  final micSlots = _micSlotsInCells(
                                      tableState, selectedCellsAbs);
                                  final hadSample = _absoluteCellsContainSamples(
                                    tableState,
                                    selectedCellsAbs,
                                  );
                                  editState.deleteCells();
                                  _releaseMicSlotsWithNoPlacements(
                                      sampleBankState, micSlots);
                                  final isDeleted = _absoluteCellsAreEmpty(
                                    tableState,
                                    selectedCellsAbs,
                                  );
                                  if (hadSample && isDeleted) {
                                    appState.verifyDeletionStep();
                                  }
                                }
                              }
                            : null,
                        isActive: false,
                        horizontalPadding: buttonHPad,
                      ),
                    ),
                    SizedBox(width: spacing),
                    SizedBox(
                      width: buttonWidth,
                      child: TutorialPulseWidget(
                        enabled: appState.activeTutorialStep ==
                                TutorialStep.sequencerJumpPasteHint &&
                            appState.showJumpCopyPointer,
                        borderRadius: BorderRadius.circular(2),
                        child: _buildTextActionButton(context,
                          key: appState.copyButtonTutorialKey,
                          label: 'COPY',
                          height: buttonHeight,
                          fontSize: textFontSize,
                          enabled:
                              editState.hasSelection || uiSelection.isSection,
                          onPressed:
                              (editState.hasSelection || uiSelection.isSection)
                                  ? () {
                                      if (!appState.canInteractWithTutorialTarget(
                                          TutorialInteractionTarget.copyButton)) {
                                        return;
                                      }
                                      HapticFeedback.lightImpact();
                                      if (uiSelection.isSection) {
                                        if (uiSelection.placingSectionCopy) {
                                          uiSelection.setSectionCopyPlacement(false);
                                          return;
                                        }
                                        tableState.copySectionToClipboard(
                                            uiSelection.selectedSection!);
                                        if (simpleSequencerUi) {
                                          uiSelection.setSectionCopyPlacement(true);
                                        }
                                      } else {
                                        editState.copyCells();
                                      }
                                      appState.markCopyAction();
                                      appState.markJumpValueCopyAction();
                                    }
                                  : null,
                          isActive: uiSelection.placingSectionCopy,
                          horizontalPadding: buttonHPad,
                        ),
                      ),
                    ),
                    SizedBox(width: spacing),
                    SizedBox(
                      width: buttonWidth,
                      child: TutorialPulseWidget(
                        enabled: appState.activeTutorialStep ==
                                TutorialStep.sequencerJumpPasteHint &&
                            appState.showJumpPastePointer,
                        borderRadius: BorderRadius.circular(2),
                        child: _buildTextActionButton(context,
                          key: appState.pasteButtonTutorialKey,
                          label: 'PASTE',
                          height: buttonHeight,
                          fontSize: textFontSize,
                          enabled: canPaste,
                          onPressed: canPaste
                              ? () {
                                  if (!appState.canInteractWithTutorialTarget(
                                      TutorialInteractionTarget.pasteButton)) {
                                    return;
                                  }
                                  if (pasteSection != null) {
                                    if (!tableState.pasteSection(pasteSection)) {
                                      ScaffoldMessenger.maybeOf(context)
                                          ?.showSnackBar(const SnackBar(
                                        content:
                                            Text('Could not replace the pattern.'),
                                      ));
                                      return;
                                    }
                                    uiSelection.setSectionCopyPlacement(false);
                                  } else {
                                    editState.pasteCells();
                                  }
                                  HapticFeedback.lightImpact();
                                  appState.markPasteAction();
                                  appState.markJumpValuePasteAction();
                                }
                              : null,
                          isActive: false,
                          horizontalPadding: buttonHPad,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            // V1: Keep as-is (icon buttons, evenly spaced)
            final buttonSize =
                (panelHeight * _v1ButtonSizePercent).clamp(20.0, 48.0);
            final iconSize = (buttonSize * 0.6).clamp(16.0, 32.0);

            return Container(
              padding: EdgeInsets.symmetric(
                  horizontal: panelHeight * _v1HorizontalPaddingPercent),
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfaceBase,
                borderRadius: BorderRadius.circular(2), // Sharp corners
                border: Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 0.5,
                ),
                boxShadow: [
                  // Protruding effect
                  BoxShadow(
                    color: AppColors.of(context).sequencerShadow,
                    blurRadius: 2,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _buildEditButton(context,
                    size: buttonSize,
                    iconSize: iconSize,
                    icon: editState.isInSelectionMode
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                    color: editState.isInSelectionMode
                        ? AppColors.of(context).sequencerAccent
                        : AppColors.of(context).sequencerLightText,
                    onPressed: appState.canInteractWithTutorialTarget(
                            TutorialInteractionTarget.selectModeButton)
                        ? () {
                            HapticFeedback.lightImpact();
                            editState.toggleSelectionMode();
                          }
                        : null,
                    tooltip: editState.isInSelectionMode
                        ? 'Exit Selection Mode'
                        : 'Enter Selection Mode',
                  ),
                  _buildStepInsertToggleButton(
                    size: buttonSize,
                    iconSize: iconSize,
                    editState: editState,
                    context: context,
                  ),
                  _buildEditButton(context,
                    size: buttonSize,
                    iconSize: iconSize,
                    icon: Icons.delete,
                    color: (editState.hasSelection ||
                            context.read<UiSelectionState>().isSampleBank)
                        ? AppColors.of(context).sequencerAccent.withOpacity(0.8)
                        : AppColors.of(context).sequencerLightText,
                    onPressed: (editState.hasSelection ||
                            context.read<UiSelectionState>().isSampleBank)
                        ? () {
                            if (!appState.canInteractWithTutorialTarget(
                                TutorialInteractionTarget.deleteButton)) {
                              return;
                            }
                            HapticFeedback.lightImpact();
                            final uiSel = context.read<UiSelectionState>();
                            final sb = context.read<SampleBankState>();
                            if (uiSel.isSampleBank) {
                              final slot =
                                  uiSel.selectedSampleSlot ?? sb.activeSlot;
                              sb.unloadSample(slot);
                              uiSel.clear();
                            } else {
                              final selectedCells =
                                  editState.getSelectedAbsoluteCells();
                              final micSlots = _micSlotsInCells(
                                  context.read<TableState>(), selectedCells);
                              editState.deleteCells();
                              _releaseMicSlotsWithNoPlacements(sb, micSlots);
                            }
                          }
                        : null,
                    tooltip: 'Delete Selected',
                  ),
                  _buildEditButton(context,
                    size: buttonSize,
                    iconSize: iconSize,
                    icon: Icons.copy,
                    color: editState.hasSelection
                        ? AppColors.of(context).sequencerAccent
                        : AppColors.of(context).sequencerLightText,
                    onPressed: editState.hasSelection
                        ? () {
                            if (!appState.canInteractWithTutorialTarget(
                                TutorialInteractionTarget.copyButton)) {
                              return;
                            }
                            HapticFeedback.lightImpact();
                            editState.copyCells();
                          }
                        : null,
                    tooltip: 'Copy Selected Cells',
                  ),
                  _buildEditButton(context,
                    size: buttonSize,
                    iconSize: iconSize,
                    icon: Icons.paste,
                    color: editState.hasClipboardData && editState.hasSelection
                        ? AppColors.of(context).sequencerAccent
                        : AppColors.of(context).sequencerLightText,
                    onPressed:
                        editState.hasClipboardData && editState.hasSelection
                            ? () {
                                if (!appState.canInteractWithTutorialTarget(
                                    TutorialInteractionTarget.pasteButton)) {
                                  return;
                                }
                                HapticFeedback.lightImpact();
                                editState.pasteCells();
                              }
                            : null,
                    tooltip: 'Paste to Selected Cells',
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildEditButton(BuildContext context, {
    required double size,
    required double iconSize,
    required IconData icon,
    required Color color,
    required VoidCallback? onPressed,
    required String tooltip,
  }) {
    final isEnabled = onPressed != null;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isEnabled
            ? AppColors.of(context).sequencerSurfaceRaised
            : AppColors.of(context).sequencerSurfacePressed,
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
            child: Icon(
              icon,
              color: color,
              size: iconSize,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStepInsertToggleButton({
    required double size,
    required double iconSize,
    required EditState editState,
    required BuildContext context,
  }) {
    final appState = context.read<AppState>();
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2), // Sharp corners
        border: Border.all(
          color: editState.isStepInsertMode
              ? AppColors.of(context).sequencerAccent
              : AppColors.of(context).sequencerBorder,
          width: editState.isStepInsertMode ? 1.0 : 0.5,
        ),
        boxShadow: [
          // Protruding effect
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
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            if (!appState.canInteractWithTutorialTarget(
                TutorialInteractionTarget.jumpButton)) {
              return;
            }
            HapticFeedback.lightImpact();
            editState.toggleStepInsertMode();
            // Open jump insert settings when toggled
            Provider.of<MultitaskPanelState>(context, listen: false)
                .showStepInsertSettings();
          },
          borderRadius: BorderRadius.circular(2),
          child: Container(
            padding: EdgeInsets.zero,
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    margin: const EdgeInsets.only(
                        top: 2), // Add 4 pixels top margin
                    child: Text(
                      '${editState.stepInsertSize}',
                      style: TextStyle(
                        color: editState.isStepInsertMode
                            ? AppColors.of(context).sequencerAccent
                            : AppColors.of(context).sequencerLightText,
                        fontSize: iconSize * 0.8,
                        fontWeight: FontWeight.w600,
                        height: 0.7,
                      ),
                    ),
                  ),
                  Transform.translate(
                    offset: const Offset(0, -2), // Move arrow up by 2 pixels
                    child: Icon(
                      Icons.keyboard_double_arrow_down,
                      color: editState.isStepInsertMode
                          ? AppColors.of(context).sequencerAccent
                          : AppColors.of(context).sequencerLightText,
                      size: iconSize * 0.8,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTextActionButton(BuildContext context, {
    Key? key,
    required String label,
    required double height,
    required double fontSize,
    required bool enabled,
    required VoidCallback? onPressed,
    VoidCallback? onLongPressed,
    /// When true and [onLongPressed] is set, long press is detected by an outer
    /// [GestureDetector] so [InkWell] does not emit the system long-press sound.
    bool suppressLongPressPlatformSound = false,
    required bool isActive,
    required double horizontalPadding,
  }) {
    final colors = AppColors.of(context);
    final backgroundColor = !enabled
        ? colors.sequencerSurfacePressed
        : isActive
            ? colors.sequencerSelectedPad
            : colors.sequencerSurfaceRaised;
    final textColor = !enabled
        ? colors.sequencerLightText.withValues(alpha: colors.usesSoftPads ? .55 : 1)
        : isActive
            ? (colors.isScore ? colors.filledActionText : colors.sequencerPageBackground)
            : colors.sequencerPadText;
    final paddedLabel = Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.visible,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: colors.usesSoftPads ? FontWeight.w500 : FontWeight.w700,
              color: textColor,
              letterSpacing: colors.usesSoftPads ? .3 : .8,
            ),
          ),
        ),
      ),
    );
    final inkWell = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onPressed : null,
        onLongPress: enabled &&
                onLongPressed != null &&
                !suppressLongPressPlatformSound
            ? onLongPressed
            : null,
        borderRadius: colors.padRadius(3),
        child: paddedLabel,
      ),
    );
    return Semantics(
      selected: isActive,
      child: Container(
        key: key,
        height: height,
        decoration: BoxDecoration(
          color: AppColors.of(context).isScore && (!isActive || !enabled)
              ? Colors.transparent : backgroundColor,
          borderRadius: colors.padRadius(3),
          border: AppColors.of(context).isScore ? null : Border.all(
            color: AppColors.of(context).sequencerBorder,
            width: 0.5,
          ),
          boxShadow: AppColors.of(context).isScore ? null : enabled
              ? [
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
                  BoxShadow(
                    color: AppColors.of(context).sequencerShadow,
                    blurRadius: 1,
                    offset: const Offset(0, 0.5),
                  ),
                ],
        ),
        child: suppressLongPressPlatformSound && onLongPressed != null
            ? GestureDetector(
                onLongPress:
                    enabled ? onLongPressed : null,
                behavior: HitTestBehavior.opaque,
                child: inkWell,
              )
            : inkWell,
      ),
    );
  }
}

Set<int> _micSlotsInCells(
  TableState table,
  Iterable<({int step, int col})> cells,
) {
  final slots = <int>{};
  for (final cell in cells) {
    final pointer = table.getCellPointer(cell.step, cell.col);
    if (pointer.address == 0) continue;
    final slot = CellData.fromPointer(pointer).sampleSlot;
    if (slot >= 0) slots.add(slot);
  }
  return slots;
}

void _releaseMicSlotsWithNoPlacements(
    SampleBankState samples, Iterable<int> slots) {
  // Native code verifies references across every section before evicting.
  // It retains the source file so an Undo can restore this project sample.
  for (final slot in slots) {
    samples.releaseUnusedMicSlot(slot);
  }
}

/// JUMP: neutral chrome always; [InkWell] ripple + short opacity blink on tap only.
class _JumpTextActionButton extends StatefulWidget {
  final String label;
  final bool isActive;
  final double height;
  final double fontSize;
  final double horizontalPadding;
  final bool enabled;
  final VoidCallback onPressed;

  const _JumpTextActionButton({
    super.key,
    required this.label,
    required this.isActive,
    required this.height,
    required this.fontSize,
    required this.horizontalPadding,
    required this.enabled,
    required this.onPressed,
  });

  @override
  State<_JumpTextActionButton> createState() => _JumpTextActionButtonState();
}

bool _absoluteCellsContainSamples(
  TableState tableState,
  List<({int step, int col})> selectedCellsAbs,
) {
  if (selectedCellsAbs.isEmpty) return false;
  for (final cell in selectedCellsAbs) {
    final ptr = tableState.getCellPointer(cell.step, cell.col);
    if (ptr.address == 0) continue;
    final cellData = CellData.fromPointer(ptr);
    if (cellData.isNotEmpty && cellData.sampleSlot >= 0) return true;
  }
  return false;
}

bool _absoluteCellsAreEmpty(
  TableState tableState,
  List<({int step, int col})> selectedCellsAbs,
) {
  if (selectedCellsAbs.isEmpty) return false;
  for (final cell in selectedCellsAbs) {
    final ptr = tableState.getCellPointer(cell.step, cell.col);
    if (ptr.address == 0) continue;
    final cellData = CellData.fromPointer(ptr);
    if (cellData.isNotEmpty && cellData.sampleSlot >= 0) return false;
  }
  return true;
}

class _JumpTextActionButtonState extends State<_JumpTextActionButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _tapBlinkController;
  late final Animation<double> _tapBlinkOpacity;

  @override
  void initState() {
    super.initState();
    _tapBlinkController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 480),
    );
    _tapBlinkOpacity = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.38), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 0.38, end: 1.0), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.48), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 0.48, end: 1.0), weight: 1),
    ]).animate(CurvedAnimation(
      parent: _tapBlinkController,
      curve: Curves.easeInOut,
    ));
  }

  @override
  void dispose() {
    _tapBlinkController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final active = colors.isScore && widget.enabled && widget.isActive;
    final backgroundColor = !widget.enabled
        ? AppColors.of(context).sequencerSurfacePressed
        : active ? colors.sequencerSelectedPad : colors.sequencerSurfaceRaised;
    final textColor = !widget.enabled
        ? colors.sequencerLightText.withValues(alpha: colors.usesSoftPads ? .55 : 1)
        : active ? colors.filledActionText : colors.sequencerPadText;

    return Container(
      height: widget.height,
      decoration: BoxDecoration(
        color: colors.isScore && !active ? Colors.transparent : backgroundColor,
        borderRadius: colors.padRadius(3),
        border: AppColors.of(context).isScore ? null : Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 0.5,
        ),
        boxShadow: AppColors.of(context).isScore ? null : widget.enabled
            ? [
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
          onTap: widget.enabled
              ? () {
                  widget.onPressed();
                  _tapBlinkController.forward(from: 0);
                }
              : null,
          borderRadius: colors.padRadius(3),
          child: AnimatedBuilder(
            animation: _tapBlinkController,
            builder: (context, __) {
              return Opacity(
                opacity: active ? 1 : _tapBlinkOpacity.value,
                child: Padding(
                  padding:
                      EdgeInsets.symmetric(horizontal: widget.horizontalPadding),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        style: TextStyle(
                          fontSize: widget.fontSize,
                          fontWeight: FontWeight.w700,
                          color: textColor,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

// Helper function for section deletion
void _deleteSectionWithConfirmation(
  BuildContext context,
  TableState tableState,
  UiSelectionState uiSelection,
) {
  final selectedSection = uiSelection.selectedSection;
  if (selectedSection == null) return;

  if (tableState.sectionsCount <= 1) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Cannot delete the last section'),
        backgroundColor: AppColors.of(context).sequencerAccent,
        duration: const Duration(seconds: 2),
      ),
    );
    return;
  }

  showDialog(
    context: context,
    barrierDismissible: true,
    barrierColor: AppColors.of(context).sequencerPageBackground.withOpacity(0.8),
    builder: (dialogContext) => _DeleteSectionDialog(
      sectionNumber: selectedSection + 1,
      onConfirm: () {
        tableState.deleteSection(selectedSection, undoRecord: true);
        tableState.syncTableState();

        // Adjust selection if needed
        if (selectedSection >= tableState.sectionsCount) {
          uiSelection.selectSection(tableState.sectionsCount - 1);
          tableState.setUiSelectedSection(tableState.sectionsCount - 1);
        } else {
          uiSelection.selectSection(selectedSection);
          tableState.setUiSelectedSection(selectedSection);
        }
      },
    ),
  );
}

// Delete confirmation dialog styled like share menu
class _DeleteSectionDialog extends StatelessWidget {
  final int sectionNumber;
  final VoidCallback onConfirm;

  const _DeleteSectionDialog({
    required this.sectionNumber,
    required this.onConfirm,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final dialogWidth = (size.width * 0.8).clamp(280.0, size.width);
    final dialogHeight = (size.height * 0.35).clamp(220.0, size.height);

    return Material(
      type: MaterialType.transparency,
      child: Center(
        child: ConstrainedBox(
          constraints:
              BoxConstraints.tightFor(width: dialogWidth, height: dialogHeight),
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.of(context).sequencerSurfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.of(context).sequencerBorder, width: 0.5),
            ),
            clipBehavior: Clip.hardEdge,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Delete Section $sectionNumber?',
                          style: TextStyle(
                            color: AppColors.of(context).sequencerText,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: Icon(Icons.close,
                              color: AppColors.of(context).sequencerLightText, size: 24),
                          splashRadius: 20,
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints(minWidth: 36, minHeight: 36),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'This action cannot be undone.',
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        color: AppColors.of(context).sequencerLightText,
                        fontSize: 14,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.of(context).pop(),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.of(context).sequencerText,
                              side: BorderSide(
                                  color: AppColors.of(context).sequencerBorder, width: 0.5),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              minimumSize: const Size(0, 48),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8)),
                            ),
                            child: const Text('Cancel'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () {
                              Navigator.of(context).pop();
                              onConfirm();
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.red,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              minimumSize: const Size(0, 48),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8)),
                              elevation: 0,
                            ),
                            child: const Text('Delete',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
