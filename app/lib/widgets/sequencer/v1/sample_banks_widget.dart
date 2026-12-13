import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../utils/app_colors.dart';
import '../../../state/sequencer/sample_bank.dart';
import '../../../state/sequencer/sample_browser.dart';
import '../../../state/sequencer/playback.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/multitask_panel.dart';
import '../../../state/sequencer/ui_selection.dart';

class SampleBanksWidget extends StatefulWidget {
  const SampleBanksWidget({super.key});

  @override
  State<SampleBanksWidget> createState() => _SampleBanksWidgetState();
}

class _SampleBanksWidgetState extends State<SampleBanksWidget> {
  int _startIndex = 0;

  @override
  Widget build(BuildContext context) {
    return Consumer5<SampleBankState, PlaybackState, SampleBrowserState, TableState, UiSelectionState>(
      builder: (context, sampleBankState, playbackState, sampleBrowserState, tableState, uiSelection, child) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final panelHeight = constraints.maxHeight;
            final panelWidth = constraints.maxWidth;

            final padding = panelHeight * 0.05;
            final baseButtonsWidth = panelWidth; // container has zero padding
            final preferredButtonWidth = baseButtonsWidth / 7.5; // baseline
            final buttonHeight = panelHeight * 0.8;
            final slotLabelFontSize =
                (buttonHeight * 0.35).clamp(10.0, double.infinity);
            const borderRadius = 2.0;

            final arrowWidth = preferredButtonWidth * 0.8;
            final arrowHeight = buttonHeight * 0.8;
            final sampleMarginH = padding * 0.3;
            // Zero inner margin between arrows and tiles
            final leftArrowMarginLeft = 0.0;
            final leftArrowMarginRight = 0.0;
            final rightArrowMarginLeft = 0.0;
            final rightArrowMarginRight = 0.0;

            final totalArrowMargins = leftArrowMarginLeft + leftArrowMarginRight + rightArrowMarginLeft + rightArrowMarginRight;
            final availableRowWidth = baseButtonsWidth - (arrowWidth * 2) - totalArrowMargins;
            final preferredTileWithMargins = preferredButtonWidth + 2 * sampleMarginH;
            // Show up to all user-accessible slots; the last slot is preview-only.
            final maxUserSlots = SampleBankState.previewSlot;
            int visibleCount = availableRowWidth > 0
                ? (availableRowWidth / preferredTileWithMargins)
                    .floor()
                    .clamp(1, maxUserSlots)
                : 1;
            if (visibleCount < 1) visibleCount = 1;
            final totalInterTileMargins = (visibleCount - 1) * (2 * sampleMarginH);
            final buttonWidth = ((availableRowWidth - totalInterTileMargins) / visibleCount).floorToDouble();

            // User slot indices are 0..maxUserSlots-1; preview slot is hidden from this row.
            final maxStart = (maxUserSlots - visibleCount).clamp(0, maxUserSlots);
            final startIndex = _startIndex.clamp(0, maxStart);
            final endIndex = (startIndex + visibleCount).clamp(0, maxUserSlots);
            final effectiveCount = (endIndex - startIndex).clamp(0, visibleCount);

            void goLeft() {
              if (startIndex > 0) {
                setState(() {
                  _startIndex = (startIndex - visibleCount).clamp(0, maxStart);
                });
              }
            }

            void goRight() {
              if (startIndex < maxStart) {
                setState(() {
                  _startIndex = (startIndex + visibleCount).clamp(0, maxStart);
                });
              }
            }

            return Container(
              padding: EdgeInsets.zero,
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfaceBase,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 0.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.of(context).sequencerShadow,
                    blurRadius: 2,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: SizedBox(
                width: double.infinity,
                height: panelHeight,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _ArrowTile(
                      enabled: startIndex > 0,
                      onTap: goLeft,
                      icon: Icons.chevron_left,
                      width: arrowWidth,
                      height: arrowHeight,
                      marginLeft: leftArrowMarginLeft,
                      marginRight: leftArrowMarginRight,
                      borderRadius: borderRadius,
                    ),
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (int i = 0; i < effectiveCount; i++)
                            _buildBankButton(
                              context: context,
                              sampleBankState: sampleBankState,
                              playbackState: playbackState,
                              sampleBrowserState: sampleBrowserState,
                              tableState: tableState,
                              bank: startIndex + i,
                              buttonHeight: buttonHeight,
                              buttonWidth: buttonWidth,
                              leftMargin: i == 0 ? 0.0 : sampleMarginH,
                              rightMargin: i == effectiveCount - 1 ? 0.0 : sampleMarginH,
                              borderRadius: borderRadius,
                              slotLabelFontSize: slotLabelFontSize,
                            ),
                        ],
                      ),
                    ),
                    _ArrowTile(
                      enabled: startIndex < maxStart,
                      onTap: goRight,
                      icon: Icons.chevron_right,
                      width: arrowWidth,
                      height: arrowHeight,
                      marginLeft: rightArrowMarginLeft,
                      marginRight: rightArrowMarginRight,
                      borderRadius: borderRadius,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildBankButton({
    required BuildContext context,
    required SampleBankState sampleBankState,
    required PlaybackState playbackState,
    required SampleBrowserState sampleBrowserState,
    required TableState tableState,
    required int bank,
    required double buttonHeight,
    required double buttonWidth,
    required double leftMargin,
    required double rightMargin,
    required double borderRadius,
    required double slotLabelFontSize,
  }) {
    final isActive = sampleBankState.activeSlot == bank;
    final isSelected = context.read<UiSelectionState>().isSampleBank && sampleBankState.activeSlot == bank;
    final hasFile = sampleBankState.isSlotLoaded(bank);

    Widget sampleButton = Container(
      height: buttonHeight,
      width: buttonWidth,
      margin: EdgeInsets.only(left: leftMargin, right: rightMargin),
      decoration: BoxDecoration(
        color: _getButtonColor(isSelected, isActive, hasFile, bank, sampleBankState),
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: isSelected
              ? AppColors.of(context).sequencerSelectionBorder
              : _getButtonColor(isSelected, isActive, hasFile, bank, sampleBankState),
          width: isSelected ? 2 : 0.5,
        ),
        boxShadow: _getBoxShadow(isSelected, isActive),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '${bank + 1}',
              style: TextStyle(
                color: _getTextColor(isSelected, isActive, hasFile),
                fontWeight: FontWeight.w600,
                fontSize: slotLabelFontSize,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
      ),
    );

    return hasFile
        ? Draggable<int>(
            data: bank,
            feedback: Container(
              width: buttonWidth * 0.9,
              height: buttonHeight,
              decoration: BoxDecoration(
                color: _getButtonColorForBank(bank, sampleBankState).withOpacity(0.9),
                borderRadius: BorderRadius.circular(borderRadius),
                border: Border.all(color: AppColors.of(context).sequencerAccent, width: 2),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${bank + 1}',
                      style: TextStyle(
                        color: AppColors.of(context).sequencerText,
                        fontWeight: FontWeight.w600,
                        fontSize: slotLabelFontSize,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            childWhenDragging: Container(
              height: buttonHeight,
              width: buttonWidth,
              margin: EdgeInsets.only(left: leftMargin, right: rightMargin),
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfacePressed,
                borderRadius: BorderRadius.circular(borderRadius),
                border: Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 1,
                ),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${bank + 1}',
                      style: TextStyle(
                        color: AppColors.of(context).sequencerLightText,
                        fontWeight: FontWeight.w600,
                        fontSize: slotLabelFontSize,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            child: GestureDetector(
              onTap: () {
                sampleBankState.uiHandleBankChange(bank);
                context.read<UiSelectionState>().selectSampleBank(bank);
                // Open sample settings for filled slot
                Provider.of<MultitaskPanelState>(context, listen: false).showSampleSettings();
              },
              onLongPress: () => sampleBankState.uiPickFileForSlot(bank),
              child: sampleButton,
            ),
          )
        : GestureDetector(
            onTap: () {
              sampleBankState.uiHandleBankChange(bank);
              context.read<UiSelectionState>().selectSampleBank(bank);
              // If the slot is empty, open sample browser
              if (!sampleBankState.isSlotLoaded(bank)) {
                sampleBrowserState.showForSlot(bank);
              }
            },
            onLongPress: () => sampleBankState.uiPickFileForSlot(bank),
            child: sampleButton,
          );
  }

  Color _getButtonColor(bool isSelected, bool isActive, bool hasFile, int bank, SampleBankState sampleBankState) {
    if (hasFile) {
      return _getButtonColorForBank(bank, sampleBankState);
    } else {
      return AppColors.of(context).sequencerSurfacePressed;
    }
  }

  Color _getButtonColorForBank(int bank, SampleBankState sampleBankState) {
    final colors = sampleBankState.uiBankColors;
    final originalColor = bank < colors.length ? colors[bank] : colors[0];
    return Color.lerp(originalColor, AppColors.of(context).sequencerCellFilled, 0.3) ?? AppColors.of(context).sequencerCellFilled;
  }

  List<BoxShadow>? _getBoxShadow(bool isSelected, bool isActive) {
    if (isSelected) {
      return null;
    } else {
      return [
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
      ];
    }
  }

  Color _getTextColor(bool isSelected, bool isActive, bool hasFile) {
    return AppColors.of(context).sequencerText;
  }
}

class _ArrowTile extends StatelessWidget {
  final bool enabled;
  final VoidCallback? onTap;
  final IconData icon;
  final double width;
  final double height;
  final double marginLeft;
  final double marginRight;
  final double borderRadius;

  const _ArrowTile({
    required this.enabled,
    required this.onTap,
    required this.icon,
    required this.width,
    required this.height,
    required this.marginLeft,
    required this.marginRight,
    required this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      margin: EdgeInsets.only(left: marginLeft, right: marginRight),
      decoration: BoxDecoration(
        color: AppColors.of(context).sequencerSurfacePressed,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: AppColors.of(context).sequencerBorder,
          width: 0.5,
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
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(borderRadius),
          child: Center(
            child: Icon(
              icon,
              size: height * 0.5,
              color: enabled ? AppColors.of(context).sequencerText : AppColors.of(context).sequencerLightText,
            ),
          ),
        ),
      ),
    );
  }
}
