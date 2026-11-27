# Calibration stage comparison (developer experiment)

Revision **mic-neural-9**, 2026-11-04. This adds local diagnostic exports to
**Calibrate → Vocals**, without adding another recording mode or another cell.
The ordinary sample remains the final vocal output. No processing weights,
calibration alignment, playback gain or default model changed.

The user's revision-8 listening result was decent, with some leaks acceptable
for the lo-fi sound. First use these comparisons to check musical preservation;
do not require inaudible backing as a condition for finding the experiment useful.
A quiet-to-quiet test remains available to diagnose acoustic repeatability.

## Capture once

1. While stopped, enable MIC TEST, choose **Calibrate → Vocals**, select one
   destination cell, and use Loop mode. Keep REC BACKING at 0 dB for the baseline.
2. Press Play. Stay quiet during the first loop, then sing during SING NOW.
   Include a sustained note, vibrato and a decaying/quiet tail. Keep the phone
   still and its physical speaker volume unchanged.
3. Let the voice loop finish, or Stop during singing for a partial take. Normal
   playback and sample-library publication retain the existing behavior.

Each successful calibrated take retains a `calibration_comparison/` subfolder
inside `Library/Caches/mic_neural_takes/Mic_<timestamp>/`. Its `comparison.json`
is written last and marks a complete export. The take diagnostic reports
`calibrationComparisonExported`. Export failure does not discard a valid sample.
If the raw archive cannot be created, exports fall back to
`Library/Caches/mic_neural_latest/calibration_comparison/` (latest only).

The files are unfaded, unnormalized little-endian float32 mono:

| File | Interval / purpose |
| --- | --- |
| `raw_voice_48k.f32` | Raw microphone, only the voice-loop interval. |
| `subtraction_48k.f32` | That interval after frozen acoustic subtraction, before MDX. |
| `vocals_input_44k1.f32` | Exact resampled MDX input for that same interval. |
| `vocals_unscaled_44k1.f32` | MDX output for that interval, before the sample's output gain/fades. |

The exact MDX input is saved because resampling an already cropped 48 kHz file
would change boundary context and fractional sample phase. The production adapter
returns the same sample count and no codec delay; the manifest records zero
separator delay. Raw full-timeline mic/reference, including the quiet loop, remain
in the parent archive. New take metadata includes exact 48 kHz crop coordinates
and the expected loop period for partial-stop reprocessing.

Only five raw take archives are retained. Five maximum-length calibration takes
with comparison stages can use about **265 MB** of Caches; ordinary shorter takes
use less. Diagnostic self-checks use the latest-only fallback and do not evict
user archives. All recordings stay local, outside backup, and out of Git.

## Export listening files on the Mac

Get the device identifier with `xcrun devicectl list devices`. Copy a take,
substituting its actual name and the device identifier:

```sh
xcrun devicectl device copy from \
  --device DEVICE_ID \
  --domain-type appDataContainer \
  --domain-identifier com.romansmirnov.audioapp1 \
  --source Library/Caches/mic_neural_takes/Mic_TIMESTAMP \
  --destination /private/tmp/Mic_TIMESTAMP

python3 app/tools/compare_mic_calibration.py /private/tmp/Mic_TIMESTAMP \
  --output /private/tmp/mic-listening-TIMESTAMP
```

The Python tool requires NumPy and a new/empty output directory. It reads the
exported stages; it does not run another model or change the raw archive.

- `listen_A_subtraction.wav` and `listen_B_vocals.wav` use constant gains to
  match their 90th-percentile RMS in shared active 50 ms windows, at one achievable
  target with an 18 dB boost limit and −1 dBFS peak ceiling. Only the listening
  pair receives 5 ms edge fades. Near-silent output is not amplified into a match.
- `01`–`04` WAVs preserve raw stage levels as IEEE float. `05_removed...` is the
  delay-aligned MDX input minus output, with no gain fitting or normalization.
  The optional `listen_C_removed_common_gain.wav` is a safe PCM audition of that
  difference, with its gain reported separately from A/B.
- `report.json` records actual RMS/peak levels, separator RMS change, comparison
  gains and the production sample's output gain. `levels_50ms.csv` exposes tail
  level changes over time. The full quiet loop is excluded from every WAV.

Compare A/B for backing bleed and retention of onsets, pitch, vibrato and tails.
Listen to the removed signal for wanted musical voice. Level matching measures
the total signal, which can include backing; it cannot isolate the unknown live
singer's loudness. A quieter stage is not a cancellation or preservation score.
Do not compensate for erased tails by raising gain.

## Optional quiet-to-quiet test

Use the same calibrated workflow but stay quiet during **both** loops, including
the SING NOW interval. Copy that separate take, then run:

```sh
python3 app/tools/compare_mic_calibration.py /private/tmp/Mic_QUIET_TIMESTAMP \
  --output /private/tmp/mic-quiet-TIMESTAMP --quiet-only
```

The flag is the tester's assertion that both loops were quiet; the tool cannot
detect that condition. It reports raw-to-subtraction energy reduction for the
whole second loop, its first 100 ms, and the remainder. Alignment/gain still come
only from digital references; nothing is fitted to the second microphone pass.
No loudness matching is applied in this diagnostic. A perfect zero residual has
an undefined/infinite dB ratio, represented as `null`, with absolute RMS levels
retained. Cold-start/reverb differences remain visible. This measures the
acoustic residual before MDX and does not establish singing preservation.

## Validation

The native export check covers byte-exact partial crops and context offsets,
over-full-scale float preservation, invalid ranges, nonfinite data, cancellation
and stale-manifest removal. The existing nonlinear calibration subtraction test
still passes. Python checks cover constant level matching with peak headroom,
silent-output handling, float WAV preservation, true unscaled differences,
known 6 dB stage loss, known 20 dB quiet residual reduction, and corrupt/stale
exports. iOS release/device integration results are recorded in the experiment log.
