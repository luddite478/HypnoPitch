#!/usr/bin/env python3
"""Back up a built-in WAV library and replace it with 44.1 kHz mono 16-bit FLAC."""

import argparse
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory, mkdtemp


def convert(source, target, raw_pcm):
    target.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
            "-xerror", "-y", "-i", str(source), "-map", "0:a:0",
            "-ac", "1", "-ar", "44100", "-c:a", "pcm_s16le", "-f", "s16le",
            str(raw_pcm),
        ],
        check=True,
    )
    if not raw_pcm.stat().st_size:
        raise ValueError(f"Empty input: {source}")
    encode_flac(raw_pcm, target)


def encode_flac(raw_pcm, target):
    subprocess.run(
        [
            "flac", "-s", "-8", "--verify", "--no-padding", "--no-seektable",
            "--force-raw-format", "--endian=little", "--sign=signed",
            "--channels=1", "--bps=16", "--sample-rate=44100",
            "-o", str(target), str(raw_pcm),
        ],
        check=True,
    )
    subprocess.run(
        ["metaflac", "--remove", "--block-type=VORBIS_COMMENT", "--dont-use-padding",
         str(target)],
        check=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--backup-parent", type=Path, help="Directory outside the sample library")
    args = parser.parse_args()
    folder = args.folder.resolve()
    if not folder.is_dir():
        parser.error(f"directory does not exist: {folder}")
    for executable in ("ffmpeg", "flac", "metaflac"):
        if shutil.which(executable) is None:
            parser.error(f"{executable} must be installed and on PATH")

    samples = sorted(
        path for path in folder.rglob("*")
        if path.suffix.lower() == ".wav" and path.is_file() and not path.is_symlink()
    )
    if not samples:
        parser.error(f"no WAV files under {folder}")
    for source in samples:
        if source.with_suffix(".flac").exists():
            parser.error(f"FLAC output already exists for {source}")

    backup_parent = args.backup_parent.resolve() if args.backup_parent else folder.parent
    if backup_parent == folder or folder in backup_parent.parents:
        parser.error("the backup must be outside the sample library")
    backup_parent.mkdir(parents=True, exist_ok=True)
    backup = Path(mkdtemp(prefix="hypnopitch-original-wavs-", dir=backup_parent))
    for source in samples:
        original = backup / source.relative_to(folder)
        original.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, original)
    print(f"Backed up {len(samples)} WAV files in {backup}", flush=True)

    with TemporaryDirectory(prefix=".sample-conversion-", dir=folder.parent) as temporary:
        staging = Path(temporary)
        for source in samples:
            relative = source.relative_to(folder)
            convert(backup / relative, staging / "flac" / relative.with_suffix(".flac"),
                    staging / "audio.pcm")

        # Keep the library intact if decoding or encoding fails. Publish all
        # verified FLACs before retiring their matching source files.
        for source in samples:
            target = source.with_suffix(".flac")
            (staging / "flac" / target.relative_to(folder)).replace(target)
        for source in samples:
            source.unlink()

    print(f"Converted {len(samples)} samples to FLAC.")


if __name__ == "__main__":
    main()
