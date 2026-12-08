class MicRecordingSection {
  final int section, step, steps, repeats, originalSample;
  const MicRecordingSection({
    required this.section,
    required this.step,
    required this.steps,
    required this.repeats,
    required this.originalSample,
  });
}

class MicRecordingTarget {
  final int section, step, col, slot, originalSample;
  const MicRecordingTarget({
    required this.section,
    required this.step,
    required this.col,
    required this.slot,
    required this.originalSample,
  });
}

/// Reserve every destination before capture: no slot reuse or mid-song edits.
List<MicRecordingTarget> planMicRecording({
  required List<MicRecordingSection> sections,
  required List<int> freeSlots,
  required int col,
  required int bpm,
  bool singleSongAsset = false,
}) {
  final requiredSlots = singleSongAsset ? 1 : sections.length;
  if (freeSlots.toSet().length < requiredSlots) {
    throw StateError(
        'Free $requiredSlots sample-bank slots before recording.');
  }
  if (bpm <= 0 || sections.any((s) => s.steps <= 0 || s.repeats <= 0)) {
    throw StateError('Invalid microphone recording timeline.');
  }
  final slots = freeSlots.toSet().toList();
  return [
    for (var i = 0; i < sections.length; i++)
      MicRecordingTarget(
        section: sections[i].section,
        step: sections[i].step,
        col: col,
        slot: slots[singleSongAsset ? 0 : i],
        originalSample: sections[i].originalSample,
      ),
  ];
}
