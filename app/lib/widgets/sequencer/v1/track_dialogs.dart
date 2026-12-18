import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../utils/app_colors.dart';

enum TrackMenuAction { export, reset }

Future<TrackMenuAction?> showTrackActionMenu(
  BuildContext context,
  Rect anchor,
) {
  return showDialog<TrackMenuAction>(
    context: context,
    useSafeArea: false,
    barrierColor: Colors.transparent,
    builder: (context) {
      final safe = MediaQuery.paddingOf(context);
      return LayoutBuilder(
        builder: (context, constraints) {
          final minLeft = safe.left + 6;
          final available = math.max(
            0.0,
            constraints.maxWidth - safe.right - 6 - minLeft,
          );
          final width = math.min(224.0, available);
          final left = (anchor.right + 8).clamp(
            minLeft,
            minLeft + available - width,
          );
          return Stack(
            children: [
              Positioned(
                left: left.toDouble(),
                top: math.max(safe.top + 6, anchor.top),
                width: width,
                child: _TrackSurface(
                  padding: const EdgeInsets.all(6),
                  child: Row(
                    children: [
                      Expanded(
                        child: _TrackPad(
                          label: 'EXPORT',
                          onPressed: () => Navigator.pop(
                              context, TrackMenuAction.export),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _TrackPad(
                          label: 'RESET',
                          onPressed: () => Navigator.pop(
                              context, TrackMenuAction.reset),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      );
    },
  );
}

Future<bool?> confirmTrackReset(BuildContext context) => showDialog<bool>(
      context: context,
      barrierColor: Colors.transparent,
      builder: (context) {
        final colors = AppColors.of(context);
        return _TrackDialog(
          children: [
            const _TrackTitle('Reset to defaults?'),
            const SizedBox(height: 8),
            Text(
              'This clears the track and restores default settings.',
              style: TextStyle(color: colors.sequencerLightText, fontSize: 12),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: _TrackPad(
                    label: 'Cancel',
                    muted: true,
                    onPressed: () => Navigator.pop(context, false),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _TrackPad(
                    label: 'Reset',
                    onPressed: () => Navigator.pop(context, true),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );

class TrackRenderDialog extends StatelessWidget {
  const TrackRenderDialog({
    super.key,
    required this.title,
    required this.percent,
    required this.onCancel,
  });

  final String title;
  final int? percent;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return _TrackDialog(
      children: [
        Row(
          children: [
            Expanded(child: _TrackTitle(title)),
            if (percent != null) ...[
              const SizedBox(width: 8),
              Text(
                '$percent%',
                style: TextStyle(
                  color: colors.sequencerLightText,
                  fontFamily: colors.monoFamily,
                  fontSize: 11,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        LinearProgressIndicator(
          value: percent == null ? null : percent! / 100,
          semanticsLabel: title,
          minHeight: 6,
          backgroundColor: colors.sequencerSurfaceRaised,
          color: colors.sequencerAccent.withValues(alpha: .9),
          borderRadius: BorderRadius.circular(6),
          trackGap: 0,
        ),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: _TrackPad(label: 'Cancel', muted: true, onPressed: onCancel),
        ),
      ],
    );
  }
}

class _TrackDialog extends StatelessWidget {
  const _TrackDialog({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: SizedBox(
        width: 280,
        child: _TrackSurface(
          padding: const EdgeInsets.all(20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackSurface extends StatelessWidget {
  const _TrackSurface({required this.padding, required this.child});

  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Material(
      color: colors.sequencerPageBackground,
      shadowColor: Colors.black.withValues(alpha: .55),
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: colors.panelRadius(),
        side: BorderSide(color: colors.sequencerBorder.withValues(alpha: .7)),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class _TrackTitle extends StatelessWidget {
  const _TrackTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Text(
        title,
        style: TextStyle(
          color: AppColors.of(context).sequencerText,
          fontSize: 14,
          fontWeight: FontWeight.w600,
          letterSpacing: .2,
        ),
      );
}

class _TrackPad extends StatelessWidget {
  const _TrackPad({
    required this.label,
    required this.onPressed,
    this.muted = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return TextButton(
      onPressed: onPressed == null
          ? null
          : () {
              HapticFeedback.lightImpact();
              onPressed!();
            },
      style: TextButton.styleFrom(
        backgroundColor: colors.sequencerSurfaceRaised,
        foregroundColor:
            muted ? colors.sequencerLightText : colors.sequencerText,
        disabledBackgroundColor: colors.sequencerInactivePad,
        disabledForegroundColor: colors.sequencerLightText,
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: colors.padRadius()),
        textStyle: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          letterSpacing: .3,
        ),
      ),
      child: Text(label, textAlign: TextAlign.center),
    );
  }
}
