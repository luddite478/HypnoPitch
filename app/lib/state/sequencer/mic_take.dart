import 'dart:ffi';
import 'table.dart';

class MicTakeAnchor {
  final int section, step, col, slot, firstFrame, frames, passes;
  const MicTakeAnchor(this.section, this.step, this.col, this.slot,
      this.firstFrame, this.frames, this.passes);
}

/// Adjacent anchors from one continuous take. Reusing a slot in another column
/// or after a source discontinuity does not link those recordings.
List<MicTakeAnchor> micTakeAnchors(TableState table, int col) {
  final anchors = <MicTakeAnchor>[];
  for (var section = 0; section < table.sectionsCount; section++) {
    final start = table.getSectionStartStep(section);
    final end = start + table.getSectionStepCount(section);
    for (var step = start; step < end; step++) {
      final ptr = table.getCellPointer(step, col);
      if (ptr.address == 0) continue;
      final c = ptr.ref;
      if (c.sample_slot >= 0 &&
          c.mic_pass_count > 0 &&
          c.mic_section_frames > 0) {
        anchors.add(MicTakeAnchor(section, step, col, c.sample_slot,
            c.mic_start_frame, c.mic_section_frames, c.mic_pass_count));
      }
    }
  }
  return anchors;
}

List<MicTakeAnchor> linkedMicTake(
    List<MicTakeAnchor> anchors, MicTakeAnchor anchor) {
  bool follows(MicTakeAnchor a, MicTakeAnchor b) =>
      b.section == a.section + 1 &&
      a.slot == b.slot &&
      a.col == b.col &&
      b.firstFrame == a.firstFrame + a.frames;
  final result = <MicTakeAnchor>[anchor];
  while (true) {
    final previous = anchors.where((a) => follows(a, result.first)).toList();
    if (previous.length != 1) break;
    result.insert(0, previous.single);
  }
  while (true) {
    final next = anchors.where((a) => follows(result.last, a)).toList();
    if (next.length != 1) break;
    result.add(next.single);
  }
  return result;
}
