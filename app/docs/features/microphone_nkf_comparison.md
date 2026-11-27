# NKF: rapid offline listening comparison

**Update (2026-11-05):** source revision **mic-neural-11** bundles only DTLN 512
and NKF → Vocals. NKF alone and the older experiments remain in source and can be
restored with the all profile; see [build instructions](microphone_self_build.md).
The user reports decent NKF → Vocals results and no noticeable earlier voices
accumulating after three vocal samples. This is listening feedback; normal-motion
robustness and longer sequences remain to test. The sections below record the
offline prototype.

2026-11-04. The user requested different solutions and less time reconstructing
one uncertain take. Park its quiet annotation; no further historical answer is
required to compare candidates. This experiment uses the original known singing
and speech captures, with no quiet-only score or clean-target quality claim.

## What changed

Tested the official [NKF-AEC](https://github.com/fjiang9/NKF-AEC) inference model,
a neural Kalman adaptive linear echo canceller. Its filter updates during the
take instead of reusing a frozen quiet-loop waveform. The checkpoint has 5302
parameters and takes 16 kHz reference/mic signals. It is a new candidate, not a
claim that it solves singing preservation, speaker distortion or phone movement.

Three files per performance:

| Label | Processing |
| --- | --- |
| A — Current | The actual unscaled CALIBRATE → VOCALS output from that take. |
| B — NKF | Adaptive NKF using playback/mic, with no quiet calibration template. |
| C — NKF + Vocals | Same NKF result, then the existing production MDX adapter. |

Sources: `Mic_1793793263420` (singing) and `Mic_1793793328851` (speech).
Both newer pipelines start fresh with 100 ms preceding context, process the
same voice interval and preserve its duration within one native sample. They
do not learn from the eight-second quiet loop. Because the captures originally
used calibration, their playback was already warmed up; this is not a physical
cold-start/no-calibration or handheld integration test.

Upstream GCC-PHAT delay compensation is used with a ±250 ms search bound, then
its 1 ms allowance and nonnegative reference shift. Estimated shifts were
175 / 174 samples at 16 kHz for these takes. This is automatic delay estimation
from each ordinary captured interval, not fitting a frozen echo model to singing.

The original checkpoint diverged at the loud singing take's native input scale
(peak about 404.6, RMS 54.5), and that output was rejected. A **fixed common 0.1
input scale** stabilized the tested captures. It is applied equally to mic and
reference and undone on output. This is an experimental frontend variation;
physical speaker volume and the mic/reference ratio stay unchanged. Instability
checks reject excessive output rather than normalizing a blown-up result into
an audition. Broader stability is still unvalidated.

C uses `mic_neural_resample` and `mic_vocals_process` from the app via
`app/tools/mic_nkf_vocals_host.mm`. Resampling NKF's 16 kHz output to 44.1 kHz
does not restore the missing upper bandwidth.

## Reproduce

`app/tools/evaluate_mic_nkf.py` requires NumPy, PyTorch and soundfile. Obtain
`nkf.py`, `utils.py` and `nkf_epoch70.pt` from the official repository's `src`
directory into a local external directory. The tool checks their SHA-256 pins
before importing code and strictly loads the checkpoint with `weights_only=True`.
Pins are in the script and every output report. The source's copyright/license
header is retained in the external download. Revision 10 bundles only the converted
gain-network source/compiled model and attribution; no upstream Python runtime or
original PyTorch checkpoint is bundled. Exact conversion pins are in the model
manifest and `export_mic_nkf_model.py` reproduces the package.

```sh
clang++ -std=c++17 -O2 -fobjc-arc \
  -framework Foundation -framework CoreML -framework Accelerate \
  app/tools/mic_nkf_vocals_host.mm app/native/ios_mic_vocals.mm \
  -o /private/tmp/nkf_vocals_helper

HP_MIC_VOCAL_MODEL_DIR="$PWD/app/ios/NeuralMicModels" \
python3 app/tools/evaluate_mic_nkf.py /private/tmp/SINGING_TAKE /private/tmp/SPEECH_TAKE \
  --nkf-dir /private/tmp/NKF_SRC \
  --vocals-helper /private/tmp/nkf_vocals_helper \
  --output /private/tmp/nkf-listening
```

Use a new output directory. The runner retains unscaled IEEE-float WAVs, raw
NKF/MDX contexts, levels, pins, delays, crop durations and comparison gains.
Listening WAVs use fixed per-file gains to a shared achievable 90th-percentile
50 ms RMS target. Activity windows come from the raw mic, shared across all three
outputs. Gain is capped at +18 dB and peak at −1 dBFS, with 5 ms edge fades. This
matches total signal level, not the unknown isolated live singer's loudness.

## Results and listening pack

Strict checkpoint loading, finite/exact-length output and fresh-state repeat
checks pass. A sustained decaying 220 Hz note with no reference passes through
with maximum error 2.98e-8, including a partial final hop. This does not establish
preservation when backing is present. Native helper output lengths, PCM peak
headroom and A/B/C crop durations passed inspection for both actual takes.

NKF alone took about 0.49 s / 0.45 s on the desktop CPU (one PyTorch thread)
for approximately eight seconds each, excluding model load and the MDX stage.
No iPhone speed claim follows. The app remains mic-neural-9.

Local user-facing pack: `/private/tmp/hypnopitch-NKF-comparison.zip`, containing
Singing and Speech folders with A/B/C WAVs, a short README and reports. Start
with speech: compare earlier-singer bleed and wanted speech. Then compare singing
for pitch, onsets, sustained notes and quiet tails. No user preference result or
claim of improvement is recorded yet. Audio and transient results stay local,
outside Git; no new performance or stationary-phone exercise was requested.
