import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../models/export_wave_aspect.dart';
import 'sound_wave_export_encode_params.dart';
import 'sound_wave_export_painter.dart';
import 'sound_wave_export_render_cache.dart';
import 'video_export_service.dart';

/// Renders silent H.264 (Flutter Canvas → RGBA) via native [hypnopitch/video_export] encoder.
///
/// Flow: **Share → Video** → silent visual MP4 in one batch (analyze audio once; paint + encode).
/// Identical audio bytes + encode settings reuse [SoundWaveExportRenderCache] on disk.
class SoundWaveformVideoExportService {
  SoundWaveformVideoExportService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(_kChannel);

  static const String _kChannel = 'hypnopitch/video_export';

  static const int exportFps = SoundWaveExportConstants.exportFps;
  static const int exportMaxDimension = SoundWaveExportConstants.exportMaxDimension;
  static const int spectrumBandCount = SoundWaveExportConstants.spectrumBandCount;

  final MethodChannel _channel;

  /// Preflight only: returns a picked source if a valid silent-wave file is already
  /// on disk (does not update LRU). Used under a **Checking…** spinner before encode.
  Future<PickedVideoVisualSource?> tryPeekCachedPickedSource({
    required String audioPath,
    double? durationSeconds,
    required ExportWaveAspectRatio aspect,
  }) async {
    final file = File(audioPath);
    if (!await file.exists()) {
      throw StateError('Audio file not found: $audioPath');
    }
    final lookup = await _prepareWaveCacheLookup(
      audioAbsolutePath: file.absolute.path,
      durationSeconds: durationSeconds,
      aspect: aspect,
    );
    final existing = await SoundWaveExportRenderCache.peekExistingValidCache(
      lookup.cachePath,
    );
    if (existing == null) {
      return null;
    }
    return PickedVideoVisualSource(
      path: existing,
      type: VideoVisualSourceType.video,
    );
  }

  /// Call after [tryPeekCachedPickedSource] returned non-null so LRU reflects use.
  Future<void> acknowledgeCachedWavePick(PickedVideoVisualSource source) async {
    await SoundWaveExportRenderCache.tryHitValidCache(source.path);
  }

  /// Builds silent sound-wave MP4 for mux with take audio.
  Future<PickedVideoVisualSource> buildSoundWavePickedSource({
    required String audioPath,
    double? durationSeconds,
    required ExportWaveAspectRatio aspect,
  }) async {
    final file = File(audioPath);
    if (!await file.exists()) {
      throw StateError('Audio file not found: $audioPath');
    }

    final lookup = await _prepareWaveCacheLookup(
      audioAbsolutePath: file.absolute.path,
      durationSeconds: durationSeconds,
      aspect: aspect,
    );
    final params = lookup.params;
    final cachePath = lookup.cachePath;

    final warmed =
        await SoundWaveExportRenderCache.tryHitValidCache(cachePath);
    if (warmed != null) {
      return PickedVideoVisualSource(
        path: warmed,
        type: VideoVisualSourceType.video,
      );
    }

    final width = params.width;
    final height = params.height;
    final frameCount = params.frameCount;
    final envelopeDurationMs = params.envelopeDurationMs;

    final outputPath = await SoundWaveExportRenderCache.runDedupedEncode(
      cachePath,
      (tmpOutPath) async {
        String? sessionId;
        try {
          final env = await _loadEnvelope(
            audioPath: audioPath,
            frameCount: frameCount,
            envelopeDurationMs: envelopeDurationMs,
          );
          final spectrum = await _loadSpectrum(
            audioPath: audioPath,
            frameCount: frameCount,
            envelopeDurationMs: envelopeDurationMs,
          );

          final sid = await _channel.invokeMethod<String>(
            'startRgbaVideoEncode',
            <String, dynamic>{
              'width': width,
              'height': height,
              'fps': exportFps,
              'outputPath': tmpOutPath,
            },
          );
          sessionId = sid;
          if (sessionId == null || sessionId.isEmpty) {
            throw StateError('Could not start RGBA video encoder.');
          }
          final encId = sessionId;
          for (var i = 0; i < frameCount; i++) {
            if (i & 0x1f == 0) {
              await Future<void>.delayed(Duration.zero);
            }
            final rgba = await _renderFrameRgba(
              width: width,
              height: height,
              frameIndex: i,
              totalFrames: frameCount,
              envelope: env,
              spectrum: spectrum,
            );
            await _appendRgbaFrame(
              sessionId: encId,
              rgba: rgba,
              width: width,
              height: height,
            );
          }
          final done = await _channel.invokeMethod<String>(
            'finishRgbaVideoEncode',
            <String, dynamic>{
              'sessionId': encId,
              'outputPath': tmpOutPath,
            },
          );
          if (done == null || done.isEmpty) {
            throw StateError('finishRgbaVideoEncode returned no path.');
          }
        } catch (e) {
          if (sessionId != null) {
            await _cancelSession(sessionId, tmpOutPath);
          }
          rethrow;
        }
      },
    );

    return PickedVideoVisualSource(
      path: outputPath,
      type: VideoVisualSourceType.video,
    );
  }

  Future<({WaveEncodeParams params, String cachePath})> _prepareWaveCacheLookup({
    required String audioAbsolutePath,
    double? durationSeconds,
    required ExportWaveAspectRatio aspect,
  }) async {
    final params = deriveWaveEncodeParams(
      durationSeconds: durationSeconds,
      aspect: aspect,
    );
    final digest =
        await SoundWaveExportRenderCache.digestForAudioPath(audioAbsolutePath);
    final cachePath = await SoundWaveExportRenderCache.resolvedCachePath(
      params: params,
      digestHex64: digest,
    );
    return (params: params, cachePath: cachePath);
  }

  Future<void> _appendRgbaFrame({
    required String sessionId,
    required Uint8List rgba,
    required int width,
    required int height,
  }) async {
    try {
      await _channel.invokeMethod<void>(
        'appendRgbaVideoFrameBytes',
        <String, dynamic>{
          'sessionId': sessionId,
          'rgba': rgba,
        },
      );
    } on PlatformException catch (_) {
      final temp = await getTemporaryDirectory();
      final framePath = p.join(
        temp.path,
        'hypnopitch_rgba_oneframe_${sessionId.hashCode}.rgba',
      );
      try {
        await File(framePath).writeAsBytes(rgba, flush: true);
        await _channel.invokeMethod<void>(
          'appendRgbaVideoFrame',
          <String, dynamic>{
            'sessionId': sessionId,
            'framePath': framePath,
          },
        );
      } finally {
        try {
          await File(framePath).delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _cancelSession(String sessionId, String outPath) async {
    try {
      await _channel.invokeMethod<void>(
        'cancelRgbaVideoEncode',
        <String, dynamic>{'sessionId': sessionId},
      );
    } catch (_) {}
    try {
      final f = File(outPath);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }

  Future<List<double>> _loadEnvelope({
    required String audioPath,
    required int frameCount,
    required int envelopeDurationMs,
  }) async {
    final envRaw = await _channel
        .invokeMethod<List<dynamic>>('getAudioPeakEnvelope', <String, dynamic>{
      'audioPath': audioPath,
      'frameCount': frameCount,
      'targetDurationMs': envelopeDurationMs,
    });
    var env = (envRaw ?? [])
        .map((e) => (e as num).toDouble())
        .toList(growable: false);
    if (env.length != frameCount) {
      if (env.isEmpty) {
        env = List<double>.filled(frameCount, 0.12, growable: false);
      } else {
        env = _resample(env, frameCount);
      }
    }
    return _smooth(env);
  }

  Future<List<double>?> _loadSpectrum({
    required String audioPath,
    required int frameCount,
    required int envelopeDurationMs,
  }) async {
    try {
      final spectrumRaw = await _channel.invokeMethod<List<dynamic>>(
        'getAudioSpectrumBands',
        <String, dynamic>{
          'audioPath': audioPath,
          'frameCount': frameCount,
          'targetDurationMs': envelopeDurationMs,
          'bandCount': spectrumBandCount,
        },
      );
      final parsed = (spectrumRaw ?? [])
          .map((e) => (e as num).toDouble())
          .toList(growable: false);
      if (parsed.length == frameCount * spectrumBandCount) {
        return _smoothSpectrum(parsed, frameCount, spectrumBandCount);
      }
    } catch (_) {}
    return null;
  }

  List<double> _resample(List<double> a, int n) {
    if (a.isEmpty) {
      return List<double>.filled(n, 0.12, growable: false);
    }
    if (n == 1) {
      return [a[0]];
    }
    return List<double>.generate(n, (i) {
      final t = (i * (a.length - 1)) / (n - 1);
      final lo = t.floor().clamp(0, a.length - 1);
      final hi = t.ceil().clamp(0, a.length - 1);
      final f = t - lo;
      return a[lo] * (1 - f) + a[hi] * f;
    }, growable: false);
  }

  static List<double> _smooth(List<double> e) {
    if (e.length < 3) {
      return e;
    }
    final o = List<double>.filled(e.length, 0);
    for (var i = 0; i < e.length; i++) {
      final a = e[i];
      final b = i > 0 ? e[i - 1] : a;
      final c = i < e.length - 1 ? e[i + 1] : a;
      o[i] = (a * 0.5 + b * 0.25 + c * 0.25).clamp(0.0, 1.0);
    }
    return o;
  }

  static List<double> _smoothSpectrum(
    List<double> spectrum,
    int frameCount,
    int bandCount,
  ) {
    if (spectrum.length != frameCount * bandCount) {
      return spectrum;
    }
    final freqSmoothed = List<double>.filled(spectrum.length, 0);
    for (var f = 0; f < frameCount; f++) {
      for (var b = 0; b < bandCount; b++) {
        final i = f * bandCount + b;
        final left = spectrum[f * bandCount + (b > 0 ? b - 1 : b)];
        final center = spectrum[i];
        final right = spectrum[f * bandCount + (b < bandCount - 1 ? b + 1 : b)];
        freqSmoothed[i] =
            (left * 0.2 + center * 0.6 + right * 0.2).clamp(0.0, 1.0);
      }
    }
    final out = List<double>.from(freqSmoothed);
    for (var b = 0; b < bandCount; b++) {
      var prev = out[b];
      for (var f = 1; f < frameCount; f++) {
        final i = f * bandCount + b;
        final cur = out[i];
        final released = prev * 0.88;
        final next = cur > released ? cur : released;
        out[i] = next.clamp(0.0, 1.0);
        prev = out[i];
      }
    }
    return out;
  }

  Future<Uint8List> _renderFrameRgba({
    required int width,
    required int height,
    required int frameIndex,
    required int totalFrames,
    required List<double> envelope,
    required List<double>? spectrum,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final size = Size(width.toDouble(), height.toDouble());
    paintSoundWaveExportFrame(
      canvas,
      size,
      frameIndex: frameIndex,
      totalFrames: totalFrames,
      envelope: envelope,
      spectrum: spectrum,
      spectrumBandCount: spectrumBandCount,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final bd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    final bytes = bd?.buffer.asUint8List();
    if (bytes == null) {
      throw StateError('Failed to render sound wave frame.');
    }
    return bytes;
  }
}
