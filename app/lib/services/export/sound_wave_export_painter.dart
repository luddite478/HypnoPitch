import 'dart:math' as math;

import 'package:flutter/material.dart';

const double _kBarWidthFactor = 0.52;

/// Paints a single frame: dark background + simple
/// spectrum-like bars. Bars remain driven by one per-frame level from
/// `getAudioPeakEnvelope`, and when available, per-frame spectral bins from
/// `getAudioSpectrumBands` to render true frequency bars.
void paintSoundWaveExportFrame(
  Canvas canvas,
  Size size, {
  required int frameIndex,
  required int totalFrames,
  required List<double> envelope,
  List<double>? spectrum,
  int spectrumBandCount = 72,
  Color background = const Color(0xFF0C0C0E),
  Color barPrimary = const Color(0xFFE8E8EC),
  Color barDim = const Color(0xFF5C5C66),
}) {
  final w = size.width;
  final h = size.height;
  canvas.drawRect(Offset.zero & size, Paint()..color = background);

  if (envelope.isEmpty || totalFrames < 1) {
    return;
  }

  const barCount = 72;
  final n = envelope.length;
  assert(n == totalFrames, 'envelope length must match totalFrames');
  final gap = w / barCount;
  final barW = gap * _kBarWidthFactor;
  final lineY = h * 0.05;
  final baselineY = h - lineY - 2;
  final topLimitY = lineY + 2;
  final maxBarHeight = baselineY - topLimitY;

  final fi = frameIndex.clamp(0, n - 1);
  final level = envelope[fi].clamp(0.0, 1.0);
  final base = 0.12 + 0.88 * level;
  final hasSpectrum = spectrum != null &&
      spectrumBandCount > 0 &&
      spectrum.length >= (fi + 1) * spectrumBandCount;

  for (var j = 0; j < barCount; j++) {
    final x = j * gap + (gap - barW) * 0.5;
    final t = j / (barCount - 1);
    final spectral = () {
      if (!hasSpectrum) return 0.0;
      if (spectrumBandCount == 1) {
        return spectrum[fi * spectrumBandCount].clamp(0.0, 1.0);
      }
      final pos = (j * (spectrumBandCount - 1)) / (barCount - 1);
      final lo = pos.floor().clamp(0, spectrumBandCount - 1);
      final hi = pos.ceil().clamp(0, spectrumBandCount - 1);
      final frac = pos - lo;
      final a = spectrum[fi * spectrumBandCount + lo];
      final b = spectrum[fi * spectrumBandCount + hi];
      return (a * (1.0 - frac) + b * frac).clamp(0.0, 1.0);
    }();
    final centerDist = (t - 0.5).abs() * 2.0;
    final centerSpike = 0.18 + 0.82 * math.pow(1.0 - centerDist, 2.6);
    final flutter = 0.96 + 0.04 * math.sin(j * 0.65 + frameIndex * 0.52);
    final amp = hasSpectrum
        ? ((spectral * 0.9 + base * 0.1) * flutter).clamp(0.02, 1.0)
        : (base * centerSpike * flutter).clamp(0.02, 1.0);
    final barH = maxBarHeight * (0.08 + 0.92 * amp);
    final mix = t * 0.45 + 0.55;
    final col = Color.lerp(
      barDim,
      barPrimary,
      (mix * (0.55 + 0.45 * amp)).clamp(0.0, 1.0),
    )!;
    canvas.drawRect(
      Rect.fromLTWH(
        x,
        baselineY - barH,
        barW,
        barH,
      ),
      Paint()
        ..color = col
        ..style = PaintingStyle.fill,
    );
  }

  final line = Paint()..color = const Color(0xFF2A2A32)..strokeWidth = 1.2;
  canvas.drawLine(Offset(0, lineY), Offset(w, lineY), line);
  canvas.drawLine(Offset(0, h - lineY), Offset(w, h - lineY), line);
}
