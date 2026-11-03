import '../../models/export_wave_aspect.dart';

/// Bump when painter smoothing, native envelope extraction, fps/dimension defaults,
/// or other silent-wave pipeline semantics change (invalidates on-disk cache).
const int kSoundWaveExportCacheFormatVersion = 2;

abstract final class SoundWaveExportConstants {
  static const int exportFps = 25;
  static const int exportMaxDimension = 1080;
  static const int spectrumBandCount = 72;
  static const int maxFrames = 120000;
}

/// Single derivation path for timeline + pixels shared by encode and disk-cache naming.
class WaveEncodeParams {
  const WaveEncodeParams({
    required this.durationMs,
    required this.frameCount,
    required this.envelopeDurationMs,
    required this.width,
    required this.height,
    required this.aspect,
    required this.fps,
    required this.spectrumBandCount,
    required this.cacheFormatVersion,
  });

  final int durationMs;
  final int frameCount;
  final int envelopeDurationMs;
  final int width;
  final int height;
  final ExportWaveAspectRatio aspect;
  final int fps;
  final int spectrumBandCount;
  final int cacheFormatVersion;

  /// Deterministic cache filename: digest prefix + aspect/fps/dims/frames/version.
  String cacheBasename(String sha256HexLowercase64) {
    final digest16 = sha256HexLowercase64.length >= 16
        ? sha256HexLowercase64.substring(0, 16)
        : sha256HexLowercase64;
    return 'sw_${digest16}_${aspect.name}_${fps}_${width}x${height}_'
        '${frameCount}_b${spectrumBandCount}_v$cacheFormatVersion.mp4';
  }
}

WaveEncodeParams deriveWaveEncodeParams({
  double? durationSeconds,
  required ExportWaveAspectRatio aspect,
}) {
  var durationMs = durationSeconds == null ? 0 : (durationSeconds * 1000).round();
  if (durationMs <= 0) {
    durationMs = 1000;
  }

  var frameCount =
      ((durationMs * SoundWaveExportConstants.exportFps) / 1000.0).round();
  if (frameCount < 1) {
    frameCount = 1;
  }
  if (frameCount > SoundWaveExportConstants.maxFrames) {
    throw StateError('Audio too long for sound wave export.');
  }
  final envelopeDurationMs =
      ((frameCount * 1000) / SoundWaveExportConstants.exportFps).round();

  final dims = exportWaveDimensions(
    aspect,
    maxDimension: SoundWaveExportConstants.exportMaxDimension,
  );

  return WaveEncodeParams(
    durationMs: durationMs,
    frameCount: frameCount,
    envelopeDurationMs: envelopeDurationMs,
    width: dims.width,
    height: dims.height,
    aspect: aspect,
    fps: SoundWaveExportConstants.exportFps,
    spectrumBandCount: SoundWaveExportConstants.spectrumBandCount,
    cacheFormatVersion: kSoundWaveExportCacheFormatVersion,
  );
}
