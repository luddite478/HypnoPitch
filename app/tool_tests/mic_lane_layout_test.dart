import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/state/sequencer/mic_lane_layout.dart';
import 'package:hypnopitch/state/sequencer/mic_lane_asset.dart';
import 'dart:typed_data';

void main() {
  test('Song pitch scales the whole take before section windows are applied',
      () {
    final parts = [
      MicLanePart(0, 48000, 8, 8, 48000, Float32List(0)),
      MicLanePart(48000, 48000, 8, 8, 48000, Float32List(0)),
    ];
    MicLaneSongProjection project(double pitch, int section) =>
        MicLaneSongProjection.resolve(
            parts: parts,
            sampleRate: 48000,
            bpm: 120,
            pitch: pitch,
            firstFrame: 0,
            originStep: 0,
            sectionStep: section * 8,
            sectionSteps: 8,
            repeats: 1);
    final slowFirst = project(.5, 0).slices.single;
    final slowSecond = project(.5, 1).slices.single;
    expect(slowFirst.part, 0);
    expect(slowFirst.sourceStart, 0);
    expect(slowFirst.sourceEnd, .5);
    expect(slowSecond.part, 0); // Continuation, not the second original part.
    expect(slowSecond.sourceStart, .5);
    expect(slowSecond.sourceEnd, 1);
    expect(project(.5, 2).slices.single.part, 1);
    final fast = project(2, 0).slices;
    expect(fast.map((s) => s.part), [0, 1]);
    expect(fast.map((s) => s.row), [0, 4]);
    expect(fast.map((s) => s.steps), [4, 4]);
    expect(project(2, 1).slices, isEmpty); // No false restart in section 2.
  });
  test('Song repeats and padding keep their place in the whole source map', () {
    final parts = [
      MicLanePart(12000, 72000, 12, 8, 48000, Float32List(0)),
      MicLanePart(84000, 48000, 8, 8, 48000, Float32List(0)),
    ];
    final p = MicLaneSongProjection.resolve(
        parts: parts,
        sampleRate: 48000,
        bpm: 120,
        pitch: .5,
        firstFrame: 12000,
        originStep: 2,
        sectionStep: 10,
        sectionSteps: 8,
        repeats: 3);
    expect(p.slices.map((s) => s.repeat), [0, 2]);
    expect(p.slices.map((s) => s.part), [0, 1]);
    expect(p.slices.first.row, 0);
    expect(p.slices.first.sourceStart, .5);
    expect(p.slices.first.sourceEnd, 1);
    expect(
        p.slices.last.row, 0); // Padding consumed eight steps, not a squeeze.
    expect(p.contains(7), isTrue);
  });
  test(
      'parts and progress follow source frames, including padding and section offsets',
      () {
    final parts = [
      MicLanePart(1000, 3000, 8, 6, 2000, Float32List(0)),
      MicLanePart(4000, 2000, 8, 8, 2000, Float32List(0)),
    ];
    MicLanePlaybackPosition at(int frame) => MicLanePlaybackPosition.resolve(
        frame: frame,
        parts: parts,
        firstFrame: 1000,
        periodFrames: 3000,
        count: 2);
    expect(at(2000).part, 0);
    expect(at(2000).progress, .5);
    expect(at(3500).progress, 1); // Padded silence stays at waveform end.
    expect(at(4500).part, 1);
    expect(at(4500).progress, .25);
    expect(at(999).part, -1);
    expect(at(6000).part, -1);
    // A loop wrap or seek is a new source frame, never an inferred repeat.
    expect(at(1000).part, 0);
    expect(at(1000).progress, 0);
  });
  test('full late punch-in keeps chronological waveform across the wrap', () {
    const lane = MicLaneLayout(14, 16, 16, wraps: true);
    expect(lane.spans, [
      (startRow: 14.0, steps: 2.0, sourceStart: 0.0, sourceEnd: .125),
      (startRow: 0.0, steps: 14.0, sourceStart: .125, sourceEnd: 1.0),
    ]);
    for (var row = 0; row < 16; row++) {
      expect(lane.contains(row), isTrue);
    }
  });
  test('partial wraps retain their empty gap and exact fractional end', () {
    const lane = MicLaneLayout(14, 3.5, 16, wraps: true);
    expect(lane.spans.last.steps, 1.5);
    expect(lane.contains(1), isTrue);
    expect(lane.contains(2), isFalse);
    expect(lane.contains(13), isFalse);
    expect(lane.spans.last.sourceEnd, 1);
  });
  test(
      'section expansion follows the actual one-shot tail without filling silence',
      () {
    const lane = MicLaneLayout(14, 4, 24, wraps: true);
    expect(lane.spans.single.steps, 4);
    expect(lane.contains(0), isFalse);
    expect(lane.contains(18), isFalse);
  });
  test('Song and bounded Sub-tracks crop at the end rather than wrap', () {
    const lane = MicLaneLayout(14, 16, 16, wraps: false);
    expect(lane.spans.single.sourceEnd, .125);
    expect(lane.contains(0), isFalse);
  });
}
