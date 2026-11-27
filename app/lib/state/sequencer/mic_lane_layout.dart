import 'dart:math' as math;
import 'mic_lane_asset.dart';

/// Source-frame position, independent of transport repeats and past pitch edits.
class MicLanePlaybackPosition {
  final int part;
  final double progress;
  const MicLanePlaybackPosition(this.part, this.progress);
  static const inactive = MicLanePlaybackPosition(-1, 0);

  static MicLanePlaybackPosition resolve(
      {required int frame,
      required List<MicLanePart> parts,
      required int firstFrame,
      required int periodFrames,
      required int count}) {
    if (frame < 0 || count <= 0) return inactive;
    if (parts.isNotEmpty) {
      for (var i = 0; i < math.min(count, parts.length); i++) {
        final p = parts[i];
        if (frame >= p.startFrame && frame < p.startFrame + p.durationFrames) {
          final visible =
              p.originalFrames > 0 ? p.originalFrames : p.durationFrames;
          return MicLanePlaybackPosition(i,
              ((frame - p.startFrame) / math.max(1, visible)).clamp(0.0, 1.0));
        }
      }
      return inactive;
    }
    final relative = frame - firstFrame;
    if (periodFrames <= 0 || relative < 0 || relative >= periodFrames * count)
      return inactive;
    return MicLanePlaybackPosition(
        relative ~/ periodFrames, (relative % periodFrames) / periodFrames);
  }
}

/// Visible pieces of one chronological recording. A loop tail continues at row
/// zero; its waveform keeps the same time scale on both sides of the wrap.
typedef MicLaneSpan = ({
  double startRow,
  double steps,
  double sourceStart,
  double sourceEnd,
});

class MicLaneLayout {
  final int anchorRow, sectionSteps;
  final double durationSteps;
  final bool wraps;

  const MicLaneLayout(this.anchorRow, this.durationSteps, this.sectionSteps,
      {required this.wraps});

  List<MicLaneSpan> get spans {
    if (anchorRow < 0 || anchorRow >= sectionSteps || durationSteps <= 0) {
      return const [];
    }
    final duration = math.min(durationSteps, sectionSteps.toDouble());
    final first = math.min(duration, (sectionSteps - anchorRow).toDouble());
    return [
      (
        startRow: anchorRow.toDouble(),
        steps: first,
        sourceStart: 0,
        sourceEnd: first / durationSteps
      ),
      if (wraps && duration > first)
        (
          startRow: 0,
          steps: duration - first,
          sourceStart: first / durationSteps,
          sourceEnd: duration / durationSteps
        ),
    ];
  }

  bool contains(int row) => spans.any((span) =>
      row >= span.startRow.floor() &&
      row < (span.startRow + span.steps).ceil());
}

/// A source fragment on one repeat of a Song section. All fragments share the
/// take's origin and rate; changing the selected section never resets either.
class MicLaneSongSlice {
  final int repeat, part;
  final double row, steps, sourceStart, sourceEnd;
  const MicLaneSongSlice(this.repeat, this.part, this.row, this.steps,
      this.sourceStart, this.sourceEnd);
}

class MicLaneSongProjection {
  final List<MicLanePart> parts;
  final List<MicLaneSongSlice> slices;
  final int repeats, sectionSteps;
  const MicLaneSongProjection(
      this.parts, this.slices, this.repeats, this.sectionSteps);

  factory MicLaneSongProjection.resolve({
    required List<MicLanePart> parts,
    required int sampleRate,
    required int bpm,
    required double pitch,
    required int firstFrame,
    required double originStep,
    required double sectionStep,
    required int sectionSteps,
    required int repeats,
  }) {
    final rate = bpm * 4 / (60 * sampleRate * pitch);
    final slices = <MicLaneSongSlice>[];
    for (var repeat = 0; repeat < repeats; repeat++) {
      final window = sectionStep + repeat * sectionSteps;
      for (var i = 0; i < parts.length; i++) {
        final part = parts[i];
        // Padding advances time but has no waveform of its own.
        final frames = part.originalFrames > 0
            ? math.min(part.originalFrames, part.durationFrames)
            : part.durationFrames;
        final start = originStep + (part.startFrame - firstFrame) * rate;
        final duration = frames * rate;
        final from = math.max(start, window);
        final to = math.min(start + duration, window + sectionSteps);
        if (duration <= 0 || to <= from) continue;
        slices.add(MicLaneSongSlice(repeat, i, from - window, to - from,
            (from - start) / duration, (to - start) / duration));
      }
    }
    return MicLaneSongProjection(parts, slices, repeats, sectionSteps);
  }

  bool contains(int row) =>
      slices.any((s) => row >= s.row.floor() && row < (s.row + s.steps).ceil());
}
