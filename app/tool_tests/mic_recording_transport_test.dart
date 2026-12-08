import 'package:flutter_test/flutter_test.dart';
import '../lib/state/sequencer/mic_recording_transport.dart';

void main() {
  test('MIC opens without arming; REC controls the next Play', () {
    final cycle = MicRecordingTransportCycle();
    cycle.selectMicrophoneMode();
    cycle.enable(arm: false);
    expect(cycle.microphoneMode, isTrue);
    expect(cycle.playIntent, MicRecordingPlayIntent.play);
    cycle.armed = true;
    expect(cycle.playIntent, MicRecordingPlayIntent.record);
    cycle.armed = false;
    expect(cycle.playIntent, MicRecordingPlayIntent.play);
  });

  test('SAMPLE disarms recording and clears queued playback', () {
    final cycle = MicRecordingTransportCycle()..enable();
    cycle.queuePlayback();
    cycle.selectSampleMode();
    expect(cycle.microphoneMode, isFalse);
    expect(cycle.playIntent, MicRecordingPlayIntent.play);
    expect(cycle.sampleReady(), isFalse);
    cycle.selectMicrophoneMode();
    expect(cycle.microphoneMode, isTrue);
    expect(cycle.armed, isFalse);
  });

  test('Play keeps REC latched until capture is stopped', () {
    final cycle = MicRecordingTransportCycle();
    expect(cycle.playIntent, MicRecordingPlayIntent.play);
    cycle.enable();
    expect(cycle.playIntent, MicRecordingPlayIntent.record);
    // Selection/setup can be retried without consuming the armed take.
    expect(cycle.armed, isTrue);
    cycle.captureStarted();
    expect(cycle.armed, isTrue);
    cycle.captureStopped();
    expect(cycle.armed, isFalse);
    expect(cycle.sampleReady(), isFalse);
    expect(cycle.playIntent, MicRecordingPlayIntent.play);
  });

  test('Play while saving is consumed once when the sample is ready', () {
    final cycle = MicRecordingTransportCycle()..enable();
    cycle.captureStarted();
    cycle.captureStopped();
    cycle.queuePlayback();
    cycle.queuePlayback();
    expect(cycle.sampleReady(), isTrue);
    expect(cycle.sampleReady(), isFalse);
    expect(cycle.playIntent, MicRecordingPlayIntent.play);
  });

  test('cancel and disabling prevent deferred playback', () {
    final cycle = MicRecordingTransportCycle()..enable();
    cycle.captureStarted();
    cycle.captureStopped();
    cycle.queuePlayback();
    cycle.cancelPendingPlayback();
    expect(cycle.sampleReady(), isFalse);
    cycle.enable();
    cycle.queuePlayback();
    cycle.disable();
    expect(cycle.sampleReady(), isFalse);
    expect(cycle.playIntent, MicRecordingPlayIntent.play);
  });

  test('explicitly arming another take restores recording on Play', () {
    final cycle = MicRecordingTransportCycle()..enable();
    cycle.captureStarted();
    cycle.captureStopped();
    cycle.armed = true;
    expect(cycle.playIntent, MicRecordingPlayIntent.record);
  });
}
