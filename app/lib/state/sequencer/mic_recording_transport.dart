enum MicRecordingPlayIntent { play, record }

/// REC stays latched through capture until explicitly stopped.
class MicRecordingTransportCycle {
  bool microphoneMode = false;
  bool armed = false;
  bool _queuedPlayback = false;

  MicRecordingPlayIntent get playIntent =>
      armed ? MicRecordingPlayIntent.record : MicRecordingPlayIntent.play;

  void selectMicrophoneMode() => microphoneMode = true;

  void selectSampleMode() {
    microphoneMode = false;
    disable();
  }

  void enable({bool arm = true}) {
    microphoneMode = true;
    armed = arm;
    _queuedPlayback = false;
  }

  void captureStarted() => armed = true;
  void captureStopped() => armed = false;
  void queuePlayback() => _queuedPlayback = true;

  bool sampleReady() {
    final play = _queuedPlayback;
    _queuedPlayback = false;
    return play;
  }

  void cancelPendingPlayback() => _queuedPlayback = false;

  void disable() {
    armed = false;
    _queuedPlayback = false;
  }
}
