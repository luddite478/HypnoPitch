#!/usr/bin/env python3
"""Prepare pinned mic models. Default: DTLN 512 + NKF -> Vocals; --profile all restores experiments."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import urllib.request
from mic_model_profiles import PROFILES, save_profile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--profile", choices=PROFILES, default="focused")
profile = parser.parse_args().profile
root = Path(__file__).resolve().parents[1] / "ios" / "NeuralMicModels"
manifest = json.loads((root / "manifest.json").read_text())
if profile == "all":
    frontend = manifest["echoOnlyFrontend"]
    data = (root / frontend["path"]).read_bytes()
    if len(data) != frontend["bytes"] or hashlib.sha256(data).hexdigest() != frontend["sha256"]:
        raise RuntimeError("Echo-only frontend integrity check failed; run export_mic_aec14_frontend.py")
for entry in manifest["files"] if profile == "all" else []:
    destination = root / entry["path"]
    if destination.is_file():
        existing = destination.read_bytes()
        if len(existing) == entry["bytes"] and hashlib.sha256(existing).hexdigest() == entry["sha256"]:
            print(f"Verified {entry['path']}")
            continue
    with urllib.request.urlopen(entry["url"], timeout=120) as response:
        data = response.read()
    if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
        raise RuntimeError(f"Model integrity check failed: {entry['path']}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(destination.suffix + ".download")
    temporary.write_bytes(data)
    temporary.replace(destination)
    print(f"Downloaded and verified {entry['path']}")

# The DTLN source is a pinned .mlpackage. Compile with the local Xcode version;
# source packages/cache stay outside app resources to avoid bundling them twice.
def compile_packages(key, cache_name, names):
    cache = root.parent.parent / ".dart_tool" / cache_name
    for entry in manifest[key]["files"]:
        destination = cache / entry["path"]
        data = destination.read_bytes() if destination.is_file() else b""
        if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
            with urllib.request.urlopen(entry["url"], timeout=120) as response:
                data = response.read()
            if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
                raise RuntimeError(f"Model integrity check failed: {entry['path']}")
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)
    for name in names:
        source = cache / (name + ".mlpackage")
        destination = root / (name + ".mlmodelc")
        source_weights = source / "Data/com.apple.CoreML/weights/weight.bin"
        compiled_weights = destination / "weights/weight.bin"
        if (destination / "coremldata.bin").is_file() and compiled_weights.is_file() and hashlib.sha256(compiled_weights.read_bytes()).digest() == hashlib.sha256(source_weights.read_bytes()).digest():
            print("Verified compiled", name)
            continue
        compiled = cache / "compiled"
        compiled.mkdir(parents=True, exist_ok=True)
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(source), str(compiled)], check=True)
        if destination.exists():
            shutil.rmtree(destination)
        shutil.copytree(compiled / (name + ".mlmodelc"), destination)
        print("Compiled", name)

compile_packages("dtln512", "mic_dtln512", ["DTLN_AEC_512_Part1", "DTLN_AEC_512_Part2"])
compile_packages("vocals", "mic_vocal_model", ["UVR-MDX-NET-Voc_FT"])

# NKF's converted source package is prepared locally before the iOS build.
nkf = manifest["nkf"]
nkf_source = root.parent.parent / nkf["sourcePackage"]
if not nkf_source.is_dir():
    raise RuntimeError(
        "Restore the pinned NKFGain.mlpackage locally or prepare it with tools/export_mic_nkf_model.py"
    )
for entry in nkf["files"]:
    data = (nkf_source / entry["path"]).read_bytes()
    if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
        raise RuntimeError(f"NKF source integrity check failed: {entry['path']}")
nkf_cache = root.parent.parent / ".dart_tool/mic_nkf/compiled"
nkf_cache.mkdir(parents=True, exist_ok=True)
subprocess.run(["xcrun", "coremlcompiler", "compile", str(nkf_source), str(nkf_cache)], check=True)
nkf_destination = root / "NKFGain.mlmodelc"
if nkf_destination.exists():
    shutil.rmtree(nkf_destination)
shutil.copytree(nkf_cache / "NKFGain.mlmodelc", nkf_destination)
print("Verified and compiled NKFGain")
save_profile(profile)
print(f"Selected build profile: {profile}. Other cached models were retained.")
