#!/usr/bin/env python3
"""Offline NKF / NKF -> VOCALS / installed calibration comparison. No upload.

Requires NumPy, PyTorch, soundfile, and official NKF-AEC files in --nkf-dir.
Source/checkpoint integrity is pinned below; no third-party code is bundled.
The --vocals-helper binary uses the app's existing MDX model and adapters.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import time

import numpy as np
import torch

from compare_mic_calibration import db, float_wav, level, listening_wav, rms, window_rms

PINS = {
    "nkf.py": "81c2f2664795af18a5cf0558b11a675793e204fe3407cd15555a8499a905939c",
    "utils.py": "a4e47b5302e64b17130cc780908bbd3c7d8a3dc99718132156b80b2b97e1d0f1",
    "nkf_epoch70.pt": "850ac29d41870b3256f0ef5d9651a3b9ceef8f475d475bd4cbaf79ff7273c231",
}


def load_model(directory):
    for name, expected in PINS.items():
        if hashlib.sha256((directory / name).read_bytes()).hexdigest() != expected:
            raise ValueError(f"NKF integrity mismatch: {name}")
    sys.path.insert(0, str(directory.resolve()))
    spec = importlib.util.spec_from_file_location("mic_research_nkf", directory / "nkf.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    model = module.NKF(L=4)
    model.load_state_dict(torch.load(directory / "nkf_epoch70.pt", map_location="cpu", weights_only=True), strict=True)
    model.eval()
    return model, module.gcc_phat


def infer(model, reference, mic, input_scale=.1):
    if len(reference) != len(mic) or len(mic) < 1024:
        raise ValueError("Invalid NKF input length")
    # ISTFT without length truncates a partial hop. Pad outside the captured
    # context, then remove that padding, preserving every original sample.
    padding = (-len(mic)) % 256
    # This checkpoint diverged at the loud captures' original input scale.
    # One fixed common scale stabilizes model features; undo it on the result.
    # This changes neither physical playback volume nor the mic/reference ratio.
    x = torch.from_numpy((np.pad(reference, (0, padding)) * input_scale).astype(np.float32))
    y = torch.from_numpy((np.pad(mic, (0, padding)) * input_scale).astype(np.float32))
    with torch.inference_mode():
        result = model(x, y).cpu().numpy()[:len(mic)].copy() / input_scale
    if len(result) != len(mic) or not np.all(np.isfinite(result)):
        raise ValueError("NKF produced invalid output")
    return result


def sanity(model):
    t = np.arange(8197) / 16000
    note = (.1 * np.sin(2 * np.pi * 220 * t) * np.exp(-4 * t)).astype(np.float32)
    zero = np.zeros_like(note)
    first = infer(model, zero, note)
    infer(model, note, note * .4)
    again = infer(model, zero, note)
    error = float(np.max(np.abs(first - note)))
    if error > 1e-6 or not np.array_equal(first, again):
        raise ValueError("NKF passthrough/timing/fresh-state check failed")
    return {"zeroReferenceNoteAndTailMaxError": error, "freshStateRepeatExact": True, "partialHopFrames": len(note)}


def evaluate(capture, output, model, gcc_phat, helper):
    metadata = json.loads((capture / "take.json").read_text())
    comparison = json.loads((capture / "calibration_comparison/comparison.json").read_text())
    mic = np.fromfile(capture / "mic.f32", dtype="<f4")
    reference = np.fromfile(capture / "reference.f32", dtype="<f4")
    if len(mic) != len(reference) or not np.all(np.isfinite(mic)) or not np.all(np.isfinite(reference)):
        raise ValueError("Invalid archived mic/reference")
    voice_begin, frames = metadata["takeStartFrame"], metadata["takeFrames"]
    begin, end = max(0, voice_begin - 1600), min(len(mic), voice_begin + frames + 1600)
    if frames <= 0 or voice_begin + frames > len(mic):
        raise ValueError("Invalid voice crop")
    if output.exists() and any(output.iterdir()):
        raise ValueError("Use a new/empty output directory")
    output.mkdir(parents=True, exist_ok=True)
    # Upstream GCC-PHAT alignment convention, bounded to +/-250 ms. It estimates
    # delay from this take, not from a quiet calibration template or clean target.
    tau = float(gcc_phat(mic[begin:end], reference[begin:end], fs=16000, max_tau=.25, interp=1))
    shift = max(0, int((tau - .001) * 16000))
    # Treat this evaluated interval as a standalone capture, matching the native
    # adapter: no reference history outside its beginning is available.
    aligned = np.pad(reference[begin:end], (shift, 0))[:end - begin]
    start = time.monotonic()
    residual = infer(model, aligned, mic[begin:end])
    if float(np.max(np.abs(residual))) > 8 or rms(residual) > max(1e-6, rms(mic[begin:end])) * 4:
        raise ValueError("NKF became unstable; do not create a normalized audition of this output")
    seconds = time.monotonic() - start
    residual.astype("<f4").tofile(output / "nkf_context_16k.f32")
    run = subprocess.run([str(helper.resolve()), str(output / "nkf_context_16k.f32"),
                          str(output / "nkf_vocals_context_44k1.f32")], capture_output=True, text=True)
    if run.returncode:
        raise ValueError(f"VOCALS failed: {run.stderr}")
    cascaded = np.fromfile(output / "nkf_vocals_context_44k1.f32", dtype="<f4")
    if len(cascaded) != round(len(residual) * 44100 / 16000):
        raise ValueError("VOCALS helper returned an unexpected duration")
    local_begin = voice_begin - begin
    cascade_begin = round(local_begin * 44100 / 16000)
    baseline = np.fromfile(capture / "calibration_comparison" / comparison["files"]["vocals"], dtype="<f4")
    duration = min(frames / 16000, comparison["frames44k1"] / 44100)
    waves = [("A_current_calibrate_vocals", baseline[:int(duration * 44100)], 44100),
             ("B_NKF", residual[local_begin:local_begin + int(duration * 16000)], 16000),
             ("C_NKF_then_vocals", cascaded[cascade_begin:cascade_begin + int(duration * 44100)], 44100)]
    if any(len(x) != int(duration * rate) or not len(x) or not np.all(np.isfinite(x)) for _, x, rate in waves):
        raise ValueError("Invalid comparison crop")
    # Common activity mask from raw microphone, independent of any candidate.
    raw_windows = window_rms(mic[voice_begin:voice_begin + frames], 16000)
    windows = [window_rms(x, rate) for _, x, rate in waves]
    count = min(len(raw_windows), *(len(w) for w in windows))
    mask = raw_windows[:count] >= max(1e-5, float(np.max(raw_windows)) * .1)
    if not np.any(mask):
        raise ValueError("No active audio for listening comparison")
    loudness = [float(np.quantile(w[:count][mask], .9)) for w in windows]
    if min(loudness) <= 1e-5:
        raise ValueError("Candidate is near silent; do not amplify into a quality comparison")
    target = min(10 ** (-18 / 20), *(r * min(10 ** (18 / 20), 10 ** (-1 / 20) / float(np.max(np.abs(x))))
                                    for (_, x, _), r in zip(waves, loudness)))
    outputs = []
    for (name, samples, rate), loud in zip(waves, loudness):
        gain = target / loud
        float_wav(output / (name + "_unscaled.wav"), samples, rate)
        listening_wav(output / (name + ".wav"), samples, gain, rate)
        outputs.append({"name": name, **level(samples, rate), "comparisonGainDb": db(gain)})
    report = {"sourceCapture": str(capture.resolve()), "upstream": "https://github.com/fjiang9/NKF-AEC",
        "sourcePins": PINS, "sampleRate": 16000, "nkfParameters": sum(p.numel() for p in model.parameters()),
        "gccPhatEstimatedDelaySeconds": tau, "referenceShiftSamples16k": shift,
        "contextSeconds": .1, "quietCalibrationUsedByNKF": False, "nkfCpuSeconds": seconds,
        "commonModelInputScale": .1, "modelInputScaleUndoneOnOutput": True,
        "comparisonDurationSeconds": duration, "outputs": outputs,
        "notes": ["Subjective same-capture comparison; no quiet-only annotation or echo-rejection score used.",
                  "A/B/C are level-matched with constant gains, shared raw-mic active windows and 5 ms edge fades.",
                  "Unscaled IEEE-float files preserve actual levels. DTLN/NKF bandwidth is not restored by upsampling.",
                  "No claim of singing preservation, handheld robustness, iPhone speed or product suitability."]}
    (output / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("captures", type=Path, nargs="+")
    parser.add_argument("--nkf-dir", type=Path, required=True)
    parser.add_argument("--vocals-helper", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    torch.set_num_threads(1)
    model, gcc_phat = load_model(args.nkf_dir)
    print(json.dumps({"sanity": sanity(model)}), flush=True)
    for capture in args.captures:
        result = evaluate(capture, args.output / capture.name, model, gcc_phat, args.vocals_helper)
        print(json.dumps({"take": capture.name, "nkfCpuSeconds": result["nkfCpuSeconds"],
                          "referenceShiftSamples16k": result["referenceShiftSamples16k"],
                          "files": [o["name"] + ".wav" for o in result["outputs"]]}), flush=True)


if __name__ == "__main__":
    main()
