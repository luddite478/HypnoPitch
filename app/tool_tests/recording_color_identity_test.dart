import 'dart:ffi' as ffi;
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/ffi/sample_bank_bindings.dart';
import '../lib/state/sequencer/sample_bank.dart';
import '../lib/state/sequencer/recording_color_identity.dart';

class _Bank implements SampleBankBindings {
  final samples = calloc<Sample>(101);
  int version = 2;
  @override
  void Function() get sampleBankInit => () {};
  @override
  int Function() get stateVersion => () => version;
  @override
  int Function() get stateSize => () => ffi.sizeOf<NativeSampleBankState>();
  @override
  int Function(ffi.Pointer<NativeSampleBankState>, int) get readState =>
      (out, _) {
        out.ref.version = version;
        out.ref.max_slots = 101;
        out.ref.loaded_count = 1;
        out.ref.samples_ptr = samples;
        return 1;
      };
  void load(int slot, String id) {
    for (var i = 0; i < 101; i++) samples[i].loaded = 0;
    final sample = samples[slot];
    sample.loaded = 1;
    sample.mic_mode = 2;
    sample.settings.volume = sample.settings.pitch = 1;
    for (var i = 0; i < SAMPLE_MAX_ID; i++) {
      sample.sample_id[i] = i < id.length ? id.codeUnitAt(i) : 0;
    }
    version += 2;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => dotenv.testLoad(fileInput: 'LOG_LEVEL=error'));
  test('native-compatible take key survives successive unique asset IDs', () {
    expect(recordingColorIdentity('hello'), 'a430d84680aabd0b');
    final key = recordingColorIdentity('project_mic_original');
    expect(recordingColorIdentity('project_mic_edit_100_take_$key'), key);
    expect(recordingColorIdentity('project_mic_edit_200_take_$key'), key);
    expect(recordingColorIdentity('another take'), isNot(key));
  });
  test('recording color survives slot moves, Undo, reuse and saved colors', () {
    final bank = _Bank()..load(2, 'project_mic_original');
    final state = SampleBankState(bindings: bank);
    addTearDown(() {
      state.dispose();
      calloc.free(bank.samples);
    });
    const color = Color(0xFF156789), other = Color(0xFFAB1234);
    state.setSampleColor(2, color);
    final key = recordingColorIdentity('project_mic_original');
    bank.load(7, 'project_mic_edit_100_take_$key');
    state.syncSampleBankState();
    expect(state.uiBankColors[7], color);
    bank.load(2, 'project_mic_original'); // Undo.
    state.syncSampleBankState();
    expect(state.uiBankColors[2], color);
    bank.load(7, 'unrelated_take');
    state.setSampleColor(7, other);
    bank.load(7, 'project_mic_edit_200_take_$key');
    state.syncSampleBankState();
    expect(state.uiBankColors[7], color);
    state.clearAllColors(); // Reopen uses the existing saved per-slot colors.
    state.setSampleColor(7, color);
    bank.load(9, 'project_mic_edit_300_take_$key');
    state.syncSampleBankState();
    expect(state.uiBankColors[9], color);
  });
}
