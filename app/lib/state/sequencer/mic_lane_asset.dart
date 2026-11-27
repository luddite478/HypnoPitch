import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// One part of the rendered mic WAV. Padding belongs to the transport, while
/// [visibleSteps] preserves the recording's original grid boundaries.
class MicLanePart {
  final int startFrame, durationFrames, steps, originalSteps, originalFrames;
  final Float32List peaks;
  const MicLanePart(this.startFrame, this.durationFrames, this.steps,
      this.originalSteps, this.originalFrames, this.peaks);

  int get visibleSteps => math.min(steps, originalSteps);
}

class MicLaneAsset {
  final int sampleRate;
  final List<MicLanePart> parts;
  const MicLaneAsset(this.sampleRate, this.parts);

  List<MicLanePart> partsAt(int startFrame, int count) {
    final first = parts.indexWhere((part) => part.startFrame == startFrame);
    if (first < 0) return const [];
    return parts.sublist(first, math.min(first + count, parts.length));
  }

  static Future<MicLaneAsset?> load(String path) =>
      Isolate.run(() => _readMicLaneAsset(path));
}

ByteData _bytes(RandomAccessFile file, int count) {
  final bytes = file.readSync(count);
  if (bytes.length != count) throw const FormatException('Truncated mic WAV');
  return ByteData.sublistView(bytes);
}

String _tag(ByteData bytes, int at) => String.fromCharCodes(
    List.generate(4, (index) => bytes.getUint8(at + index)));

MicLaneAsset? _readMicLaneAsset(String path) {
  RandomAccessFile? file;
  try {
    file = File(path).openSync();
    final length = file.lengthSync();
    if (length < 12) return null;
    final header = _bytes(file, 12);
    if (_tag(header, 0) != 'RIFF' || _tag(header, 8) != 'WAVE') return null;
    final end = math.min(length, header.getUint32(4, Endian.little) + 8);
    var dataStart = 0,
        dataSize = 0,
        rate = 0,
        channels = 0,
        bits = 0,
        format = 0;
    final maps = <({
      int start,
      int duration,
      int steps,
      int baseSteps,
      int baseFrames
    })>[];
    for (var at = 12; at + 8 <= end;) {
      file.setPositionSync(at);
      final chunk = _bytes(file, 8);
      final tag = _tag(chunk, 0);
      final size = chunk.getUint32(4, Endian.little);
      final payload = at + 8;
      if (payload + size > end) return null;
      if (tag == 'fmt ' && size >= 16) {
        final fmt = _bytes(file, 16);
        format = fmt.getUint16(0, Endian.little);
        channels = fmt.getUint16(2, Endian.little);
        rate = fmt.getUint32(4, Endian.little);
        bits = fmt.getUint16(14, Endian.little);
      } else if (tag == 'data') {
        dataStart = payload;
        dataSize = size;
      } else if (tag == 'HPST' && size >= 8) {
        final map = _bytes(file, 8);
        if (map.getUint32(0, Endian.little) != 2) return null;
        final count = map.getUint32(4, Endian.little);
        if (count > (size - 8) ~/ 36) return null;
        var consumed = 8, start = 0;
        for (var i = 0; i < count; i++) {
          if (consumed + 36 > size) return null;
          final pass = _bytes(file, 36);
          final duration = pass.getUint64(8, Endian.little);
          final steps = pass.getUint32(16, Endian.little);
          final baseFrames = pass.getUint64(20, Endian.little);
          final baseSteps = pass.getUint32(28, Endian.little);
          final spans = pass.getUint32(32, Endian.little);
          consumed += 36 + spans * 24;
          if (duration <= 0 ||
              steps <= 0 ||
              baseSteps <= 0 ||
              baseFrames <= 0 ||
              consumed > size) return null;
          maps.add((
            start: start,
            duration: duration,
            steps: steps,
            baseSteps: baseSteps,
            baseFrames: baseFrames
          ));
          start += duration;
          file.setPositionSync(payload + consumed);
        }
        if (consumed != size) return null;
      }
      at = payload + size + (size & 1);
    }
    if (dataStart == 0 ||
        rate <= 0 ||
        channels <= 0 ||
        channels > 8 ||
        !((format == 1 && bits == 16) || (format == 3 && bits == 32)))
      return null;
    final frameBytes = channels * (bits ~/ 8);
    final totalFrames = dataSize ~/ frameBytes;
    if (totalFrames <= 0) return null;
    if (maps.isEmpty) {
      maps.add((
        start: 0,
        duration: totalFrames,
        steps: 0,
        baseSteps: 0,
        baseFrames: totalFrames
      ));
    }
    final parts = <MicLanePart>[];
    for (final map in maps) {
      if (map.start + map.duration > totalFrames) return null;
      final frames = math.min(map.duration, map.baseFrames);
      const bins = 384;
      final peaks = Float32List(bins);
      file.setPositionSync(dataStart + map.start * frameBytes);
      for (var first = 0; first < frames;) {
        final n = math.min(4096, frames - first);
        final block = _bytes(file, n * frameBytes);
        for (var j = 0; j < n; j++) {
          var peak = 0.0;
          for (var channel = 0; channel < channels; channel++) {
            final offset = j * frameBytes + channel * (bits ~/ 8);
            final value = format == 1
                ? block.getInt16(offset, Endian.little) / 32768.0
                : block.getFloat32(offset, Endian.little);
            if (value.isFinite) peak = math.max(peak, value.abs());
          }
          final bin = math.min(bins - 1, (first + j) * bins ~/ frames);
          peaks[bin] = math.max(peaks[bin], peak.clamp(0.0, 1.0));
        }
        first += n;
      }
      parts.add(MicLanePart(map.start, map.duration, map.steps, map.baseSteps,
          map.baseFrames, peaks));
    }
    return MicLaneAsset(rate, parts);
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  } on RangeError {
    return null;
  } finally {
    file?.closeSync();
  }
}
