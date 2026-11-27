#!/usr/bin/env python3
"""Convert WAVs in place to mono, 44.1 kHz, 16-bit PCM."""

import argparse
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory, mkdtemp
import wave


def matches_target(path):
    try:
        with wave.open(str(path), "rb") as sound:
            return (
                sound.getnchannels() == 1
                and sound.getframerate() == 44100
                and sound.getsampwidth() == 2
                and sound.getcomptype() == "NONE"
                and sound.getnframes() > 0
            )
    except (wave.Error, EOFError):
        return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    folder = args.folder.resolve()
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        parser.error("ffmpeg must be installed and on PATH")
    if not folder.is_dir():
        parser.error(f"directory does not exist: {folder}")

    samples = sorted(
        path for path in folder.rglob("*")
        if path.suffix.lower() == ".wav" and path.is_file() and not path.is_symlink()
    )
    if not samples:
        parser.error(f"no WAV files under {folder}")

    to_convert = [path for path in samples if not matches_target(path)]
    if not to_convert:
        print(f"All {len(samples)} WAV files already match the target.")
        return

    with TemporaryDirectory(prefix=".sample-conversion-", dir=folder.parent) as temporary:
        staging = Path(temporary)
        for source in to_convert:
            target = staging / source.relative_to(folder)
            target.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(
                [
                    ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error",
                    "-xerror", "-n", "-i", str(source), "-map", "0:a:0",
                    "-ac", "1", "-ar", "44100", "-c:a", "pcm_s16le", str(target),
                ],
                check=True,
            )
            if not matches_target(target):
                raise RuntimeError(f"Unexpected output format or empty audio: {source}")

        backup = Path(mkdtemp(prefix="hypnopitch-original-wavs-"))
        for source in to_convert:
            original = backup / source.relative_to(folder)
            original.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, original)
        print(f"Originals backed up in {backup}", flush=True)

        for source in to_convert:
            target = staging / source.relative_to(folder)
            shutil.copymode(source, target)
            target.replace(source)

    for sample in samples:
        if not matches_target(sample):
            raise RuntimeError(f"Verification failed: {sample}")
    print(f"Verified {len(samples)} WAVs: {len(to_convert)} converted in place, "
          f"{len(samples) - len(to_convert)} already matched.")


if __name__ == "__main__":
    main()
