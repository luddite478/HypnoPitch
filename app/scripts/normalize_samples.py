#!/usr/bin/env python3
"""Normalize the built-in FLAC library and keep a backup of the source files."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from math import isfinite
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory, mkdtemp

from convert_samples import encode_flac


TARGET_LUFS = -23.0
TRUE_PEAK_CEILING = -1.5
# Leave headroom for 16-bit rounding and the meter's reported precision.
PEAK_LIMIT = TRUE_PEAK_CEILING - 0.1
FFMPEG = ["ffmpeg", "-nostdin", "-nostats", "-hide_banner", "-xerror"]


def measure(path):
    result = subprocess.run(
        [*FFMPEG, "-i", str(path), "-af",
         "apad=whole_dur=0.42,loudnorm=I=-23:TP=-1.5:LRA=7:print_format=json",
         "-f", "null", "-"],
        capture_output=True, text=True, check=True,
    )
    stats, _ = json.JSONDecoder().raw_decode(result.stderr[result.stderr.rindex("{"):])
    return float(stats["input_i"]), float(stats["input_tp"])


def stream_info(path):
    with path.open("rb") as audio:
        if audio.read(8) != b"fLaC\x80\x00\x00\x22":
            raise ValueError(f"Expected FLAC with only a STREAMINFO block: {path}")
        packed = int.from_bytes(audio.read(34)[10:18], "big")
    rate, channels, bits = packed >> 44, (packed >> 41) & 7, (packed >> 36) & 31
    frames = packed & ((1 << 36) - 1)
    if (rate, channels, bits) != (44100, 0, 15) or not frames:
        raise ValueError(f"Expected 44.1 kHz mono 16-bit FLAC: {path}")
    return frames


def normalize(source, target):
    frames = stream_info(source)
    loudness, peak = measure(source)
    target.parent.mkdir(parents=True, exist_ok=True)
    if not isfinite(peak):
        shutil.copy2(source, target)
        return "silent"

    peak_gain = PEAK_LIMIT - peak
    # Meter short hits with silence padding. Render gain on the original audio.
    if not isfinite(loudness):
        gain, mode = peak_gain, "peak only"
    elif TARGET_LUFS - loudness > peak_gain:
        gain, mode = peak_gain, "true-peak limited"
    else:
        gain, mode = TARGET_LUFS - loudness, "loudness target"

    raw_pcm = target.with_suffix(".pcm")
    for _ in range(4):
        subprocess.run(
            [*FFMPEG, "-loglevel", "error", "-i", str(source), "-af",
             f"volume={gain:.4f}dB", "-c:a", "pcm_s16le", "-f", "s16le", str(raw_pcm)],
            check=True,
        )
        encode_flac(raw_pcm, target)
        raw_pcm.unlink()
        if stream_info(target) != frames:
            raise ValueError(f"Sample duration changed: {source}")
        final_loudness, final_peak = measure(target)
        if final_peak > TRUE_PEAK_CEILING:
            raise ValueError(f"Output exceeds {TRUE_PEAK_CEILING} dBTP: {source} ({final_peak})")
        correction = TARGET_LUFS - final_loudness
        if mode == "peak only" or abs(correction) <= 0.2:
            return mode
        # Absolute gating can change which blocks count after a gain adjustment.
        if correction > 0 and gain >= peak_gain:
            return "true-peak limited"
        gain = min(gain + correction, peak_gain)
        target.unlink()
    raise ValueError(f"Output missed loudness target: {source} ({final_loudness} LUFS)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--backup-parent", type=Path, required=True)
    args = parser.parse_args()
    folder, backup_parent = args.folder.resolve(), args.backup_parent.resolve()
    if backup_parent == folder or folder in backup_parent.parents:
        parser.error("the backup must be outside the sample library")
    samples = sorted(p.relative_to(folder) for p in folder.rglob("*.flac")
                     if p.is_file() and not p.is_symlink())
    if not samples:
        parser.error(f"no FLAC files under {folder}")
    for executable in ("ffmpeg", "flac", "metaflac"):
        if shutil.which(executable) is None:
            parser.error(f"{executable} must be installed and on PATH")

    backup_parent.mkdir(parents=True, exist_ok=True)
    backup = Path(mkdtemp(prefix="hypnopitch-before-loudness-", dir=backup_parent))
    for relative in samples:
        original = backup / relative
        original.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(folder / relative, original)
    manifest = folder.parent / "samples_manifest.json"
    if manifest.is_file():
        shutil.copy2(manifest, backup / manifest.name)
    print(f"Backed up {len(samples)} FLAC files in {backup}", flush=True)

    with TemporaryDirectory(prefix=".sample-normalization-", dir=folder.parent) as temp:
        staging = Path(temp)
        with ThreadPoolExecutor(max_workers=6) as workers:
            modes = list(workers.map(lambda p: normalize(backup / p, staging / p), samples))
        for relative in samples:
            (staging / relative).replace(folder / relative)
    for mode in sorted(set(modes)):
        print(f"{mode}: {modes.count(mode)}")


if __name__ == "__main__":
    main()
