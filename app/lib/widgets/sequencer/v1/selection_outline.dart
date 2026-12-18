import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../utils/app_colors.dart';

class PewterSelectionPainter extends CustomPainter {
  const PewterSelectionPainter({
    required this.radius,
    this.paintOutsideShadow = false,
    this.openTop = false,
    this.openBottom = false,
  });

  final double radius;
  final bool paintOutsideShadow;
  final bool openTop;
  final bool openBottom;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = BorderRadius.vertical(
      top: openTop ? Radius.zero : Radius.circular(radius),
      bottom: openBottom ? Radius.zero : Radius.circular(radius),
    ).toRRect(rect);
    if (paintOutsideShadow) {
      final outside = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect.inflate(14))
        ..addRRect(shape);
      canvas.save();
      canvas.clipPath(outside);
      if (openTop || openBottom) {
        canvas.clipRect(Rect.fromLTRB(
          rect.left - 14,
          openTop ? rect.top : rect.top - 14,
          rect.right + 14,
          openBottom ? rect.bottom : rect.bottom + 14,
        ));
      }
      canvas.drawRRect(
        shape.shift(const Offset(0, 2)),
        Paint()
          ..color = const Color(0x6B000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
      canvas.restore();
    }
    paintPewterSelectionEdges(canvas, shape,
        drawTop: !openTop, drawBottom: !openBottom);
  }

  @override
  bool shouldRepaint(PewterSelectionPainter oldDelegate) =>
      radius != oldDelegate.radius ||
      paintOutsideShadow != oldDelegate.paintOutsideShadow ||
      openTop != oldDelegate.openTop ||
      openBottom != oldDelegate.openBottom;
}

void paintPewterSelectionEdges(
  Canvas canvas,
  RRect shape, {
  bool range = false,
  bool drawTop = true,
  bool drawBottom = true,
}) {
  final rect = shape.outerRect;
  if (rect.isEmpty) return;
  final thickness =
      math.min(range ? 1.5 : 2.5, math.min(rect.width, rect.height));
  canvas.save();
  canvas.clipRRect(shape);
  final paint = Paint()..color = const Color(0x2EA8A8A2);
  if (drawTop) {
    canvas.drawRect(
      Rect.fromLTRB(rect.left + thickness, rect.top, rect.right, rect.top + 1),
      paint,
    );
  }
  canvas.drawRect(
    Rect.fromLTRB(rect.right - 1, rect.top + (drawTop ? 1 : 0), rect.right,
        rect.bottom - (drawBottom ? thickness : 0)),
    paint,
  );
  final edges = Path()
    ..addRect(Rect.fromLTWH(rect.left, rect.top, thickness, rect.height));
  if (drawBottom) {
    edges.addRect(Rect.fromLTWH(
      rect.left + thickness,
      rect.bottom - thickness,
      rect.width - thickness,
      thickness,
    ));
  }
  canvas.drawPath(edges, paint..color = const Color(0x94A8A8A2));
  canvas.restore();
}

Border selectionOutlineBorder({
  bool top = true,
  bool bottom = true,
  bool hasLeft = false,
  bool hasRight = false,
  bool hasTop = false,
  bool hasBottom = false,
}) {
  const heavyW = 3.25;
  const lightW = 0.85;
  const seamW = 1.0;
  final strong = AppColors.sequencerSelectionBorder.withValues(alpha: 0.72);
  final light = AppColors.sequencerSelectionBorder.withValues(alpha: 0.52);
  final seam = AppColors.sequencerSelectionBorder.withValues(alpha: 0.30);
  return Border(
    left: BorderSide(
      width: hasLeft ? seamW : heavyW,
      color: hasLeft ? seam : strong,
    ),
    top: top
        ? BorderSide(
            width: hasTop ? seamW : lightW,
            color: hasTop ? seam : light,
          )
        : BorderSide.none,
    right: BorderSide(
      width: hasRight ? seamW : lightW,
      color: hasRight ? seam : light,
    ),
    bottom: bottom
        ? BorderSide(
            width: hasBottom ? seamW : heavyW,
            color: hasBottom ? seam : strong,
          )
        : BorderSide.none,
  );
}
