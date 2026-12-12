import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../utils/app_colors.dart';
import 'package:flutter/foundation.dart';
import '../../../state/sequencer/slider_overlay.dart';
// musical note formatting handled externally if needed
class MusicalNotes {
  static const List<String> _noteNames = [
    'C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'
  ];
  
  static Map<String, String> getNoteInfo(int semitones) {
    final normalizedSemitones = semitones % 12;
    final noteIndex = normalizedSemitones < 0 ? normalizedSemitones + 12 : normalizedSemitones;
    final noteName = _noteNames[noteIndex];
    
    return {
      'note': noteName,
      'semitones': semitones.toString(),
    };
  }
}

enum SliderType {
  volume,
  pan,
  pitch,
  bpm,
  steps,
  /// Same thumb/format as [volume] (0–100); distinct label for value overlay.
  reverb,
  distortion,
}

// Custom thumb shape that displays the current value
class ValueDisplayThumbShape extends SliderComponentShape {
  final String value;
  final double thumbRadius;
  final AppAppearance appearance;
  
  const ValueDisplayThumbShape({
    required this.value,
    required this.thumbRadius,
    this.appearance = AppAppearance.classic,
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) {
    return Size.fromRadius(thumbRadius);
  }

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final Canvas canvas = context.canvas;
    
    // Draw the thumb background
    final Paint thumbPaint = Paint()
      ..color = appearance.usesSoftPads
          ? appearance.sequencerSelectedPad
          : appearance.sequencerAccent
      ..style = PaintingStyle.fill;
    
    canvas.drawCircle(center, thumbRadius, thumbPaint);
    
    // Draw border
    final Paint borderPaint = Paint()
      ..color = appearance.sequencerBorder
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    
    if (!appearance.usesSoftPads) canvas.drawCircle(center, thumbRadius, borderPaint);
    
    // Draw the value text
    final TextPainter textPainter = TextPainter(
      text: TextSpan(
        text: this.value,
        style: TextStyle(
          color: appearance.usesSoftPads ? appearance.sequencerText
              : appearance.isScore ? appearance.sequencerOnAccent : Colors.white,
          fontFamily: appearance.usesSoftPads ? appearance.monoFamily : null,
          fontSize: appearance.usesSoftPads ? 11 : thumbRadius * 0.6,
          fontWeight: appearance.usesSoftPads ? FontWeight.w500 : FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    
    textPainter.layout();
    textPainter.paint(
      canvas,
      center - Offset(textPainter.width / 2, textPainter.height / 2),
    );
  }
}

class GenericSlider extends StatefulWidget {
  final double value;
  final double min;
  final double max;
  final int divisions;
  final SliderType type;
  final Function(double) onChanged;
  final Function(double)? onChangeStart;
  final Function(double)? onChangeEnd;
  final double height;
  final SliderOverlayState? sliderOverlay; // optional overlay state
  final String? contextLabel;
  final ValueListenable<bool>? processingSource;

  const GenericSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.type,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    required this.height,
    required this.sliderOverlay,
    this.contextLabel,
    this.processingSource,
  });

  @override
  State<GenericSlider> createState() => _GenericSliderState();
}

class _GenericSliderState extends State<GenericSlider> {
  double? _transientValue;

  String _getSettingName() {
    switch (widget.type) {
      case SliderType.volume:
        return 'VOLUME';
      case SliderType.pan:
        return 'PAN';
      case SliderType.reverb:
        return 'REVERB';
      case SliderType.distortion:
        return 'DISTORTION';
      case SliderType.pitch:
        return 'PITCH';
      case SliderType.bpm:
        return 'BPM';
      case SliderType.steps:
        return 'JUMP';
    }
  }

  String _formatValue(double value) {
    switch (widget.type) {
      case SliderType.volume:
      case SliderType.reverb:
      case SliderType.distortion:
        final volumePercent = (value * 100).round();
        return '$volumePercent';
      case SliderType.pan:
        final panPercent = ((value - 0.5) * 200).round();
        if (panPercent == 0) return 'C';
        final side = panPercent < 0 ? 'L' : 'R';
        return '$side${panPercent.abs()}';
      case SliderType.pitch:
        final semitones = (value * 24 - 12).round();
        final noteInfo = MusicalNotes.getNoteInfo(semitones);
        return '${noteInfo['note']}';
      case SliderType.bpm:
        return '${value.round()}';
      case SliderType.steps:
        return '${value.round()}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final thumbRadius = colors.usesSoftPads
        ? 14.0
        : (widget.height * 0.15).clamp(20.0, 40.0);
    final double displayedValue = _transientValue ?? widget.value;
    final currentValueText = _formatValue(displayedValue);
    
    final sliderTheme = SliderTheme.of(context).copyWith(
      activeTrackColor: colors.usesSoftPads
          ? colors.sequencerLightText.withValues(alpha: .5)
          : colors.sequencerAccent,
      inactiveTrackColor: colors.sequencerBorder,
      thumbColor: colors.usesSoftPads
          ? colors.sequencerSelectedPad
          : colors.sequencerAccent,
      trackHeight: colors.usesSoftPads ? 2 : (widget.height * 0.04).clamp(2.0, 8.0),
      thumbShape: ValueDisplayThumbShape(
        value: currentValueText,
        appearance: colors,
        thumbRadius: thumbRadius,
      ),
    );

    // legacy buildSlider removed

    // Always allow moving the slider instantly; processing is handled by debounced commit
    final sliderWidget = Slider(
      value: displayedValue,
      onChanged: (newValue) {
        setState(() {
          _transientValue = newValue;
        });
        widget.onChanged(newValue);
        if (widget.sliderOverlay != null) {
          widget.sliderOverlay!.updateValue(_formatValue(newValue));
        }
      },
      onChangeStart: (newValue) {
        HapticFeedback.selectionClick();
        setState(() {
          _transientValue = newValue;
        });
        if (widget.onChangeStart != null) {
          widget.onChangeStart!(newValue);
        }
        if (widget.sliderOverlay != null) {
          // Bind processing source for this interaction
          widget.sliderOverlay!.setProcessingSource(widget.processingSource);
          widget.sliderOverlay!.startInteraction(
            _getSettingName(),
            _formatValue(newValue),
            contextLabel: widget.contextLabel ?? '',
          );
        }
      },
      onChangeEnd: (newValue) {
        setState(() {
          _transientValue = null; // return control to external value
        });
        if (widget.onChangeEnd != null) {
          widget.onChangeEnd!(newValue);
        }
        if (widget.sliderOverlay != null) {
          widget.sliderOverlay!.stopInteraction();
        }
      },
      min: widget.min,
      max: widget.max,
      divisions: widget.divisions,
    );

    return SliderTheme(
      data: sliderTheme,
      child: Listener(
        onPointerDown: (_) {
          if (widget.sliderOverlay != null) {
            // Ensure overlay opens even if onChangeStart doesn't fire yet
            widget.sliderOverlay!.setProcessingSource(widget.processingSource);
            widget.sliderOverlay!.startInteraction(
              _getSettingName(),
              _formatValue(displayedValue),
              contextLabel: widget.contextLabel ?? '',
            );
            // Slider overlay processing source is set by parent builders in sound_settings.dart
          }
        },
        onPointerUp: (_) {
          if (widget.sliderOverlay != null) {
            widget.sliderOverlay!.stopInteraction();
          }
        },
        child: sliderWidget,
      ),
    );
  }
}
