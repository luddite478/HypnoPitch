import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../../utils/app_colors.dart';
import '../../../state/app_state.dart';
import '../../../state/sequencer/section_settings.dart';
import '../../../state/sequencer/table.dart';

class SectionCreationOverlay extends StatelessWidget {
  const SectionCreationOverlay({super.key, VoidCallback? onBack});

  @override
  Widget build(BuildContext context) {
    return Consumer2<TableState, AppState>(
      builder: (context, tableState, appState, child) {
        return Container(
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
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: MediaQuery.of(context).size.width * 0.04,
              vertical: MediaQuery.of(context).size.height * 0.02,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildPrimaryButton(
                  context,
                  tutorialKey: appState.sectionCreatePrimaryButtonTutorialKey,
                  text: 'Create new section',
                  onPressed: () {
                    tableState.appendSection();
                    context.read<SectionSettingsState>().closeSectionCreationOverlay();
                  },
                ),
                SizedBox(height: MediaQuery.of(context).size.height * 0.02),
                Text(
                  'Copy from:',
                  style: TextStyle(
                    color: AppColors.of(context).sequencerLightText,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: MediaQuery.of(context).size.height * 0.01),
                Expanded(
                  child: ListView.separated(
                    itemCount: tableState.sectionsCount,
                    separatorBuilder: (_, __) => SizedBox(
                      height: MediaQuery.of(context).size.height * 0.01,
                    ),
                    itemBuilder: (context, index) {
                      return _buildCopyFromButton(
                        context,
                        sectionIndex: index,
                        onPressed: () {
                          tableState.appendSection(copyFrom: index);
                          context
                              .read<SectionSettingsState>()
                              .closeSectionCreationOverlay();
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPrimaryButton(
    BuildContext context, {
    GlobalKey? tutorialKey,
    required String text,
    required VoidCallback onPressed,
  }) {
    final colors = AppColors.of(context);
    Widget child = GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        onPressed();
      },
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          vertical: MediaQuery.of(context).size.height * 0.02,
        ),
        decoration: BoxDecoration(
          color: colors.sequencerActionIdle,
          borderRadius: colors.padRadius(2),
        ),
        child: Center(
          child: Text(
            text,
            style: TextStyle(
              color: colors.sequencerActionIdleText,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
    if (tutorialKey != null) {
      child = KeyedSubtree(key: tutorialKey, child: child);
    }
    return child;
  }

  Widget _buildCopyFromButton(
    BuildContext context, {
    required int sectionIndex,
    required VoidCallback onPressed,
  }) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        onPressed();
      },
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          vertical: MediaQuery.of(context).size.height * 0.015,
          horizontal: MediaQuery.of(context).size.width * 0.03,
        ),
        decoration: BoxDecoration(
          color: AppColors.of(context).sequencerSurfacePressed,
          borderRadius: AppColors.of(context).padRadius(2),
          border: Border.all(
            color: AppColors.of(context).sequencerBorder,
            width: 1,
          ),
        ),
        child: Text(
          '${sectionIndex + 1}',
          style: TextStyle(
            color: AppColors.of(context).sequencerLightText,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
