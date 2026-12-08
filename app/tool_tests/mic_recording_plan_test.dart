import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/state/sequencer/mic_recording_plan.dart';

void main() {
  const sections = [
    MicRecordingSection(
        section: 2, step: 32, steps: 16, repeats: 4, originalSample: 7),
    MicRecordingSection(
        section: 3, step: 48, steps: 24, repeats: 2, originalSample: -1),
  ];
  test('song reserves distinct slots in the same column for unequal sections',
      () {
    final plan = planMicRecording(
        sections: sections, freeSlots: [10, 11], col: 5, bpm: 120);
    expect(plan.map((t) => t.section), [2, 3]);
    expect(plan.map((t) => t.step), [32, 48]);
    expect(plan.map((t) => t.slot), [10, 11]);
    expect(plan.map((t) => t.col), [5, 5]);
    expect(plan.first.originalSample, 7);
  });
  test('continuous Song take reserves one slot across its sections', () {
    final plan = planMicRecording(
        sections: sections, freeSlots: [10], col: 5, bpm: 120,
        singleSongAsset: true);
    expect(plan.map((target) => target.slot), [10, 10]);
    expect(plan.map((target) => target.section), [2, 3]);
  });
  test('insufficient or duplicate slots fail before playback can start', () {
    for (final slots in [
      [10],
      [10, 10]
    ]) {
      expect(
          () => planMicRecording(
              sections: sections, freeSlots: slots, col: 1, bpm: 120),
          throwsStateError);
    }
  });
  test('long sections and repeats have no artificial recording duration cap',
      () {
    for (final repeats in [16, 30, 31, 100]) {
      final plan = planMicRecording(
        sections: [
          MicRecordingSection(
              section: 0,
              step: 0,
              steps: 64,
              repeats: repeats,
              originalSample: -1)
        ],
        freeSlots: [9],
        col: 0,
        bpm: 15,
      );
      expect(plan.single.section, 0);
    }
  });
  test('invalid timeline still fails before recording', () {
    expect(
        () => planMicRecording(
            sections: sections, freeSlots: [10, 11], col: 1, bpm: 0),
        throwsStateError);
  });
  test('loop capture keeps the punch-in row and reserves just one slot', () {
    final plan = planMicRecording(
      sections: const [
        MicRecordingSection(
            section: 0, step: 7, steps: 16, repeats: 1, originalSample: -1)
      ],
      freeSlots: [9],
      col: 2,
      bpm: 120,
    );
    expect(plan.single.step, 7);
    expect(plan.single.slot, 9);
  });
}
