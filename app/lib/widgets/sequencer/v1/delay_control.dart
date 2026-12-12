import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../state/sequencer/delay_settings.dart';
import '../../../utils/app_colors.dart';
import 'wheel_select_widget.dart';

/// One compact TIME / FDBK / AMT editor for both layer and master delay.
class DelayControl extends StatefulWidget {
  const DelayControl({
    super.key,
    required this.settings,
    required this.contextLabel,
    required this.onChanged,
  });

  final DelaySettings settings;
  final String contextLabel;
  final void Function(DelaySettings value, bool commit) onChanged;

  @override
  State<DelayControl> createState() => _DelayControlState();
}

class _DelayControlState extends State<DelayControl> {
  int _field = 0;
  Timer? _commitTimer;
  DelaySettings? _pendingValue;
  void Function(DelaySettings, bool)? _pendingCallback;
  static const _labels = ['TIME', 'FDBK', 'AMT'];

  void _change(DelaySettings value) {
    widget.onChanged(value, false);
    _pendingValue = value;
    _pendingCallback = widget.onChanged;
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(milliseconds: 300), _commit);
  }

  void _commit() {
    _commitTimer?.cancel();
    _commitTimer = null;
    final value = _pendingValue;
    final callback = _pendingCallback;
    _pendingValue = null;
    _pendingCallback = null;
    if (value != null && callback != null) callback(value, true);
  }

  @override
  void dispose() {
    _commit();
    super.dispose();
  }

  void _cycle(int delta) {
    _commit();
    setState(() => _field = (_field + delta + 3) % 3);
    HapticFeedback.lightImpact();
  }

  @override
  Widget build(BuildContext context) {
    final value = _field == 0
        ? widget.settings.division
        : _field == 1
            ? widget.settings.feedback
            : widget.settings.amount;
    final maxValue = _field == 0
        ? 4
        : _field == 1
            ? 75
            : 100;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: AppColors.of(context).softParameterWell ?? BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(color: AppColors.of(context).sequencerBorder),
      ),
      child: LayoutBuilder(builder: (context, bounds) {
        final selectorWidth = (bounds.maxWidth - 1) * 2 / 5;
        final buttonSize = math.min(
            (bounds.maxHeight * 0.72).clamp(22.0, 52.0), selectorWidth * 0.26);
        final spacing = math.min(
            (bounds.maxHeight * 0.12).clamp(2.0, 8.0), selectorWidth * 0.05);
        Widget arrow(IconData icon, int delta) => SizedBox(
              width: buttonSize,
              height: buttonSize,
              child: Semantics(
                button: true,
                label: delta < 0
                    ? 'Previous delay parameter'
                    : 'Next delay parameter',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _cycle(delta),
                  child: Container(
                    decoration: BoxDecoration(
                      color: AppColors.of(context).sequencerSurfaceRaised,
                      borderRadius: BorderRadius.circular(4),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.of(context).sequencerShadow,
                          blurRadius: 2,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Icon(icon,
                          size: buttonSize * 0.70,
                          color: AppColors.of(context).sequencerAccent),
                    ),
                  ),
                ),
              ),
            );
        return Row(children: [
          Expanded(
            flex: 2,
            child: Semantics(
              label: '${widget.contextLabel} delay ${_labels[_field]}',
              child: Row(children: [
                arrow(Icons.chevron_left, -1),
                SizedBox(width: spacing),
                Expanded(
                  child: Container(
                    height: buttonSize,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.of(context).sequencerSurfacePressed,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(_labels[_field],
                          style: TextStyle(
                              color: AppColors.of(context).sequencerAccent,
                              fontSize: buttonSize * 0.42,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5)),
                    ),
                  ),
                ),
                SizedBox(width: spacing),
                arrow(Icons.chevron_right, 1),
              ]),
            ),
          ),
          Container(width: 1, color: AppColors.of(context).sequencerBorder),
          Expanded(
            flex: 3,
            child: ClipRect(
              child: WheelSelectWidget(
                key: ValueKey('${widget.contextLabel}:$_field'),
                value: value,
                minValue: 0,
                maxValue: maxValue,
                valueFormatter: (v) =>
                    _field == 0 ? DelaySettings.divisions[v] : '$v%',
                onValueChanged: (v) => _change(
                  _field == 0
                      ? widget.settings.copyWith(division: v)
                      : _field == 1
                          ? widget.settings.copyWith(feedback: v)
                          : widget.settings.copyWith(amount: v),
                ),
              ),
            ),
          ),
        ]);
      }),
    );
  }
}
