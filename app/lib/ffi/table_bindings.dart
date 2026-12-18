import 'dart:ffi' as ffi;

import 'native_library.dart';

// Native CellSettings structure matching C definition
final class CellSettings extends ffi.Struct {
  @ffi.Float()
  external double volume;

  @ffi.Float()
  external double pitch;

  @ffi.Float()
  external double pan;
}

// Native Cell structure matching C definition
final class Cell extends ffi.Struct {
  @ffi.Int32()
  external int sample_slot;

  external CellSettings settings;

  @ffi.Int32()
  external int is_processing;

  @ffi.Int32()
  external int play_once;

  @ffi.Int32()
  external int mic_start_frame;
  @ffi.Int32()
  external int mic_pass_count;
  @ffi.Int32()
  external int mic_section_frames;
}

// Native Section structure matching C definition
final class Section extends ffi.Struct {
  @ffi.Int32()
  external int start_step;

  @ffi.Int32()
  external int num_steps;

  @ffi.Int32()
  external int fade_in_ms;

  @ffi.Int32()
  external int fade_out_ms;

  @ffi.Int32()
  external int volume_percent;
}

// Native Layer structure matching C definition
final class Layer extends ffi.Struct {
  @ffi.Int32()
  external int len;
}

// Native PublicTableState structure for seqlock pattern
final class NativeBusDriveSettings extends ffi.Struct {
  @ffi.Float()
  external double gainDb;
  @ffi.Float()
  external double distortion;
}

final class NativeTableState extends ffi.Struct {
  @ffi.Uint32()
  external int version;

  // Dirty marker: increments when native table content changes.
  // This is distinct from `version` (seqlock consistency field).
  @ffi.Uint32()
  external int content_epoch;

  @ffi.Int32()
  external int sections_count;

  external ffi.Pointer<Cell> table_ptr;
  external ffi.Pointer<Section> sections_ptr;
  external ffi.Pointer<Layer> layers_ptr;
  external ffi.Pointer<NativeBusDriveSettings> layer_drive_ptr;
}

/// Data holder for section updates (used for bulk section updates)
class SectionData {
  final int startStep;
  final int numSteps;
  const SectionData({required this.startStep, required this.numSteps});
}

enum CellCommand {
  noteOff(-2, 'note_off', '===', 'NOTE OFF'),
  fade(-3, 'fade', '~~~', 'FADE');

  const CellCommand(this.tag, this.snapshotName, this.symbol, this.label);
  final int tag;
  final String snapshotName;
  final String symbol;
  final String label;

  static CellCommand? fromTag(int tag) => switch (tag) {
        -2 => noteOff,
        -3 => fade,
        _ => null,
      };

  static CellCommand? fromSnapshot(Object? name) => switch (name) {
        'note_off' => noteOff,
        'fade' => fade,
        _ => null,
      };
}

// Helper class to wrap cell data for Flutter consumption
class CellData {
  final int sampleSlot;
  final double volume;
  final double pitch;
  final double pan;
  final bool isProcessing;
  final bool playOnce;
  final int micStartFrame;
  final int micPassCount;
  final int micSectionFrames;

  const CellData({
    required this.sampleSlot,
    required this.volume,
    required this.pitch,
    required this.pan,
    required this.isProcessing,
    this.playOnce = false,
    this.micStartFrame = 0,
    this.micPassCount = 0,
    this.micSectionFrames = 0,
  });

  factory CellData.fromPointer(ffi.Pointer<Cell> cellPtr) {
    if (cellPtr == ffi.nullptr) {
      return const CellData(
        sampleSlot: -1,
        volume: 1.0,
        pitch: 1.0,
        pan: -1.0,
        isProcessing: false,
      );
    }

    final cell = cellPtr.ref;
    return CellData(
      sampleSlot: cell.sample_slot,
      volume: cell.settings.volume,
      pitch: cell.settings.pitch,
      pan: cell.settings.pan,
      isProcessing: cell.is_processing != 0,
      playOnce: cell.play_once != 0,
      micStartFrame: cell.mic_start_frame,
      micPassCount: cell.mic_pass_count,
      micSectionFrames: cell.mic_section_frames,
    );
  }

  CellCommand? get command => CellCommand.fromTag(sampleSlot);
  bool get isEmpty => sampleSlot == -1;
  bool get isNotEmpty => !isEmpty;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CellData &&
        other.sampleSlot == sampleSlot &&
        other.volume == volume &&
        other.pitch == pitch &&
        other.pan == pan &&
        other.isProcessing == isProcessing &&
        other.playOnce == playOnce &&
        other.micStartFrame == micStartFrame &&
        other.micPassCount == micPassCount &&
        other.micSectionFrames == micSectionFrames;
  }

  @override
  int get hashCode {
    return Object.hash(sampleSlot, volume, pitch, pan, isProcessing, playOnce,
        micStartFrame, micPassCount, micSectionFrames);
  }

  @override
  String toString() {
    if (isEmpty) return 'CellData(empty)';
    return 'CellData(slot: $sampleSlot, vol: ${volume.toStringAsFixed(2)}, pitch: ${pitch.toStringAsFixed(2)}, pan: ${pan.toStringAsFixed(2)})';
  }
}

/// FFI bindings for native table functions
enum SectionResizeAction { addRow, removeRow, doubleContents, halveContents }

class TableBindings {
  late final sectionId = NativeLibrary.instance
      .lookupFunction<ffi.Uint64 Function(ffi.Int32), int Function(int)>(
          'table_get_section_id');
  late final sectionIndexForId = NativeLibrary.instance
      .lookupFunction<ffi.Int32 Function(ffi.Uint64), int Function(int)>(
          'table_find_section_by_id');
  late final int Function(int, int, int, int) resizeSection =
      NativeLibrary.instance.lookupFunction<
          ffi.Int32 Function(ffi.Int32, ffi.Int32, ffi.Int32, ffi.Uint32),
          int Function(int, int, int, int)>('table_resize_section');
  late final int Function() resizeGeneration = NativeLibrary.instance
      .lookupFunction<ffi.Uint32 Function(), int Function()>(
          'table_resize_generation');
  late final void Function() cancelResize = NativeLibrary.instance
      .lookupFunction<ffi.Void Function(), void Function()>(
          'table_cancel_resize');
  late final int Function() stateVersion = NativeLibrary.instance
      .lookupFunction<ffi.Uint32 Function(), int Function()>(
          'table_get_version');
  late final int Function() stateSize = NativeLibrary.instance
      .lookupFunction<ffi.IntPtr Function(), int Function()>(
          'table_state_size');
  late final int Function(ffi.Pointer<NativeTableState>, int) readState =
      NativeLibrary.instance.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<NativeTableState>, ffi.Int32),
          int Function(ffi.Pointer<NativeTableState>, int)>('table_read_state');

  TableBindings() {
    final lib = NativeLibrary.instance;

    _tableInitPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function()>>('table_init');
    tableInit = _tableInitPtr.asFunction<void Function()>();

    _tableGetCellPtr = lib.lookup<
            ffi
            .NativeFunction<ffi.Pointer<Cell> Function(ffi.Int32, ffi.Int32)>>(
        'table_get_cell');
    tableGetCell =
        _tableGetCellPtr.asFunction<ffi.Pointer<Cell> Function(int, int)>();

    _tableSetCellPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32,
                ffi.Int32,
                ffi.Int32,
                ffi.Float,
                ffi.Float,
                ffi.Float,
                ffi.Int32,
                ffi.Int32)>>('table_set_cell_ex');
    tableSetCell = _tableSetCellPtr.asFunction<
        void Function(int, int, int, double, double, double, int, int)>();
    tableSetMicCellMetadata = lib.lookupFunction<
        ffi.Int32 Function(
            ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32),
        int Function(int, int, int, int, int)>('table_set_mic_cell_metadata');
    _tableSetCellSettingsPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Float, ffi.Float,
                ffi.Float, ffi.Int32)>>('table_set_cell_settings');
    tableSetCellSettings = _tableSetCellSettingsPtr
        .asFunction<void Function(int, int, double, double, double, int)>();
    _tableSetCellSampleSlotPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32,
                ffi.Int32)>>('table_set_cell_sample_slot');
    tableSetCellSampleSlot = _tableSetCellSampleSlotPtr
        .asFunction<void Function(int, int, int, int)>();

    _tableClearCellPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_clear_cell');
    tableClearCell =
        _tableClearCellPtr.asFunction<void Function(int, int, int)>();

    _tableClearAllCellsPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function()>>(
            'table_clear_all_cells');
    tableClearAllCells = _tableClearAllCellsPtr.asFunction<void Function()>();

    _tableDisableSunvoxSyncPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function()>>(
            'table_disable_sunvox_sync');
    tableDisableSunvoxSync =
        _tableDisableSunvoxSyncPtr.asFunction<void Function()>();

    _tableEnableSunvoxSyncPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function()>>(
            'table_enable_sunvox_sync');
    tableEnableSunvoxSync =
        _tableEnableSunvoxSyncPtr.asFunction<void Function()>();

    _tableBeginEditTransactionPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function()>>(
            'table_begin_edit_transaction');
    tableBeginEditTransaction =
        _tableBeginEditTransactionPtr.asFunction<void Function()>();

    _tableMarkStepTouchedPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function(ffi.Int32)>>(
      'table_mark_step_touched',
    );
    tableMarkStepTouched =
        _tableMarkStepTouchedPtr.asFunction<void Function(int)>();

    _tableEndEditTransactionPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function(ffi.Int32)>>(
      'table_end_edit_transaction',
    );
    tableEndEditTransaction =
        _tableEndEditTransactionPtr.asFunction<void Function(int)>();

    _tableInsertStepPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_insert_step');
    tableInsertStep =
        _tableInsertStepPtr.asFunction<void Function(int, int, int)>();

    _tableDeleteStepPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_delete_step');
    tableDeleteStep =
        _tableDeleteStepPtr.asFunction<void Function(int, int, int)>();

    // getters
    _tableGetMaxStepsPtr = lib.lookup<ffi.NativeFunction<ffi.Int32 Function()>>(
        'table_get_max_steps');
    tableGetMaxSteps = _tableGetMaxStepsPtr.asFunction<int Function()>();

    _tableGetMaxColsPtr = lib
        .lookup<ffi.NativeFunction<ffi.Int32 Function()>>('table_get_max_cols');
    tableGetMaxCols = _tableGetMaxColsPtr.asFunction<int Function()>();

    _tableGetSectionsCountPtr =
        lib.lookup<ffi.NativeFunction<ffi.Int32 Function()>>(
            'table_get_sections_count');
    tableGetSectionsCount =
        _tableGetSectionsCountPtr.asFunction<int Function()>();

    _tableGetSectionStartStepPtr =
        lib.lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>(
            'table_get_section_start_step');
    tableGetSectionStartStep =
        _tableGetSectionStartStepPtr.asFunction<int Function(int)>();

    _tableGetSectionStepCountPtr =
        lib.lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>(
            'table_get_section_step_count');
    tableGetSectionStepCount =
        _tableGetSectionStepCountPtr.asFunction<int Function(int)>();

    _tableGetSectionAtStepPtr =
        lib.lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>(
            'table_get_section_at_step');
    tableGetSectionAtStep =
        _tableGetSectionAtStepPtr.asFunction<int Function(int)>();

    // section management
    setSectionFades = lib.lookupFunction<
        ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32),
        void Function(int, int, int, int)>('table_set_section_fades');
    setSectionVolume = lib.lookupFunction<
        ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32),
        void Function(int, int, int)>('table_set_section_volume');
    insertSectionCopy = lib.lookupFunction<
        ffi.Int32 Function(ffi.Int32, ffi.Int32, ffi.Int32),
        int Function(int, int, int)>('table_insert_section_copy');

    _tableSetSectionStepCountPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(ffi.Int32, ffi.Int32,
                ffi.Int32)>>('table_set_section_step_count');
    tableSetSectionStepCount =
        _tableSetSectionStepCountPtr.asFunction<void Function(int, int, int)>();

    // State pointer getter
    _tableGetStatePtrPtr = lib
        .lookup<ffi.NativeFunction<ffi.Pointer<NativeTableState> Function()>>(
            'table_get_state_ptr');
    tableGetStatePtr = _tableGetStatePtrPtr
        .asFunction<ffi.Pointer<NativeTableState> Function()>();
    _tableGetContentEpochPtr =
        lib.lookup<ffi.NativeFunction<ffi.Uint32 Function()>>(
            'table_get_content_epoch');
    tableGetContentEpoch =
        _tableGetContentEpochPtr.asFunction<int Function()>();

    // Optional: section creation (if provided by native)
    _tableAppendSectionPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_append_section');
    tableAppendSection =
        _tableAppendSectionPtr!.asFunction<void Function(int, int, int)>();
    _tableDeleteSectionPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32)>>(
            'table_delete_section');
    tableDeleteSection =
        _tableDeleteSectionPtr!.asFunction<void Function(int, int)>();
    _tableReorderSectionPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_reorder_section');
    tableReorderSection =
        _tableReorderSectionPtr!.asFunction<void Function(int, int, int)>();
    _tablePasteSectionPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Int32 Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_paste_section');
    tablePasteSection =
        _tablePasteSectionPtr.asFunction<int Function(int, int, int)>();
    // New single setters for batch updates
    _tableSetSectionPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32,
                ffi.Int32)>>('table_set_section');
    tableSetSection =
        _tableSetSectionPtr.asFunction<void Function(int, int, int, int)>();

    _tableSetLayerLenPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32,
                ffi.Int32)>>('table_set_layer_len');
    tableSetLayerLen =
        _tableSetLayerLenPtr.asFunction<void Function(int, int, int, int)>();

    _tableSetLayerMutePtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32)>>(
            'table_set_layer_mute');
    tableSetLayerMute =
        _tableSetLayerMutePtr.asFunction<void Function(int, int)>();

    _tableSetLayerSoloPtr =
        lib.lookup<ffi.NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32)>>(
            'table_set_layer_solo');
    tableSetLayerSolo =
        _tableSetLayerSoloPtr.asFunction<void Function(int, int)>();

    _tableGetLayerMutePtr =
        lib.lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>(
            'table_get_layer_mute');
    tableGetLayerMute = _tableGetLayerMutePtr.asFunction<int Function(int)>();

    _tableGetLayerSoloPtr =
        lib.lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>(
            'table_get_layer_solo');
    tableGetLayerSolo = _tableGetLayerSoloPtr.asFunction<int Function(int)>();

    _tableSetLayerColMutePtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_set_layer_col_mute');
    tableSetLayerColMute =
        _tableSetLayerColMutePtr.asFunction<void Function(int, int, int)>();

    _tableGetLayerColMutePtr = lib
        .lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32, ffi.Int32)>>(
            'table_get_layer_col_mute');
    tableGetLayerColMute =
        _tableGetLayerColMutePtr.asFunction<int Function(int, int)>();

    _tableSetLayerColSoloPtr = lib.lookup<
        ffi.NativeFunction<
            ffi.Void Function(
                ffi.Int32, ffi.Int32, ffi.Int32)>>('table_set_layer_col_solo');
    tableSetLayerColSolo =
        _tableSetLayerColSoloPtr.asFunction<void Function(int, int, int)>();

    _tableGetLayerColSoloPtr = lib
        .lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32, ffi.Int32)>>(
            'table_get_layer_col_solo');
    tableGetLayerColSolo =
        _tableGetLayerColSoloPtr.asFunction<int Function(int, int)>();
  }

  // pointers
  late final ffi.Pointer<ffi.NativeFunction<ffi.Void Function()>> _tableInitPtr;
  late final void Function() tableInit;

  late final ffi.Pointer<
          ffi.NativeFunction<ffi.Pointer<Cell> Function(ffi.Int32, ffi.Int32)>>
      _tableGetCellPtr;
  late final ffi.Pointer<Cell> Function(int, int) tableGetCell;

  late final ffi.Pointer<
      ffi.NativeFunction<
          ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32, ffi.Float,
              ffi.Float, ffi.Float, ffi.Int32, ffi.Int32)>> _tableSetCellPtr;
  late final void Function(int, int, int, double, double, double, int, int)
      tableSetCell;
  late final int Function(int, int, int, int, int) tableSetMicCellMetadata;
  late final ffi.Pointer<
      ffi.NativeFunction<
          ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Float, ffi.Float,
              ffi.Float, ffi.Int32)>> _tableSetCellSettingsPtr;
  late final void Function(int, int, double, double, double, int)
      tableSetCellSettings;
  late final ffi.Pointer<
          ffi.NativeFunction<
              ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableSetCellSampleSlotPtr;
  late final void Function(int, int, int, int) tableSetCellSampleSlot;

  late final ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableClearCellPtr;
  late final void Function(int, int, int) tableClearCell;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Void Function()>>
      _tableClearAllCellsPtr;
  late final void Function() tableClearAllCells;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Void Function()>>
      _tableDisableSunvoxSyncPtr;
  late final void Function() tableDisableSunvoxSync;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Void Function()>>
      _tableEnableSunvoxSyncPtr;
  late final void Function() tableEnableSunvoxSync;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Void Function()>>
      _tableBeginEditTransactionPtr;
  late final void Function() tableBeginEditTransaction;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Void Function(ffi.Int32)>>
      _tableMarkStepTouchedPtr;
  late final void Function(int) tableMarkStepTouched;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Void Function(ffi.Int32)>>
      _tableEndEditTransactionPtr;
  late final void Function(int) tableEndEditTransaction;

  late final ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableInsertStepPtr;
  late final void Function(int, int, int) tableInsertStep;

  late final ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableDeleteStepPtr;
  late final void Function(int, int, int) tableDeleteStep;

  // getters
  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function()>>
      _tableGetMaxStepsPtr;
  late final int Function() tableGetMaxSteps;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function()>>
      _tableGetMaxColsPtr;
  late final int Function() tableGetMaxCols;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function()>>
      _tableGetSectionsCountPtr;
  late final int Function() tableGetSectionsCount;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>
      _tableGetSectionStartStepPtr;
  late final int Function(int) tableGetSectionStartStep;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>
      _tableGetSectionStepCountPtr;
  late final int Function(int) tableGetSectionStepCount;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>
      _tableGetSectionAtStepPtr;
  late final int Function(int) tableGetSectionAtStep;

  // section management
  late final ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableSetSectionStepCountPtr;
  late final void Function(int, int, int, int) setSectionFades;
  late final void Function(int, int, int) setSectionVolume;
  late final int Function(int, int, int) insertSectionCopy;
  late final void Function(int, int, int) tableSetSectionStepCount;

  // State pointer getter
  late final ffi
      .Pointer<ffi.NativeFunction<ffi.Pointer<NativeTableState> Function()>>
      _tableGetStatePtrPtr;
  late final ffi.Pointer<NativeTableState> Function() tableGetStatePtr;
  late final ffi.Pointer<ffi.NativeFunction<ffi.Uint32 Function()>>
      _tableGetContentEpochPtr;
  late final int Function() tableGetContentEpoch;

  // Optional native: append a new section with given number of steps
  ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>?
      _tableAppendSectionPtr;
  void Function(int, int, int)?
      tableAppendSection; // (steps, copyFromSection or -1, undo)

  ffi.Pointer<ffi.NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32)>>?
      _tableDeleteSectionPtr;
  void Function(int, int)? tableDeleteSection; // (sectionIndex, undo)

  ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>?
      _tableReorderSectionPtr;
  void Function(int, int, int)?
      tableReorderSection; // (fromIndex, toIndex, undo)
  late final ffi.Pointer<
          ffi
          .NativeFunction<ffi.Int32 Function(ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tablePasteSectionPtr;
  late final int Function(int, int, int) tablePasteSection;
  // Single setters for batch updates
  late final ffi.Pointer<
          ffi.NativeFunction<
              ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableSetSectionPtr;
  late final void Function(int, int, int, int) tableSetSection;

  late final ffi.Pointer<
          ffi.NativeFunction<
              ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableSetLayerLenPtr;
  late final void Function(int, int, int, int) tableSetLayerLen;

  late final ffi
      .Pointer<ffi.NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32)>>
      _tableSetLayerMutePtr;
  late final void Function(int, int) tableSetLayerMute;

  late final ffi
      .Pointer<ffi.NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32)>>
      _tableSetLayerSoloPtr;
  late final void Function(int, int) tableSetLayerSolo;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>
      _tableGetLayerMutePtr;
  late final int Function(int) tableGetLayerMute;

  late final ffi.Pointer<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32)>>
      _tableGetLayerSoloPtr;
  late final int Function(int) tableGetLayerSolo;

  late final ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableSetLayerColMutePtr;
  late final void Function(int, int, int) tableSetLayerColMute;

  late final ffi
      .Pointer<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32, ffi.Int32)>>
      _tableGetLayerColMutePtr;
  late final int Function(int, int) tableGetLayerColMute;

  late final ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int32)>>
      _tableSetLayerColSoloPtr;
  late final void Function(int, int, int) tableSetLayerColSolo;

  late final ffi
      .Pointer<ffi.NativeFunction<ffi.Int32 Function(ffi.Int32, ffi.Int32)>>
      _tableGetLayerColSoloPtr;
  late final int Function(int, int) tableGetLayerColSolo;
}
