# Frozen full-band echo model: offline diagnostic

Implemented 2026-11-04. This is a local research tool, not a new app mode.
The installed demo remains mic-neural-9. No phone capture, model weights, default,
playback volume, or ordinary sample-publication behavior changed.

## Method and isolation

`app/tools/fit_mic_echo_model.py` uses original synchronized 48 kHz microphone and
digital playback archives. It fits a regularized finite impulse response (FIR)
that predicts microphone echo from playback. The final residual is raw microphone
minus the frozen prediction; no suppression mask, VOCALS, output gain or fades
are applied. The model never fits the second-loop mic, including singing/speech.

- Training excludes at least the first 400 ms of the first quiet loop and ends
  at 60% of that loop. Validation starts at 75%; a gap separates the intervals.
- Bulk-delay estimation uses only quiet training mic/reference. Each candidate
  centers its support on that correlation peak, because the strongest reflection
  need not be the first arrival. Offline reference look-ahead is permitted; no
  future microphone samples are read. Validation ends early enough that even the
  widest candidate's reference look-ahead stays inside the first quiet loop.
- The fixed grid is 512 / 2048 / 8192 taps (10.7 / 42.7 / 170.7 ms), each with
  ridge 0.0001 / 0.01 / 1.0. Reference normalization comes from training only;
  regularization scales with the training length. Exact convolution/adjoint
  operators avoid constructing a large dense regression matrix.
- Conjugate gradient runs to relative tolerance 1e-5, at most 3000 iterations.
  Unconverged candidates cannot win. Selection maximizes first-loop validation
  energy reduction; the chosen coefficients are not refitted afterward.
- The second loop is evaluated after selection. `--quiet-second-loop` is a
  tester assertion that both loops were quiet, not an automatic voice detector.
  A singing/speech loop gets level reporting, never a quiet echo-rejection score.

The FIR is frozen. Even a successful stationary test would not demonstrate
robustness to normal handheld movement, which remains an everyday-use gate.

## Run

Use a Python environment with NumPy and SciPy. The local evaluation used NumPy
2.4.6 / SciPy 1.17.1. The archive must include revision-9 exact crop coordinates,
`mic_48k.f32`, `reference_48k.f32`, and `take.json`.

```sh
python3 app/tools/fit_mic_echo_model.py /private/tmp/QUIET_TAKE \
  --output /private/tmp/echo-model-result --quiet-second-loop

python3 app/tool_tests/mic_echo_model_test.py

# Optional: use the real playback excitation with a known synthetic echo target.
HP_ECHO_REFERENCE_ARCHIVE=/private/tmp/QUIET_TAKE \
  python3 app/tool_tests/mic_echo_model_test.py
```

Use a new/empty output directory. Artifacts include the frozen coefficients and
delay in `frozen_echo_model.npz`, raw/predicted/residual unscaled IEEE-float WAVs,
cropped float32 mic/residual, and `report.json` containing every candidate and
the exact training/validation/evaluation ranges. All artifacts stay local and
outside Git. Long runs here are desktop diagnostics, not iPhone speed evidence.

## First real-capture result

Source: `Mic_1793793701886`, the user-designated quiet-to-quiet test at speaker
90%, recording backing 0 dB. After raw-loop audition the user hears one voice in
the first mic pass and an additional line in the second, and clarifies that the
project contains two saved voice samples: these are playback voices, not a new
live performance. This supports the backing-only annotation. The audible voice
count alone does not establish that digital backing changed; its references
matched closely. The raw-loop clips were unprocessed microphone input, not
isolation results; instruments in those clips are expected.

**Later provenance finding:** the current project has slot 75 from
`Mic_1793793666224` and slot 76 from `Mic_1793793701886`. The latter was produced
by this capture, not available as that same file during it. Copied files match
the project's content hashes and the archived final-stage PCM exactly. Slot 75
matches both reference loops at the existing playback pitch. The user also hears
only one voice in the digital reference. This does not yet prove a missing audio
path: referring to two current saved samples may conflate capture-time backing
with the later published take. A direct question about staying silent during
SING NOW is pending. The second-loop quiet annotation is therefore unresolved,
and its energy ratios must not currently be used as echo-rejection scores or
as evidence that wanted new voice was removed/preserved correctly.

| Evaluation | Energy reduction |
| --- | ---: |
| Quiet training segment | 16.39 dB |
| Separate first-loop quiet validation | 11.34 dB |
| Second loop, if confirmed quiet | 0.044 dB |
| Second loop excluding first 100 ms, if quiet | 0.022 dB |
| Existing acoustic-template subtraction on second loop, if quiet | −0.076 dB |

The selected model uses 8192 taps, ridge 0.0001, and offset −2371 samples
(offline reference look-ahead about 49.4 ms). The bulk correlation peak was
1725 samples. Training coordinates were 27980–238596; validation 296050–389435,
with a 2371-sample end guard before the 391806 voice-start marker. All nine final
candidates converged; the selected fit took about 21 s and the grid about 38 s
on the desktop. Common-16-kHz-band second-loop reduction was also negligible,
0.036 dB. No final sample gain or separator contributes to these figures.

Implementation audits increased the solver iteration budget and widened FIR
support around the training correlation peak. Final selection still uses only
the first quiet loop. The same archived second loop was reused during offline
diagnosis; it is excluded from fitting, not a fresh prospective replicate.

## Checks and interpretation

All four tests pass, including the optional recorded-reference fixture:

- FFT convolution and adjoint agree with an independently built dense matrix;
  ridge coefficients agree with a direct linear solve.
- A controlled decaying musical note plus a component correlated with playback
  survives subtraction of known echo. Replacing both second-loop mic and digital
  playback with unrelated loud signals leaves fitted coefficients/selection
  unchanged, checking training and validation isolation.
- Shift conventions and invalid history/unexcited reference are checked.
- Real recorded playback passed through a known synthetic four-tap echo, with
  added measurement noise, gives 41.04 dB validation and **42.26 dB** second-loop
  reduction. This checks excitation/fitting behavior, not the phone acoustics.

The real first quiet segment is learnable, but this fitted model gives no useful
reduction on the following loop under its quiet annotation. That is no reason to
bundle the FIR or run VOCALS afterward as a new candidate. The result does not
prove a capture bug, speaker nonlinearity, mic dynamics, or movement as the cause.

Initial code review found no intentional gain, route, channel or input-processing
change at the calibration boundary: the boundary updates timing markers, and UI
polling changes labels/meters. The input/reference callbacks remain continuous.
This source inspection is not proof that the hardware acoustic path is stable.
Raw-loop voice provenance is under review following the project/file timeline
audit. Next resolve the live-performance versus playback distinction, and inspect
the reference/capture transition and actual processed stages before choosing
between capture corrections, nonlinear modelling or time-varying cancellation.
