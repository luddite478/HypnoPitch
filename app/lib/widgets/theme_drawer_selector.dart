import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_theme_state.dart';
import '../utils/app_colors.dart';

class ThemeDrawerSelector extends StatelessWidget {
  const ThemeDrawerSelector({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppThemeState?>();
    if (state == null) return const SizedBox.shrink();
    final colors = AppColors.of(context);
    return ExpansionTile(
      leading: Icon(Icons.palette_outlined, color: colors.sequencerAccent),
      iconColor: colors.sequencerLightText,
      collapsedIconColor: colors.sequencerLightText,
      title: Text('Theme',
          style: TextStyle(
              color: colors.sequencerText,
              fontSize: 17,
              fontWeight: FontWeight.w600)),
      subtitle: Text(state.choice.label,
          style: TextStyle(color: colors.sequencerLightText)),
      children: [
        for (final theme in AppThemeChoice.values)
          ListTile(
            contentPadding:
                const EdgeInsetsDirectional.only(start: 56, end: 16),
            selected: state.choice == theme,
            selectedColor: colors.sequencerAccent,
            textColor: colors.sequencerText,
            enabled: !state.saving,
            title: Text(theme.label),
            trailing: state.choice == theme ? const Icon(Icons.check) : null,
            onTap: () async {
              final saved = await state.select(theme);
              if (!saved && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Could not save the theme.')),
                );
              }
            },
          ),
      ],
    );
  }
}
