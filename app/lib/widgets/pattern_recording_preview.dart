import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../state/sequencer/mic_lane_asset.dart';
import '../state/sequencer/mic_lane_layout.dart';
import '../utils/local_audio_path.dart';
import 'peak_strokes.dart';

bool isPreviewRecording(Map<String, dynamic> sample) {
  final id = sample['sample_id'] as String? ?? '';
  final path = sample['file_path'] as String? ?? '';
  return (sample['mic_mode'] as num? ?? -1) >= 0 ||
      id.startsWith('project_mic_') ||
      id.startsWith('recording_') ||
      path.contains('/Microphone/') ||
      path.contains('/Documents/recordings/');
}

/// Real, reduced waveform peaks using saved clip boundaries and project colors.
class PatternRecordingPreview extends StatefulWidget {
  final Map<String, dynamic> source;
  final int startStep, sectionSteps, rows, columns;
  final List<Color> colors;
  final List<int> layerBoundaries;

  const PatternRecordingPreview({
    super.key,
    required this.source,
    required this.startStep,
    required this.sectionSteps,
    required this.rows,
    required this.columns,
    required this.colors,
    required this.layerBoundaries,
  });

  @override
  State<PatternRecordingPreview> createState() =>
      _PatternRecordingPreviewState();
}

class _PatternRecordingPreviewState extends State<PatternRecordingPreview> {
  late Future<Map<String, MicLaneAsset>> _waveforms;

  List<dynamic> get _samples =>
      (widget.source['sample_bank'] as Map<String, dynamic>?)?['samples']
          as List<dynamic>? ??
      const [];

  Iterable<
      ({
        int row,
        int col,
        Map<String, dynamic> cell,
        Map<String, dynamic> sample,
        int slot
      })> get _anchors sync* {
    final cells = (widget.source['table']
            as Map<String, dynamic>?)?['table_cells'] as List<dynamic>? ??
        const [];
    final samples = _samples;
    final end = math.min(widget.startStep + widget.sectionSteps, cells.length);
    for (var row = widget.startStep; row < end; row++) {
      final columns = cells[row] as List<dynamic>;
      for (var col = 0; col < math.min(widget.columns, columns.length); col++) {
        final cell = columns[col] as Map<String, dynamic>;
        final slot = cell['sample_slot'] as int? ?? -1;
        if (slot < 0 || slot >= samples.length) continue;
        final sample = samples[slot] as Map<String, dynamic>;
        if (sample['loaded'] == false || !isPreviewRecording(sample)) continue;
        yield (
          row: row - widget.startStep,
          col: col,
          cell: cell,
          sample: sample,
          slot: slot
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _waveforms = _loadWaveforms();
  }

  @override
  void didUpdateWidget(covariant PatternRecordingPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source) ||
        widget.columns != oldWidget.columns ||
        widget.sectionSteps != oldWidget.sectionSteps ||
        widget.startStep != oldWidget.startStep) {
      _waveforms = _loadWaveforms();
    }
  }

  Future<Map<String, MicLaneAsset>> _loadWaveforms() async {
    final paths = _anchors
        .map((a) => a.sample['file_path'] as String? ?? '')
        .where((path) => path.isNotEmpty)
        .toSet();
    final result = <String, MicLaneAsset>{};
    for (final path in paths) {
      final asset = await _PreviewWaveformCache.load(path);
      if (asset != null) result[path] = asset;
    }
    return result;
  }

  List<_PreviewStrip> _strips(Map<String, MicLaneAsset> assets) {
    final playback = widget.source['playback'] as Map<String, dynamic>? ?? {};
    final bpm = (playback['bpm'] as num? ?? 120).toDouble();
    final songMode =
        playback['song_mode'] == true || playback['song_mode'] == 1;
    final result = <_PreviewStrip>[];
    for (final anchor in _anchors) {
      final cell = anchor.cell;
      final sample = anchor.sample;
      final asset = assets[sample['file_path']];
      final mode = sample['mic_mode'] as int? ?? -1;
      final count = math.max(
          1,
          (cell['mic_pass_count'] as int? ?? 0) > 0
              ? cell['mic_pass_count'] as int
              : sample['mic_pass_count'] as int? ?? 1);
      final parts =
          asset?.partsAt(cell['mic_start_frame'] as int? ?? 0, count) ??
              const <MicLanePart>[];
      final cellSettings = cell['settings'] as Map<String, dynamic>? ?? {};
      final settings = sample['settings'] as Map<String, dynamic>? ?? {};
      var pitch = (cellSettings['pitch'] as num? ?? 0).toDouble();
      if (pitch <= 0) pitch = (settings['pitch'] as num? ?? 1).toDouble();
      if (!pitch.isFinite || pitch <= 0) pitch = 1;
      final effectivePitch = math.pow(
          2, (12 * math.log(pitch) / math.ln2).round().clamp(-60, 66) / 12);
      final sectionFrames = cell['mic_section_frames'] as int? ?? 0;
      final fallbackFrames = sectionFrames > 0
          ? sectionFrames / count
          : (sample['mic_period_frames'] as num? ?? 0).toDouble();
      final lanes = mode == 2 ? math.min(4, count) : 1;
      for (var partIndex = 0; partIndex < lanes; partIndex++) {
        final part = partIndex < parts.length ? parts[partIndex] : null;
        final frames = part == null
            ? fallbackFrames
            : math.min(part.durationFrames, part.originalFrames).toDouble();
        final duration = frames > 0 && bpm > 0
            ? frames *
                bpm *
                4 /
                (60 * (asset?.sampleRate ?? 48000) * effectivePitch)
            : 1.0;
        final layout = MicLaneLayout(anchor.row, duration, widget.sectionSteps,
            wraps: (mode == 0 || mode == 1) && !songMode);
        for (final span in layout.spans) {
          if (span.startRow >= widget.rows) continue;
          result.add(_PreviewStrip(
              anchor.col,
              partIndex,
              lanes,
              span,
              anchor.slot < widget.colors.length
                  ? widget.colors[anchor.slot]
                  : Colors.grey,
              part?.peaks ?? Float32List(0)));
        }
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: FutureBuilder<Map<String, MicLaneAsset>>(
        future: _waveforms,
        builder: (context, snapshot) => CustomPaint(
          painter: _RecordingPreviewPainter(
            _strips(snapshot.data ?? const {}),
            widget.rows,
            widget.columns,
            widget.layerBoundaries,
          ),
        ),
      ),
    );
  }
}

/// Shared across cards and scroll remounts. Changed files get fresh peaks.
class _PreviewWaveformCache {
  static final _assets =
      <({String path, int size, int modified}), Future<MicLaneAsset?>>{};

  static Future<MicLaneAsset?> load(String storedPath) async {
    final path = await LocalAudioPath.resolve(storedPath);
    if (path == null) return null;
    try {
      final stat = await File(path).stat();
      final key = (
        path: path,
        size: stat.size,
        modified: stat.modified.microsecondsSinceEpoch
      );
      final cached = _assets.remove(key);
      final future = cached ?? MicLaneAsset.load(path);
      _assets[key] = future;
      while (_assets.length > 24) {
        _assets.remove(_assets.keys.first);
      }
      return await future;
    } on FileSystemException {
      return null;
    }
  }
}

class _PreviewStrip {
  final int column, part, count;
  final MicLaneSpan span;
  final Color color;
  final Float32List peaks;
  const _PreviewStrip(
      this.column, this.part, this.count, this.span, this.color, this.peaks);
}

class _RecordingPreviewPainter extends CustomPainter {
  final List<_PreviewStrip> strips;
  final int rows, columns;
  final List<int> boundaries;
  const _RecordingPreviewPainter(
      this.strips, this.rows, this.columns, this.boundaries);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || rows <= 0 || columns <= 0) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final rowHeight = size.height / rows;
    final colWidth = size.width / columns;
    for (final strip in strips) {
      final leftInset =
          strip.column > 0 && boundaries.contains(strip.column - 1) ? 0.0 : 0.4;
      final rightInset =
          boundaries.contains(strip.column) && strip.column < columns - 1
              ? 0.8
              : 0.4;
      final laneWidth = (colWidth - leftInset - rightInset) / strip.count;
      if (laneWidth <= 0) continue;
      final top = strip.span.startRow * rowHeight + 0.4;
      final height = math.max(0.0, strip.span.steps * rowHeight - 0.8);
      if (height <= 0) continue;
      final rect = Rect.fromLTWH(
          strip.column * colWidth + leftInset + strip.part * laneWidth,
          top,
          laneWidth,
          height);
      final visible = rect.intersect(Offset.zero & size);
      if (visible.isEmpty) continue;
      final rounded = RRect.fromRectAndRadius(rect, const Radius.circular(2));
      canvas.drawRRect(
          rounded, Paint()..color = strip.color.withValues(alpha: 0.30));
      canvas.drawRRect(
          rounded,
          Paint()
            ..color = strip.color.withValues(alpha: 0.58)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.6);
      // Keep the colored clip while peaks load; never invent sound in pauses.
      if (strip.peaks.isEmpty) continue;
      drawVerticalPeakStrokes(
          canvas: canvas,
          bounds: rect,
          peaks: strip.peaks,
          sourceStart: strip.span.sourceStart,
          sourceEnd: strip.span.sourceEnd,
          color: Color.lerp(strip.color, Colors.white, 0.72)!
              .withValues(alpha: 0.85));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RecordingPreviewPainter oldDelegate) =>
      strips != oldDelegate.strips ||
      rows != oldDelegate.rows ||
      columns != oldDelegate.columns ||
      boundaries != oldDelegate.boundaries;
}
