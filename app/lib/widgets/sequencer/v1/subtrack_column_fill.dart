import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../state/sequencer/mic_lane_asset.dart';
import '../../../state/sequencer/mic_lane_layout.dart';
import '../../../utils/app_colors.dart';
import '../../peak_strokes.dart';

/// A complete vertical mic lane. A page holds at most four waveform strips.
class SubtrackColumnFill extends StatelessWidget {
  final int passCount, activePass, songLoops, laneSteps;
  final bool songMode, muted, soloed, recording, continuesBefore;
  final double sourceStart, sourceEnd;
  final Color color;
  final List<MicLanePart> parts;
  final double? playbackProgress;
  final double? volume;
  final double pan;
  final MicLaneSongProjection? songProjection;

  const SubtrackColumnFill({
    super.key,
    required this.passCount,
    required this.activePass,
    required this.songLoops,
    required this.songMode,
    required this.color,
    this.parts = const [],
    this.laneSteps = 0,
    this.volume,
    this.pan = -1,
    this.muted = false,
    this.soloed = false,
    this.recording = false,
    this.continuesBefore = false,
    this.sourceStart = 0,
    this.sourceEnd = 1,
    this.playbackProgress,
    this.songProjection,
  });

  @override
  Widget build(BuildContext context) {
    final appearance = AppColors.of(context);
    final level = volume;
    final tint = _RecordingTint(
      background: appearance.sequencerCellEmpty,
      identity: color,
      event: level != null && appearance.isScore
          ? appearance.eventFill(color, volume: level)
          : null,
      pan: level == null
          ? null
          : appearance.scoreEventPanGradient(
              color,
              volume: level,
              pan: pan,
            ),
    );
    final page = activePass < 0 ? 0 : activePass ~/ 4;
    final lastPage = math.max(0, (passCount - 1) ~/ 4);
    final visiblePage = page.clamp(0, lastPage);
    return ClipRect(
      child: Stack(fit: StackFit.expand, children: [
        if (songProjection != null)
          CustomPaint(
              painter: _SongTakePainter(songProjection!, activePass,
                  playbackProgress, tint, continuesBefore),
              child: const SizedBox.expand())
        else
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween<Offset>(
                        begin: const Offset(0.18, 0), end: Offset.zero)
                    .animate(animation),
                child: child,
              ),
            ),
            child: CustomPaint(
              key: ValueKey(visiblePage),
              painter: _SubtrackPainter(
                  passCount,
                  activePass,
                  songLoops,
                  songMode,
                  tint,
                  parts,
                  visiblePage * 4,
                  laneSteps,
                  sourceStart,
                  sourceEnd),
              child: const SizedBox.expand(),
            ),
          ),
        if (muted || soloed)
          ColoredBox(
            key: ValueKey(muted ? 'mic-lane-muted' : 'mic-lane-soloed'),
            color: muted
                ? Colors.black.withValues(alpha: 0.26)
                : const Color(0xFFF4D35E).withValues(alpha: 0.18),
          ),
        if (recording) const _RecordingLanePulse(),
      ]),
    );
  }
}

class _RecordingLanePulse extends StatefulWidget {
  const _RecordingLanePulse();

  @override
  State<_RecordingLanePulse> createState() => _RecordingLanePulseState();
}

class _RecordingLanePulseState extends State<_RecordingLanePulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    lowerBound: 0.35,
    upperBound: 1,
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Recording microphone',
        child: AnimatedBuilder(
          animation: _pulse,
          builder: (context, _) => Opacity(
            key: const ValueKey('mic-lane-recording-pulse'),
            opacity: _pulse.value,
            child: Stack(fit: StackFit.expand, children: [
              ColoredBox(color: Colors.red.withValues(alpha: 0.06)),
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: 3,
                child: ColoredBox(color: Colors.red.shade400),
              ),
              Positioned(
                top: 3,
                right: 5,
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: Colors.red.shade400,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ]),
          ),
        ),
      );
}

class MicLaneCounter extends StatelessWidget {
  final String label;
  const MicLaneCounter({super.key, required this.label});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.045)),
        child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Center(
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      child: Text(label,
                          key: ValueKey(label),
                          maxLines: 1,
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.68),
                              fontSize: 10,
                              fontWeight: FontWeight.w500)),
                    )))),
      );
}

class _RecordingTint {
  const _RecordingTint({
    required this.background,
    required this.identity,
    required this.event,
    required this.pan,
  });

  final Color background;
  final Color identity;
  final Color? event;
  final LinearGradient? pan;

  Paint stripPaint(double width,
      {required bool playing, bool beyondSong = false}) {
    if (beyondSong) {
      return Paint()
        ..color =
            Color.alphaBlend(Colors.grey.withValues(alpha: .10), background);
    }
    final fill = event;
    if (fill == null) {
      return Paint()
        ..color = Color.alphaBlend(
          identity.withValues(alpha: playing ? .34 : .18),
          background,
        );
    }

    // Pan spans the whole recording. Keep idle strips dim enough for the
    // playing strip to stand out even on the quiet side at full pan.
    final strength = playing ? 1.0 : .36;
    final gradient = pan;
    if (gradient == null) {
      return Paint()..color = Color.lerp(background, fill, strength)!;
    }
    return Paint()
      ..shader = LinearGradient(
        begin: gradient.begin,
        end: gradient.end,
        stops: gradient.stops,
        colors: [
          for (final stop in gradient.colors)
            Color.lerp(background, stop, strength)!,
        ],
      ).createShader(Rect.fromLTWH(0, 0, width, 1));
  }

  @override
  bool operator ==(Object other) =>
      other is _RecordingTint &&
      background == other.background &&
      identity == other.identity &&
      event == other.event &&
      pan == other.pan;

  @override
  int get hashCode => Object.hash(background, identity, event, pan);
}

class _SubtrackPainter extends CustomPainter {
  final int count, active, songLoops, first, laneSteps;
  final bool songMode;
  final double sourceStart, sourceEnd;
  final _RecordingTint tint;
  final List<MicLanePart> parts;
  const _SubtrackPainter(
      this.count,
      this.active,
      this.songLoops,
      this.songMode,
      this.tint,
      this.parts,
      this.first,
      this.laneSteps,
      this.sourceStart,
      this.sourceEnd);

  @override
  void paint(Canvas canvas, Size size) {
    if (count <= 0 || size.isEmpty || sourceEnd <= sourceStart) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final fullHeight = size.height / (sourceEnd - sourceStart);
    canvas.translate(0, -sourceStart * fullHeight);
    size = Size(size.width, fullHeight);
    final visible = math.min(count, 4);
    final width = size.width / visible;
    final activeTint = tint.stripPaint(size.width, playing: true);
    final idleTint = tint.stripPaint(size.width, playing: false);
    final beyondTint =
        tint.stripPaint(size.width, playing: false, beyondSong: true);
    for (var i = 0; i < visible; i++) {
      final pass = first + i;
      if (pass >= count) continue;
      final playing = pass == active;
      final beyondSong = songMode && pass >= songLoops && !playing;
      final part = pass < parts.length ? parts[pass] : null;
      final height = part != null && part.visibleSteps > 0 && laneSteps > 0
          ? size.height * part.visibleSteps / laneSteps
          : size.height;
      canvas.drawRect(
          Rect.fromLTWH(i * width, 0, width, height),
          beyondSong
              ? beyondTint
              : playing
                  ? activeTint
                  : idleTint);
      if (part != null && part.peaks.isNotEmpty) {
        drawVerticalPeakStrokes(
            canvas: canvas,
            bounds: Rect.fromLTWH(i * width, 0, width, height),
            peaks: part.peaks,
            color: Colors.white.withValues(
                alpha: beyondSong
                    ? 0.14
                    : playing
                        ? 0.55
                        : 0.34));
      }
      if (i > 0) {
        canvas.drawLine(
            Offset(i * width, 0),
            Offset(i * width, height),
            Paint()
              ..color = Colors.white.withValues(alpha: 0.08)
              ..strokeWidth = 0.5);
      }
    }
    if (count > 4) {
      final paint = Paint()..color = Colors.white.withValues(alpha: 0.18);
      if (first > 0)
        canvas.drawRect(Rect.fromLTWH(0, 0, 1, size.height), paint);
      if (first + visible < count) {
        canvas.drawRect(
            Rect.fromLTWH(size.width - 1, 0, 1, size.height), paint);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SubtrackPainter old) =>
      old.sourceStart != sourceStart ||
      old.sourceEnd != sourceEnd ||
      old.count != count ||
      old.active != active ||
      old.songLoops != songLoops ||
      old.songMode != songMode ||
      old.tint != tint ||
      old.parts != parts ||
      old.first != first ||
      old.laneSteps != laneSteps;
}

/// Fold the full take onto section repeats without restarting the source map at
/// a section boundary. A source part can occupy several repeats or sections.
class _SongTakePainter extends CustomPainter {
  final MicLaneSongProjection projection;
  final int activePart;
  final double? progress;
  final _RecordingTint tint;
  final bool continuesBefore;
  const _SongTakePainter(
    this.projection,
    this.activePart,
    this.progress,
    this.tint,
    this.continuesBefore,
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || projection.sectionSteps <= 0) return;
    final active = projection.slices
        .where((s) =>
            s.part == activePart &&
            progress != null &&
            progress! >= s.sourceStart &&
            progress! < s.sourceEnd)
        .firstOrNull;
    final page = (active?.repeat ?? 0) ~/ 4;
    final first = page * 4;
    final visible = math.min(4, projection.repeats - first);
    if (visible <= 0) return;
    final width = size.width / visible;
    final rowHeight = size.height / projection.sectionSteps;
    final activeTint = tint.stripPaint(size.width, playing: true);
    final idleTint = tint.stripPaint(size.width, playing: false);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (final slice in projection.slices) {
      if (slice.repeat < first || slice.repeat >= first + visible) continue;
      final x = (slice.repeat - first) * width;
      final top = slice.row * rowHeight;
      final height = slice.steps * rowHeight;
      final playing = identical(slice, active);
      canvas.drawRect(Rect.fromLTWH(x, top, width, height),
          playing ? activeTint : idleTint);
      final peaks = projection.parts[slice.part].peaks;
      if (peaks.length > 1) {
        drawVerticalPeakStrokes(
            canvas: canvas,
            bounds: Rect.fromLTWH(x, top, width, height),
            peaks: peaks,
            sourceStart: slice.sourceStart,
            sourceEnd: slice.sourceEnd,
            color: Colors.white.withValues(alpha: playing ? .8 : .45));
      }
      if (!(continuesBefore && slice.row < 0.0001))
        canvas.drawLine(
            Offset(x, top),
            Offset(x + width, top),
            Paint()
              ..color = Colors.white.withValues(alpha: .25)
              ..strokeWidth = 1);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SongTakePainter oldDelegate) =>
      projection != oldDelegate.projection ||
      activePart != oldDelegate.activePart ||
      progress != oldDelegate.progress ||
      tint != oldDelegate.tint ||
      continuesBefore != oldDelegate.continuesBefore;
}
