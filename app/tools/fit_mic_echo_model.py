#!/usr/bin/env python3
"""Frozen 48 kHz FIR experiment. Requires NumPy and SciPy; audio stays local.

Fit and choose hyperparameters using ONLY the first quiet loop. The last quarter
of that loop is validation; the second loop is evaluated once after selection.
Only use --quiet-second-loop when the tester stayed quiet during BOTH loops.
"""
import argparse
import json
from pathlib import Path
import time

import numpy as np
from scipy.fft import irfft, next_fast_len, rfft
from scipy.signal import correlate, correlation_lags, fftconvolve, resample_poly
from scipy.sparse.linalg import LinearOperator, cg

from compare_mic_calibration import db, float_wav, level, rms

RATE = 48000


def shifted_reference(reference, delay):
    """Fixed timestamp/bulk-delay alignment; negative delay is allowed offline."""
    output = np.zeros_like(reference, dtype=np.float64)
    if delay >= 0:
        if delay < len(reference):
            output[delay:] = reference[:len(reference) - delay]
    elif -delay < len(reference):
        output[:delay] = reference[-delay:]
    return output


class FIRDesign:
    """Exact finite-window convolution and its adjoint, without a dense matrix."""
    def __init__(self, reference, begin, end, taps):
        if begin < taps - 1 or end > len(reference) or end <= begin:
            raise ValueError("Insufficient FIR history or training interval")
        self.taps, self.rows = taps, end - begin
        self.length = self.rows + taps - 1
        self.nfft = next_fast_len(self.length + taps - 1)
        self.spectrum = rfft(reference[begin - taps + 1:end], self.nfft)

    def forward(self, coefficients):
        values = irfft(self.spectrum * rfft(coefficients, self.nfft), self.nfft)
        return values[self.taps - 1:self.length].copy()

    def adjoint(self, residual):
        padded = np.zeros(self.nfft)
        padded[self.taps - 1:self.length] = residual
        return irfft(np.conj(self.spectrum) * rfft(padded), self.nfft)[:self.taps].copy()


def fit_fir(reference, mic, begin, end, taps, ridge, max_iterations=3000):
    scale = rms(reference[begin:end])
    if scale < 1e-8 or ridge <= 0:
        raise ValueError("Unexcited playback or invalid regularization")
    design = FIRDesign(reference / scale, begin, end, taps)
    penalty = ridge * design.rows
    normal = LinearOperator((taps, taps), dtype=np.float64,
        matvec=lambda h: design.adjoint(design.forward(h)) + penalty * h)
    iterations = 0

    def count(_):
        nonlocal iterations
        iterations += 1

    coefficients, status = cg(normal, design.adjoint(mic[begin:end]),
        rtol=1e-5, atol=0, maxiter=max_iterations, callback=count)
    if not np.all(np.isfinite(coefficients)):
        raise ValueError("Nonfinite FIR coefficients")
    return coefficients / scale, {"converged": status == 0, "solverStatus": int(status),
                                  "iterations": iterations, "referenceRmsScale": scale}


def predict(reference, coefficients):
    return fftconvolve(reference, coefficients, mode="full")[:len(reference)]


def interval_score(mic, prediction, begin, end):
    raw, residual = mic[begin:end], mic[begin:end] - prediction[begin:end]
    raw_rms, residual_rms = rms(raw), rms(residual)
    return {"beginFrame48k": begin, "endFrame48k": end,
            "rawRmsDbfs": db(raw_rms), "residualRmsDbfs": db(residual_rms),
            "energyReductionDb": -db(residual_rms / raw_rms) if raw_rms and residual_rms else None}


def select_model(reference, mic, quiet_begin, quiet_end, taps_choices=(512, 2048, 8192),
                 ridges=(.0001, .01, 1.0), max_iterations=3000, progress=None):
    duration = quiet_end - quiet_begin
    # Separate contiguous intervals. No second-loop microphone sample is used
    # for normalization, bulk delay, fitting, convergence, or model selection.
    begin = quiet_begin + max(round(.4 * RATE), max(taps_choices))
    end = quiet_begin + round(.60 * duration)
    validation_begin = quiet_begin + round(.75 * duration)
    if end - begin < max(taps_choices) * 2 or validation_begin >= quiet_end:
        raise ValueError("Quiet loop is too short for the requested FIR experiment")
    a, b = mic[begin:end], reference[begin:end]
    correlation = correlate(a, b, mode="full", method="fft")
    lags = correlation_lags(len(a), len(b))
    allowed = np.abs(lags) <= RATE // 4
    bulk_delay = int(lags[allowed][np.argmax(np.abs(correlation[allowed]))])
    # Even reference look-ahead for the widest offline candidate must remain
    # inside the first quiet loop during validation/model selection.
    validation_end = quiet_end - max(0, max(taps_choices) // 2 - bulk_delay)
    if validation_end <= validation_begin:
        raise ValueError("Quiet validation interval is too short for reference look-ahead")
    candidates, best = [], None
    for taps in taps_choices:
        # The largest correlation peak can be a reflection, not the earliest
        # path. Cover both sides; offline reference look-ahead does not read or
        # fit the live microphone. Each candidate's support is fixed in advance.
        delay = bulk_delay - taps // 2
        aligned = shifted_reference(reference, delay)
        for ridge in ridges:
            start = time.monotonic()
            coefficients, solver = fit_fir(aligned, mic, begin, end, taps, ridge, max_iterations)
            prediction = predict(aligned, coefficients)
            candidate = {"taps": taps, "ridge": ridge, "filterDelaySamples": delay, **solver,
                         "fitSeconds": time.monotonic() - start,
                         "training": interval_score(mic, prediction, begin, end),
                         "validation": interval_score(mic, prediction, validation_begin, validation_end)}
            candidates.append(candidate)
            score = candidate["validation"]["energyReductionDb"]
            if solver["converged"] and score is not None and (best is None or score > best[0]):
                best = score, coefficients, candidate, delay
            if progress:
                progress(candidate)
    if best is None:
        raise ValueError("No finite, converged candidate; inspect solver settings, not second-loop audio")
    return best[1], best[3], {"bulkDelayPeakSamples": bulk_delay, "filterDelaySamples": best[3],
        "trainingFrames48k": [begin, end], "validationFrames48k": [validation_begin, validation_end],
        "validationReferenceLookAheadGuardFrames": quiet_end - validation_end,
        "selectionUsesSecondLoopMic": False, "refitAfterSelection": False,
        "solverRelativeTolerance": 1e-5, "solverMaxIterations": max_iterations,
        "selected": best[2], "candidates": candidates}


def read_capture(source):
    metadata = json.loads((source / "take.json").read_text())
    if metadata.get("modelChoice") != 7 or metadata.get("widebandSampleRate") != RATE:
        raise ValueError("Need a calibrated raw 48 kHz archive")
    streams = [np.fromfile(source / name, dtype="<f4").astype(np.float64)
               for name in ("mic_48k.f32", "reference_48k.f32")]
    if len(streams[0]) != metadata["widebandFrames"] or len(streams[1]) != len(streams[0]):
        raise ValueError("Incomplete microphone/reference archive")
    if not all(np.all(np.isfinite(x)) for x in streams):
        raise ValueError("Nonfinite captured samples")
    if "takeStartFrame48k" not in metadata or "takeFrames48k" not in metadata:
        raise ValueError("Exact voice coordinates required (revision-9 archive)")
    begin = metadata["takeStartFrame48k"]
    end = begin + metadata["takeFrames48k"]
    quiet_begin = metadata["calibrationStartFrame48k"]
    if not 0 <= quiet_begin < begin < end <= len(streams[0]) or metadata["calibrationEndFrame48k"] != begin:
        raise ValueError("Invalid quiet/voice markers")
    return metadata, streams[0], streams[1], quiet_begin, begin, end


def experiment(source, output, quiet_second_loop=False):
    metadata, mic, reference, quiet_begin, voice_begin, voice_end = read_capture(source)
    if output.exists() and any(output.iterdir()):
        raise ValueError("Use a new/empty output directory")
    output.mkdir(parents=True, exist_ok=True)

    def progress(candidate):
        print(json.dumps({"taps": candidate["taps"], "ridge": candidate["ridge"],
            "converged": candidate["converged"],
            "trainingDb": candidate["training"]["energyReductionDb"],
            "validationDb": candidate["validation"]["energyReductionDb"]}), flush=True)

    coefficients, delay, selection = select_model(reference, mic, quiet_begin, voice_begin, progress=progress)
    prediction = predict(shifted_reference(reference, delay), coefficients)
    residual = mic - prediction
    raw_voice, cleaned_voice = mic[voice_begin:voice_end], residual[voice_begin:voice_end]
    np.savez(output / "frozen_echo_model.npz", coefficients=coefficients, delay_samples=delay, sample_rate=RATE)
    for name, values in (("raw_mic", raw_voice), ("predicted_echo", prediction[voice_begin:voice_end]),
                         ("frozen_model_residual", cleaned_voice)):
        float_wav(output / (name + "_unscaled.wav"), values, RATE)
    raw_voice.astype("<f4").tofile(output / "raw_mic.f32")
    cleaned_voice.astype("<f4").tofile(output / "frozen_model_residual.f32")
    report = {"source": str(source.resolve()), "sampleRate": RATE, "quietSecondLoopUserAssertion": quiet_second_loop,
              "fitUsesOnlyFirstQuietLoop": True, "selection": selection,
              "voiceIntervalFrames48k": [voice_begin, voice_end], "captureSettings": metadata,
              "voiceIntervalLevels": {"raw": level(raw_voice, RATE), "residual": level(cleaned_voice, RATE)},
              "notes": ["No gain fitting, normalization, clipping, fades or separator applied to exports.",
                        "A frozen FIR is diagnostic; no handheld-motion robustness is implied.",
                        "Voice-interval energy is not a preservation score without a clean live-voice target."]}
    if quiet_second_loop:
        report["secondQuietLoop"] = interval_score(mic, prediction, voice_begin, voice_end)
        report["secondQuietLoopAfter100ms"] = interval_score(mic, prediction, voice_begin + 4800, voice_end)
        raw16, residual16 = resample_poly(raw_voice, 1, 3), resample_poly(cleaned_voice, 1, 3)
        report["secondQuietLoopCommon16kBandReductionDb"] = -db(rms(residual16) / rms(raw16))
        path = source / "calibration_comparison/subtraction_48k.f32"
        if path.exists():
            template = np.fromfile(path, dtype="<f4")
            if len(template) != len(raw_voice) or not np.all(np.isfinite(template)):
                raise ValueError("Incomplete template baseline")
            report["templateSecondQuietLoopReductionDb"] = -db(rms(template) / rms(raw_voice))
    (output / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--quiet-second-loop", action="store_true")
    args = parser.parse_args()
    try:
        report = experiment(args.capture, args.output, args.quiet_second_loop)
    except (ValueError, KeyError, OSError) as error:
        parser.exit(1, f"Echo-model experiment failed: {error}\n")
    print(json.dumps({"output": str(args.output.resolve()), "selected": report["selection"]["selected"],
                      "secondQuietLoop": report.get("secondQuietLoop")}), flush=True)


if __name__ == "__main__":
    main()
