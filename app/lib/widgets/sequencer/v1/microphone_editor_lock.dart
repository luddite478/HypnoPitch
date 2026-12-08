import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../../state/sequencer/mic_recording.dart';

/// Protect editable regions while leaving the recording controller reachable.
class MicrophoneEditorLock extends StatelessWidget {
  final Widget child;
  const MicrophoneEditorLock({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final locked = context
        .select<MicRecordingState?, bool>((mic) => mic?.lockEditor ?? false);
    return AbsorbPointer(absorbing: locked, child: child);
  }
}
