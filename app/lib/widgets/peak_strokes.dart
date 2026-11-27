import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Draws separated horizontal peaks along a vertical recording timeline.
/// Pooling preserves short transients; zero peaks leave genuine silent gaps.
void drawVerticalPeakStrokes({
  required Canvas canvas,
  required Rect bounds,
  required List<double> peaks,
  required Color color,
  double sourceStart = 0,
  double sourceEnd = 1,
  double spacing = 3,
  double strokeWidth = 0.8,
}) {
  if (bounds.isEmpty || peaks.isEmpty || sourceEnd <= sourceStart) return;
  final visible = bounds.intersect(canvas.getLocalClipBounds());
  if (visible.isEmpty) return;
  final paint = Paint()
    ..color = color
    ..strokeWidth = strokeWidth
    ..strokeCap = StrokeCap.round;
  final firstStroke =
      math.max(0, ((visible.top - bounds.top) / spacing - 0.5).ceil());
  final sourcePerPixel = (sourceEnd - sourceStart) / bounds.height;
  for (var i = firstStroke;; i++) {
    final y = bounds.top + (i + 0.5) * spacing;
    if (y >= visible.bottom) break;
    final source = sourceStart + (y - bounds.top) * sourcePerPixel;
    final halfBin = spacing * sourcePerPixel / 2;
    final first =
        ((source - halfBin) * peaks.length).floor().clamp(0, peaks.length - 1);
    final last = ((source + halfBin) * peaks.length)
        .floor()
        .clamp(first, peaks.length - 1);
    var peak = 0.0;
    for (var bin = first; bin <= last; bin++) {
      if (peaks[bin].isFinite) peak = math.max(peak, peaks[bin]);
    }
    if (peak <= 0) continue;
    final amplitude = bounds.width * 0.43 * math.sqrt(peak.clamp(0.0, 1.0));
    canvas.drawLine(Offset(bounds.center.dx - amplitude, y),
        Offset(bounds.center.dx + amplitude, y), paint);
  }
}
