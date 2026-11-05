#!/usr/bin/env python3
"""Assemble selected model resources in a built iOS app; never prune the store."""
import argparse
import json
from pathlib import Path
import shutil
import tempfile

from mic_model_profiles import APP, PROFILES, active_profile


def bundle(store, output, profile):
    spec = PROFILES[profile]
    store, output = store.resolve(), output.absolute()
    # This script replaces a generated app resource directory, never the model
    # store, recordings, or arbitrary user folders.
    if output.name != "NeuralMicModels" or output.parent.suffix != ".app" or output.is_symlink():
        raise ValueError("Output must be a real NeuralMicModels directory directly inside a built .app")
    if store == output.resolve() or store in output.resolve().parents:
        raise ValueError("Output must not replace or sit inside the source model store")
    required = spec["models"] + spec["licenses"] + spec["data"]
    for name in required:
        path = store / name
        if not path.exists() or (name.endswith(".mlmodelc") and not (path / "coremldata.bin").is_file()):
            raise ValueError(f"Missing model resource {name}. Run python3 tools/fetch_mic_neural_model.py --profile {profile}")
    manifest = json.loads((store / "manifest.json").read_text())
    selected = manifest if spec["manifestKeys"] is None else {k: manifest[k] for k in spec["manifestKeys"]}
    metadata = {"schemaVersion": 1, "profile": profile, "enabledModes": spec["modes"], "models": spec["models"]}
    output.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=".mic-models-", dir=output.parent))
    try:
        for name in required:
            source = store / name
            if source.is_dir():
                shutil.copytree(source, staging / name)
            else:
                shutil.copy2(source, staging / name)
        (staging / "manifest.json").write_text(json.dumps(selected, indent=2) + "\n")
        (staging / "profile.json").write_text(json.dumps(metadata, indent=2) + "\n")
        notice = ("Focused build: only DTLN 512 (2) and NKF -> Vocals (9) are enabled.\n"
                  "Bundled weights: DTLN-AEC 512, NKF gain network, UVR MDX-Net Voc FT.\n"
                  "The following notices also cover retained experimental code; unselected model weights are not bundled.\n\n"
                  if profile == "focused" else "") + (store / "NOTICE.md").read_text()
        code_notice = APP / "native/third_party/localvqe_aec/NOTICE.md"
        if code_notice.exists():
            notice += "\nRetained frontend code notice:\n" + code_notice.read_text()
        (staging / "NOTICE.md").write_text(notice)
        if output.exists():
            shutil.rmtree(output)
        staging.replace(output)
    finally:
        if staging.exists():
            shutil.rmtree(staging)
    return metadata


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-root", type=Path, default=APP / "ios/NeuralMicModels")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--profile", choices=PROFILES)
    args = parser.parse_args()
    profile = args.profile or active_profile()
    try:
        result = bundle(args.model_root, args.output, profile)
    except (ValueError, KeyError, OSError) as error:
        parser.exit(1, f"Microphone model packaging failed: {error}\n")
    print(f"Bundled microphone profile {profile}; modes {result['enabledModes']}")


if __name__ == "__main__":
    main()
