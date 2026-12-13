import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../state/sequencer/edit.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/multitask_panel.dart';
import '../../../state/sequencer/sample_bank.dart';
import '../../../state/sequencer/ui_selection.dart';
import '../../../utils/app_colors.dart';

enum _SelectActionMode {
  custom,
  selectAll,
  sample,
}

class SelectSettingsWidget extends StatefulWidget {
  const SelectSettingsWidget({super.key});

  @override
  State<SelectSettingsWidget> createState() => _SelectSettingsWidgetState();
}

class _SelectSettingsWidgetState extends State<SelectSettingsWidget> {
  _SelectActionMode _activeMode = _SelectActionMode.custom;
  int? _activeSampleSlot;

  @override
  Widget build(BuildContext context) {
    return Consumer4<EditState, SampleBankState, UiSelectionState, TableState>(
      builder: (context, editState, sampleBankState, uiSelection, tableState,
          child) {
        final counts = editState.getSampleSlotCountsUsedInVisibleGrid();
        final sampleSlots = counts.keys.toList()..sort();
        return LayoutBuilder(
          builder: (context, constraints) {
            return Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfaceBase,
                borderRadius: AppColors.of(context).panelRadius(),
                border: Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 1,
                ),
                boxShadow: [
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
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildActionButton(
                          label: 'CUSTOM SELECT',
                          isActive: _activeMode == _SelectActionMode.custom,
                          onTap: () {
                            editState.ensureSelectionMode();
                            uiSelection.selectCells();
                            if (_activeMode == _SelectActionMode.selectAll) {
                              // Leaving SELECT ALL mode clears full-grid selection.
                              editState.clearSelection();
                            }
                            setState(() {
                              _activeMode = _SelectActionMode.custom;
                              _activeSampleSlot = null;
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _buildActionButton(
                          label: 'SELECT ALL',
                          isActive: _activeMode == _SelectActionMode.selectAll,
                          onTap: () {
                            editState.ensureSelectionMode();
                            if (_activeMode != _SelectActionMode.selectAll) {
                              editState.selectAll();
                              setState(() {
                                _activeMode = _SelectActionMode.selectAll;
                                _activeSampleSlot = null;
                              });
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppColors.of(context).sequencerSurfaceRaised,
                        borderRadius: AppColors.of(context).padRadius(2),
                        border: Border.all(
                          color: AppColors.of(context).sequencerBorder,
                          width: 0.5,
                        ),
                      ),
                      child: sampleSlots.isEmpty
                          ? const SizedBox.shrink()
                          : GridView.builder(
                              padding: EdgeInsets.zero,
                              itemCount: sampleSlots.length,
                              gridDelegate:
                                  const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 84,
                                mainAxisExtent: 30,
                                crossAxisSpacing: 6,
                                mainAxisSpacing: 6,
                              ),
                              itemBuilder: (context, idx) {
                                final slot = sampleSlots[idx];
                                final color = (slot >= 0 &&
                                        slot <
                                            sampleBankState.uiBankColors.length)
                                    ? sampleBankState.uiBankColors[slot]
                                    : AppColors.of(context).sequencerAccent;
                                final isRecording = sampleBankState
                                    .getSampleData(slot)
                                    .isRecording;
                                final count = counts[slot]!;
                                return Semantics(
                                    label: isRecording
                                        ? 'Select $count identical recording${count == 1 ? '' : 's'}'
                                        : 'Select sample ${slot + 1}',
                                    button: true,
                                    child: _buildSampleButton(
                                      label: isRecording
                                          ? (count == 1 ? 'REC' : 'REC $count')
                                          : '${slot + 1}',
                                      color: color,
                                      isActive: _activeMode ==
                                              _SelectActionMode.sample &&
                                          _activeSampleSlot == slot,
                                      onTap: () {
                                        editState.ensureSelectionMode();
                                        editState
                                            .selectCellsBySampleSlotInVisibleGrid(
                                                slot);
                                        context
                                            .read<MultitaskPanelState>()
                                            .showCellSettings();
                                        setState(() {
                                          _activeMode =
                                              _SelectActionMode.sample;
                                          _activeSampleSlot = slot;
                                        });
                                      },
                                    ));
                              },
                            ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildActionButton({
    required String label,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    final colors = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 30,
        decoration: BoxDecoration(
          color: isActive
              ? colors.sequencerSelectedPad
              : colors.sequencerInactivePad,
          borderRadius: colors.padRadius(),
          border: colors.usesSoftPads ? null : Border.all(
            color: AppColors.of(context).sequencerBorder,
            width: 0.5,
          ),
          boxShadow: colors.usesSoftPads ? null : [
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
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label,
                      maxLines: 1,
                      style: TextStyle(
                          color: isActive
                              ? (colors.usesSoftPads ? colors.sequencerText : colors.sequencerPageBackground)
                              : colors.sequencerPadText,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          letterSpacing: .6)))),
        ),
      ),
    );
  }

  Widget _buildSampleButton({
    required String label,
    required Color color,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.of(context).sequencerSurfaceBase,
          borderRadius: AppColors.of(context).padRadius(2),
          border: Border.all(
            color: isActive
                ? AppColors.of(context).sequencerAccent
                : AppColors.of(context).sequencerBorder,
            width: isActive ? 1.0 : 0.5,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: color,
                borderRadius: AppColors.of(context).padRadius(2),
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(label,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                            color: AppColors.of(context).sequencerText,
                            fontSize: 11,
                            fontWeight: FontWeight.w600)))),
          ],
        ),
      ),
    );
  }
}
