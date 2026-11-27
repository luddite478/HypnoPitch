/// A temporary grid preview. It never writes samples into covered cells.
class MicRecordingGridFill {
  final int section, startStep, col, sampleSlot;
  final int activePass;
  final bool isSubtracks;
  final int? recordedSteps, sectionStepCount;
  final int sectionStartStep;
  const MicRecordingGridFill({
    required this.section,
    required this.startStep,
    required this.col,
    required this.sampleSlot,
    this.activePass = 0,
    this.isSubtracks = false,
    this.recordedSteps,
    this.sectionStartStep = 0,
    this.sectionStepCount,
  });

  bool isStart(int step, int column) => step == startStep && column == col;
  bool isTrail(int step, int column, int playhead) {
    if (column != col || step == startStep) return false;
    final count = sectionStepCount;
    if (recordedSteps != null && count != null && count > 0) {
      if (step < sectionStartStep || step >= sectionStartStep + count)
        return false;
      return (step - startStep) % count < recordedSteps!;
    }
    return step > startStep && step <= playhead;
  }

  @override
  bool operator ==(Object other) =>
      other is MicRecordingGridFill &&
      section == other.section &&
      startStep == other.startStep &&
      col == other.col &&
      sampleSlot == other.sampleSlot &&
      activePass == other.activePass &&
      isSubtracks == other.isSubtracks &&
      recordedSteps == other.recordedSteps &&
      sectionStartStep == other.sectionStartStep &&
      sectionStepCount == other.sectionStepCount;
  @override
  int get hashCode => Object.hash(
      section,
      startStep,
      col,
      sampleSlot,
      activePass,
      isSubtracks,
      recordedSteps,
      sectionStartStep,
      sectionStepCount);
}
