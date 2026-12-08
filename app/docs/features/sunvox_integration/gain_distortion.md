# Layer and master volume/distortion

Updated 2026-11-10. The layer controls belong to the selected section and
layer; master controls belong to the project. Imported and recorded samples
play through the same buses. Cell and sample volume remain separate controls.

## Controls and signal order

The GAIN button was retired. Both menus place **VOL** immediately before
**DIST** for convenience. VOL defaults to 100% and ranges from 0% to 200%.
DIST ranges from 0% to 100%. The menu order does not represent audio order:

```text
Layer: samplers → EQ → internal drive → saturation → hard clip → VOL → dry + reverb send
Master: dry + reverb return → EQ → internal drive → saturation → hard clip → stop fade → VOL → output
```

Layer VOL is a SunVox Amplifier after distortion and before the dry/wet split.
Its native `uint8` value uses 128 for unity and 255 for 200%; the Amplifier
controller uses 256 for unity and 512 for 200%. Master VOL uses SunVox slot
volume 256 for unity and 512 for 200%. Both are output level controls and do
not drive distortion. Values above 100% can clip the final mix.

DIST combines two built-in SunVox Distortion modules. From 0–50%, type 9
(saturation4) blends progressively to fully wet smooth saturation. The internal
Amplifier follows `round(256 * (1 + 3 * amount²))`, from unity to 4× (+12 dB).
From 50–100%, a following type 0 module adds hard clipping: its threshold falls
from unity to 1/256, with the clipped result scaled back to unity. With
`t = max(0, 2 * amount - 1)`, its Power is
`round(256 * (1 - pow(256, -t*t)))`. The onset is gentle and the top end produces
extreme, nearly square-wave fuzz even on quiet signals. DIST 0 remains neutral.
Bit depth, sample-rate reduction and noise remain disabled in both modules.
All changes are in the app wrapper; the existing engine binaries already contain
these processors and do not need a vendored rebuild for this change.

## State and compatibility

The native drive structs and `gain_db` JSON keys remain for FFI/snapshot layout
compatibility. Existing saved gain values are retained for rollback but no
longer affect audio, so older projects with nonzero gain may sound different.
Distortion settings persist, and layer volume values in JSON still use the
same `volume01` key, now accepting 0.0–2.0. Older JSON values up to 1.0 load
with the same output level. Fresh sections default to native level 128 (100%).
Native undo restores distortion and the inactive legacy gain value.

Layer VOL and DIST are applied when the selected section changes. Master VOL
is kept in Flutter snapshot state; master DIST and layer DIST are native-owned.
The shared Reverb's controls are not rewritten by these changes.

## Verification

Focused Dart model/control tests, iOS simulator native syntax checks and a
signed iOS release build pass. Installed in place and launched on iPhone 14
on 2026-11-10. The stronger hard-clipping build was installed and launched too:
all 273 Documents files retained their checksums, including 247 audio files,
the project index and six latest states. All 73 Documents-relative audio
references resolved. Backup and verification artifacts are in
`/private/tmp/hp-extreme-drive.QKkbMr/` on the development Mac.
The real-engine host harness verifies bit-exact neutral output, identical layer
and master processing, bounded output, quiet-input fuzz and output attenuation
after distortion. On the sine fixture the near-peak plateau fraction rises from
0.396 for the prior smooth maximum to 0.999 for the new maximum; a quiet sine
reaches 0.981. Device listening for this stronger voicing remains pending.
See [native state synchronization](../../native_state_sync_pattern.md)
before changing FFI, undo or render ownership.

## Sources

- [SunVox Amplifier](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_amplifier.cpp)
- [SunVox Distortion](../../../native/sunvox_lib/lib_sunvox/psynth/psynths_distortion.cpp)
- [Current effects graph](effects_implementation_guide.md)
- [Native/Flutter state convention](../../native_state_sync_pattern.md)
