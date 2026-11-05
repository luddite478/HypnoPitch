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

/// Reserve every destination before playback: no slot reuse or mid-song edits.
List<MicRecordingTarget> planMicRecording({
  required List<MicRecordingSection> sections,
  required List<int> freeSlots,
  required int col,
  required int bpm,
}) {
  if (freeSlots.toSet().length < sections.length) {
    throw StateError(
        'Free ${sections.length} sample-bank slots before recording.');
  }
  if (bpm <= 0 || sections.any((s) => s.steps <= 0 || s.repeats <= 0)) {
    throw StateError('Invalid microphone recording timeline.');
  }
  final slots = freeSlots.toSet().toList();
  return [
    for (var i = 0; i < sections.length; i++)
      if (sections[i].steps * sections[i].repeats * 60 / (bpm * 4) > 30)
        throw StateError(
            'Section ${sections[i].section + 1}, including repeats, '
            'must be 30 seconds or less for microphone recording.')
      else
        MicRecordingTarget(
          section: sections[i].section,
          step: sections[i].step,
          col: col,
          slot: slots[i],
          originalSample: sections[i].originalSample,
        ),
  ];
}
