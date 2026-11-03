/// Aspect ratio for sound-wave video export (width:height).
///
/// Share flows use [kDefaultExportWaveAspectRatio] (no in-app picker).
enum ExportWaveAspectRatio {
  /// 9:16 portrait (Stories / Reels).
  ratio9x16,

  /// 1:1 square.
  ratio1x1,

  /// 4:5 portrait feed.
  ratio4x5,

  /// 16:9 landscape.
  ratio16x9,
}

/// Longest side is capped at [maxDimension] (even pixels).
({int width, int height}) exportWaveDimensions(
  ExportWaveAspectRatio aspect, {
  int maxDimension = 1920,
}) {
  final ar = switch (aspect) {
    ExportWaveAspectRatio.ratio9x16 => 9 / 16,
    ExportWaveAspectRatio.ratio1x1 => 1.0,
    ExportWaveAspectRatio.ratio4x5 => 4 / 5,
    ExportWaveAspectRatio.ratio16x9 => 16 / 9,
  };
  int even(int v) => v.isEven ? v : v + 1;
  if (ar <= 1.0) {
    final w = even((maxDimension * ar).round());
    final h = even(maxDimension);
    return (width: w, height: h);
  }
  final w = even(maxDimension);
  final h = even((maxDimension / ar).round());
  return (width: w, height: h);
}

extension ExportWaveAspectRatioLabel on ExportWaveAspectRatio {
  String get menuLabel => switch (this) {
        ExportWaveAspectRatio.ratio9x16 => '9:16 (portrait)',
        ExportWaveAspectRatio.ratio1x1 => '1:1 (square)',
        ExportWaveAspectRatio.ratio4x5 => '4:5 (portrait)',
        ExportWaveAspectRatio.ratio16x9 => '16:9 (landscape)',
      };
}

/// Product default for sound-wave export (Instagram-style portrait feed).
const ExportWaveAspectRatio kDefaultExportWaveAspectRatio =
    ExportWaveAspectRatio.ratio4x5;
