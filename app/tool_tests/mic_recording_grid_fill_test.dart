import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/state/sequencer/mic_recording_grid_fill.dart';

void main() {
  const fill =
      MicRecordingGridFill(section: 1, startStep: 20, col: 5, sampleSlot: 12);
  test('fill starts at the reserved cell and follows only its column below it',
      () {
    expect(fill.isStart(20, 5), isTrue);
    expect(fill.isStart(20, 4), isFalse);
    expect(fill.isTrail(19, 5, 24), isFalse);
    expect(fill.isTrail(20, 5, 24), isFalse);
    expect(fill.isTrail(21, 5, 24), isTrue);
    expect(fill.isTrail(24, 5, 24), isTrue);
    expect(fill.isTrail(25, 5, 24), isFalse);
    expect(fill.isTrail(22, 4, 24), isFalse);
  });
  test('cassette trail wraps around a stable anchor and retains recorded rows',
      () {
    const wrapped = MicRecordingGridFill(
        section: 1,
        startStep: 20,
        col: 5,
        sampleSlot: 12,
        recordedSteps: 14,
        sectionStartStep: 16,
        sectionStepCount: 16);
    expect(wrapped.isStart(20, 5), isTrue);
    expect(wrapped.isTrail(31, 5, 17), isTrue);
    expect(wrapped.isTrail(16, 5, 17), isTrue);
    expect(wrapped.isTrail(17, 5, 17), isTrue);
    expect(wrapped.isTrail(18, 5, 17), isFalse);
    expect(wrapped.isTrail(17, 4, 17), isFalse);
    expect(wrapped.isTrail(32, 5, 17), isFalse);
    const complete = MicRecordingGridFill(
        section: 1,
        startStep: 20,
        col: 5,
        sampleSlot: 12,
        recordedSteps: 16,
        sectionStartStep: 16,
        sectionStepCount: 16);
    expect(complete.isTrail(18, 5, 16), isTrue);
    expect(complete.isStart(20, 5), isTrue);
  });
}
