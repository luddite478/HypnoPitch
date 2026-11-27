"""Shared build profiles. The model store stays intact; only app resources vary."""
import json
from pathlib import Path

APP = Path(__file__).resolve().parents[1]
PROFILE_FILE = APP / ".dart_tool/mic_models/profile.json"
PROFILES = {
    "focused": {
        "modes": [2, 9, 10],
        "models": ["DTLN_AEC_512_Part1.mlmodelc", "DTLN_AEC_512_Part2.mlmodelc",
                   "NKFGain.mlmodelc", "UVR-MDX-NET-Voc_FT.mlmodelc"],
        # Apache notice remains necessary for retained experimental frontend
        # code, even though its model weights are excluded from focused builds.
        "licenses": ["DTLN-CoreML-LICENSE", "DTLN-Original-LICENSE", "NKF-LICENSE", "MDX-CoreML-LICENSE", "LICENSE"],
        "manifestKeys": ["dtln512", "vocals", "nkf"],
        "data": [],
    },
    "all": {
        "modes": list(range(11)),
        "models": ["DTLN_AEC_512_Part1.mlmodelc", "DTLN_AEC_512_Part2.mlmodelc",
                   "NKFGain.mlmodelc", "UVR-MDX-NET-Voc_FT.mlmodelc",
                   "localvqe-v1.3-4.8M-256ms.mlmodelc", "LocalVQEAECResidualMask.mlmodelc"],
        "licenses": ["DTLN-CoreML-LICENSE", "DTLN-Original-LICENSE", "NKF-LICENSE", "MDX-CoreML-LICENSE", "LICENSE"],
        "manifestKeys": None,
        "data": ["localvqe14_frontend.f32"],
    },
}


def active_profile(path=PROFILE_FILE):
    profile = json.loads(path.read_text())["profile"] if path.exists() else "focused"
    if profile not in PROFILES:
        raise ValueError(f"Unknown microphone model profile: {profile}")
    return profile


def save_profile(profile, path=PROFILE_FILE):
    if profile not in PROFILES:
        raise ValueError(f"Unknown microphone model profile: {profile}")
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".json.tmp")
    temporary.write_text(json.dumps({"profile": profile}, indent=2) + "\n")
    temporary.replace(path)
