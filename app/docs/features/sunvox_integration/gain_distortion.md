# Layer and master gain/distortion

Implemented: 2026-11-05. The first version uses the existing SunVox buses.
Imported and recorded samples use these same buses.

## Implementation plan

1. Add persistent gain in dB (-12 to +12, default 0) and distortion amount
   (0 to 1, default 0). Layer settings are per section, like layer EQ/volume;
   master settings are project-wide. Keep native state authoritative and mirror
   its versioned prefix/pointer views in Dart.
2. Insert SunVox Amplifier and Distortion on each of five layers and on the
   master. Use one fixed smooth saturation character initially (vendored
   Distortion type 9); keep bit-depth reduction, sample-rate reduction and noise
   disabled. No per-cell routing or source-file rewriting is part of this change.
3. Layer chain: samplers → EQ → gain → distortion → existing volume → dry/send.
   Master chain: summed dry + reverb → EQ → gain → distortion → stop fade → output.
   Preserve the shared reverb and its current send tap. Gain drives distortion;
   existing volume remains the output-level control.
4. Add GAIN and DIST buttons to the layer and master menus, with the existing
   controller styling. Persist through snapshots, old-project defaults,
   autosave, section copy/reorder/delete and undo/redo.
5. Check neutral renders, gain ratios, saturation, independent layer/master
   settings, UI sizing, persistence and the iOS build. Phone audition follows
   deployment.

## Using the controls

Select a layer and open **GAIN** or **DIST** in its bottom settings panel.
These settings belong to the selected section and layer. The master settings
panel has the same buttons; master settings apply across the project. Both
headers place RVB after GAIN and DIST.

GAIN ranges from -12 to +12 dB in 0.5 dB steps. DIST ranges from 0 to 100 percent
and controls SunVox saturation4 Power. There is one saturation character in this
version. Gain feeds distortion; use VOL to adjust the level afterward. Defaults
are 0 dB and DIST 0, which preserve the previous sound.

Layer settings follow section copy, reorder and deletion. Both scopes save with
projects and autosave, and each completed slider gesture records an undo step.
Older projects without drive settings load neutral values. Source audio files
are unchanged. Live microphone capture processing is separate; recorded samples
use these controls when played from the grid.

## Native state and persistence

`TableState.section_layer_drive[section][layer]` owns layer values and exposes
the `layer_drive_ptr` FFI view. `PlaybackState.master_gain_db` and
`master_distortion` own master values. Dart issues commands through
`playback_set_section_layer_drive` and `playback_set_master_drive`, then reads
versioned state through the existing central sync loop. No extra poller is used.

Optional fields in snapshot schema 3:

- `source.table.layer_fx.<section>.<layer>.drive.{gain_db,distortion01}`
- `source.playback.master_fx.drive.{gain_db,distortion01}`

Native undo snapshots include both settings. Section activation applies the
layer drive alongside the existing layer volume path. The master stop-fade amp
remains separate, after gain and distortion. The shared Reverb controllers are
not changed by this feature.

## Validation

- Flutter model/control tests cover JSON round trips, legacy defaults, clamping,
  parameter isolation, slider commit behavior and layout at 320 × 52.
- `tool_tests/bus_drive_table_test.cpp` exercises the real table implementation:
  section copy/reorder/delete, snapshot restoration, and 64-bit FFI offsets.
- `tool_tests/bus_drive_audio_test.cpp` renders through SunVox: neutral layer and
  master buses are bit-identical to the direct path; +6 dB matches the quantized
  gain ratio at either scope; boosted saturation remains finite and bounded.
- The gain/control tests plus the existing microphone regression suite pass
  (22 Flutter tests). Targeted analysis reports no errors or warnings; existing
  style notices remain.
- iOS native syntax checks and `flutter build ios --release --no-codesign
  --no-pub` pass. A signed release was installed and launched on the iPhone with
  `flutter run --release --no-pub --no-resident`. The subsequent button reorder
  and KEY → PITCH rename pass UI tests but are not installed yet. Listening checks
  remain pending.

## References and scope

- [SunVox manual](https://warmplace.ru/soft/sunvox/manual.php): Amplifier and
  Distortion are built-in processors. The current vendored implementations,
  rather than newer manual versions, define controller numbers and ranges.
- [Amplifier source](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_amplifier.cpp):
  controller 0 is volume, 256 is unity, maximum 1024. Map dB with
  `round(256 * pow(10, db / 20))`; keep the extra integer gain controller at 1.
- [Distortion source](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_distortion.cpp):
  type 9 is saturation4; amount is Power. Volume 128, Power 0, bit depth 16,
  Frequency 44100 and Noise 0 preserve the incoming signal in this float build.
  Frequency 44100 is the processor's no-reduction sentinel, not a request to
  resample the application's 48 kHz stream.
- [Current graph and effects guide](effects_implementation_guide.md),
  [Polyend comparison](SUNVOX_VS_POLYEND_ARCHITECTURE.md),
  [backend assessment](POLYEND_BACKEND_ASSESSMENT.md), and
  [per-cell proposal](PER_CELL_EFFECTS_PLAN.md).
- [Native/Flutter state convention](../../native_state_sync_pattern.md).

The Polyend-inspired per-voice/column architecture remains a separate future
option for independent per-cell inserts. Its voice-routing prerequisite is not
needed for this bus-scoped release. Direct Sampler dry previews still bypass
layer/master buses, as they do for the existing layer EQ/reverb.
