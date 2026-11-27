#!/usr/bin/env python3
"""Local listening exports from revision-9 calibration stages (requires NumPy).

python3 app/tools/compare_mic_calibration.py /tmp/Mic_ID --output /tmp/listening
Add --quiet-only ONLY when the user stayed quiet during both recorded loops.
This tool never runs a model, fits a canceller, or modifies the captured stages.
"""
import argparse
import csv
import json
import math
from pathlib import Path
import struct
import wave

import numpy as np


def db(value):
    return 20 * math.log10(value) if value > 0 else None


def rms(samples):
    return float(np.sqrt(np.mean(np.square(samples, dtype=np.float64)))) if len(samples) else 0.0


def window_rms(samples, rate):
    size = rate // 20
    return np.array([rms(samples[i:i + size]) for i in range(0, len(samples), size)])


def level(samples, rate):
    return {"frames": len(samples), "sampleRate": rate, "rmsDbfs": db(rms(samples)),
            "peakDbfs": db(float(np.max(np.abs(samples))))}


def float_wav(path, samples, rate):
    """IEEE float preserves unscaled values, including peaks outside [-1, 1]."""
    payload = np.asarray(samples, dtype="<f4").tobytes()
    fmt = struct.pack("<HHIIHH", 3, 1, rate, rate * 4, 4, 32)
    fact = struct.pack("<I", len(samples))
    chunks = b"fmt " + struct.pack("<I", len(fmt)) + fmt
    chunks += b"fact" + struct.pack("<I", len(fact)) + fact
    chunks += b"data" + struct.pack("<I", len(payload)) + payload
    path.write_bytes(b"RIFF" + struct.pack("<I", 4 + len(chunks)) + b"WAVE" + chunks)


def matched_gains(before, after, rate):
    # Use the SAME activity windows for both stages. This matches signal level,
    # not the unknown live singer's loudness; backing can dominate these windows.
    windows = [window_rms(x, rate) for x in (before, after)]
    active = windows[0] >= max(1e-5, float(np.max(windows[0])) * .1)
    if not np.any(active):
        return None
    levels = [float(np.quantile(x[active], .9)) for x in windows]
    if min(levels) < 1e-5:
        return None  # Do not turn silence/numerical noise into an audition track.
    ceiling, max_boost = 10 ** (-1 / 20), 10 ** (18 / 20)
    peaks = [float(np.max(np.abs(x))) for x in (before, after)]
    target = min(10 ** (-18 / 20), *(v * min(max_boost, ceiling / p)
                                    for v, p in zip(levels, peaks)))
    return [target / v for v in levels]


def listening_wav(path, samples, gain, rate):
    audio = np.asarray(samples, dtype=np.float64) * gain
    fade = min(round(.005 * rate), len(audio) // 2)
    if fade:
        ramp = np.arange(fade, dtype=np.float64) / fade
        audio[:fade] *= ramp
        audio[-fade:] *= ramp[::-1]
    if float(np.max(np.abs(audio))) > 1 + 1e-6:
        raise ValueError("Listening gain would clip")
    with wave.open(str(path), "wb") as out:
        out.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        out.writeframes(np.rint(audio * 32767).astype("<i2").tobytes())


def load_capture(directory):
    if not (directory / "comparison.json").exists():
        directory = directory / "calibration_comparison"
    manifest = json.loads((directory / "comparison.json").read_text())
    if manifest.get("schemaVersion") != 1 or manifest.get("normalized") is not False or manifest.get("faded") is not False:
        raise ValueError("Expected unscaled, unfaded calibration comparison schema 1")
    stages = {}
    for name, rate, key in (("raw", 48000, "frames48k"), ("subtraction", 48000, "frames48k"),
                            ("vocalsInput", 44100, "frames44k1"), ("vocals", 44100, "frames44k1")):
        filename = manifest["files"][name]
        if not isinstance(filename, str) or Path(filename).name != filename:
            raise ValueError("Stage filenames must be local basenames")
        samples = np.fromfile(directory / filename, dtype="<f4")
        if not len(samples) or len(samples) != manifest[key] or not np.all(np.isfinite(samples)):
            raise ValueError(f"Invalid or incomplete {name} stage")
        stages[name] = (samples, rate)
    if abs(manifest["frames48k"] / 48000 - manifest["frames44k1"] / 44100) > 1 / 44100:
        raise ValueError("Stage durations do not describe the same interval")
    gain = manifest["publishedOutputGain"]
    if not math.isfinite(gain) or gain <= 0:
        raise ValueError("Invalid published output gain")
    return manifest, stages


def compare(source, destination, quiet_only=False):
    manifest, stages = load_capture(source)
    if destination.exists() and any(destination.iterdir()):
        raise ValueError("Use an empty output directory to avoid mixing takes")
    destination.mkdir(parents=True, exist_ok=True)
    filenames = {"raw": "01_raw_mic_unscaled.wav", "subtraction": "02_subtraction_48k_unscaled.wav",
                 "vocalsInput": "03_before_vocals_44k1_unscaled.wav", "vocals": "04_after_vocals_unscaled.wav"}
    for name, (samples, rate) in stages.items():
        float_wav(destination / filenames[name], samples, rate)

    before, after = stages["vocalsInput"][0], stages["vocals"][0]
    # The current adapter compensates its own codec timing. No correlation with
    # live singing or level fitting is used to manufacture a cleaner difference.
    delay = manifest["separatorDelaySamples44k1"]
    if not isinstance(delay, int) or abs(delay) >= len(before):
        raise ValueError("Invalid separator delay")
    if delay > 0:
        aligned_before, aligned_after = before[:-delay], after[delay:]
    elif delay < 0:
        aligned_before, aligned_after = before[-delay:], after[:delay]
    else:
        aligned_before, aligned_after = before, after
    removed = aligned_before.astype(np.float64) - aligned_after
    float_wav(destination / "05_removed_by_vocals_unscaled.wav", removed, 44100)

    report = {"source": str(source.resolve()), "capture": manifest,
              "quietOnlyUserAssertion": quiet_only,
              "levels": {k: level(*v) for k, v in stages.items()},
              "separatorRmsChangeDb": db(rms(after) / rms(before)) if rms(before) else None,
              "publishedOutputGainDb": db(manifest["publishedOutputGain"]),
              "differenceDelaySamples44k1": delay,
              "differenceGainFit": False,
              "listeningGainsDb": None,
              "notes": ["No clean singing target: level changes are not preservation or echo-rejection scores.",
                        "Null dB means silence or an undefined ratio, not zero dB."]}
    if not quiet_only:
        gains = matched_gains(before, after, 44100)
        if gains:
            report["listeningGainsDb"] = dict(zip(("before", "after"), map(db, gains)))
            listening_wav(destination / "listen_A_subtraction.wav", before, gains[0], 44100)
            listening_wav(destination / "listen_B_vocals.wav", after, gains[1], 44100)
        # One common safe gain for input, output and difference; this permits
        # listening to the removed signal without independent normalization.
        common = min(1.0, 10 ** (-1 / 20) / max(float(np.max(np.abs(x))) for x in
                                             (aligned_before, aligned_after, removed))) if np.any(before) or np.any(after) else 1.0
        report["differenceCommonGainDb"] = db(common)
        listening_wav(destination / "listen_C_removed_common_gain.wav", removed, common, 44100)
        report["notes"].append("A/B match total signal in shared active windows; backing can affect the match. C uses a separate common safe gain reported here.")
    else:
        # No fitting to the second mic pass. Keep start-up/reverb differences
        # visible, and retain absolute levels rather than matching the residual.
        raw, residual = stages["raw"][0], stages["subtraction"][0]
        regions = {"wholeVoiceInterval": (0, len(raw)),
                   "first100ms": (0, min(4800, len(raw))),
                   "after100ms": (min(4800, len(raw)), len(raw))}
        report["quietSubtractionEnergyReductionDb"] = {}
        for name, (begin, end) in regions.items():
            denominator, numerator = rms(raw[begin:end]), rms(residual[begin:end])
            report["quietSubtractionEnergyReductionDb"][name] = (
                -db(numerator / denominator) if numerator and denominator else None)
        report["notes"].append("Quiet energy reduction applies only if BOTH loops contained no live voice; it does not establish singing preservation.")

    with (destination / "levels_50ms.csv").open("w", newline="") as out:
        writer = csv.writer(out)
        writer.writerow(("startSeconds", "endSeconds", "beforeRmsDbfs", "afterRmsDbfs"))
        for i, (a, b) in enumerate(zip(window_rms(before, 44100), window_rms(after, 44100))):
            writer.writerow((i * .05, min((i + 1) * .05, len(before) / 44100), db(a), db(b)))
    (destination / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    (destination / "LISTEN.txt").write_text(
        "All files describe the same recorded voice interval.\n"
        "01-05 are unscaled IEEE-float WAVs; they retain actual level changes.\n"
        "05 = exact MDX input minus its time-aligned output, without gain fitting.\n"
        + ("Quiet-only: inspect 02 before MDX and report.json; no loudness matching applied.\n" if quiet_only else
           "Listen A/B for backing bleed, sustained notes, vibrato and quiet tails.\n"
           "A/B use fixed per-file gains with a common achievable active-window RMS.\n"
           "C is the removed signal at a separate common safe gain (see report).\n")
        + "A quieter output alone proves neither echo cancellation nor voice preservation.\n"
        "levels_50ms.csv exposes level changes over time; raw data stays untouched.\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path, help="Copied take archive or calibration_comparison folder")
    parser.add_argument("--output", type=Path, required=True, help="New or empty local output directory")
    parser.add_argument("--quiet-only", action="store_true", help="Assert both loops were quiet; report acoustic residual before MDX without loudness matching")
    args = parser.parse_args()
    try:
        report = compare(args.capture, args.output, args.quiet_only)
    except (ValueError, KeyError, OSError) as error:
        parser.exit(1, f"Comparison failed: {error}\n")
    print(json.dumps({"output": str(args.output.resolve()), "separatorRmsChangeDb": report["separatorRmsChangeDb"],
                      "publishedOutputGainDb": report["publishedOutputGainDb"],
                      "listeningGainsDb": report["listeningGainsDb"]}, indent=2))


if __name__ == "__main__":
    main()
