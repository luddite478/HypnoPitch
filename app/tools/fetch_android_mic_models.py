#!/usr/bin/env python3
"""Restore pinned Android mic models and native inference runtimes.

The bundled artifacts are checked by SHA-256 before they are used. The
LocalVQE frontend weights are shared with the existing iOS experiment cache.
"""

import hashlib
import io
from pathlib import Path
import urllib.request
import zipfile

APP = Path(__file__).resolve().parents[1]
MODELS = APP / "assets/mic_models"
ANDROID_LIBS = APP / "android/app/src/main/jniLibs"
DTLN_COMMIT = "9d24e128b4f409db18227b8babb343016625921f"
# LiteRT 1.4.1 keeps the interpreter C API and supports 16 KB Android pages.
AAR_URL = "https://dl.google.com/dl/android/maven2/com/google/ai/edge/litert/litert/1.4.1/litert-1.4.1.aar"
AAR_SHA256 = "815ef39f7d40f579adda1c7bcb7ce090685fb286777ffd8283f33202f67da1b4"
ORT_AAR_URL = "https://repo.maven.apache.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/1.24.1/onnxruntime-android-1.24.1.aar"
ORT_AAR_SHA256 = "133134e2b01ffb91f8f66d46a3149f7fe402ac2e3e2d1df4f8fc679e999689f6"
VOCALS_URL = "https://huggingface.co/Politrees/UVR_resources/resolve/main/models/MDXNet/UVR-MDX-NET-Voc_FT.onnx"
HASHES = {
    "dtln_aec_512_1.tflite": "569f7c3cfac96b1e093229c3ca10b5d892f5b1906105b644e457f8245b4f7383",
    "dtln_aec_512_2.tflite": "fb423d867ab25d5f4716bd369c7126b6c84926175c019b832e71bf21de0e9907",
    "localvqe14_frontend.f32": "876b2e08d9c49f7eb70083a370efedb7fca869e9dc9745486aaa90c4d31ca26c",
    "nkf_gain.onnx": "10561e902c86fbee6484a8260e0fe0d6dc67629dc1ea7b47ac0240a88d3f11e8",
    "UVR-MDX-NET-Voc_FT.onnx": "534b2070fcc7df514b13ef660dc8cbb328679c2374d04354a5c42bb14ecce111",
    "arm64-v8a": "85b97f038170c1c3137ba5e2f70d1435cc2cda5a7b07570e2192a38a0b5bdda8",
    "x86_64": "935c6a66556fd8e0c1d061733d1cfa5f46eb950f1ac8f02347e0d2ee09833aa8",
}
ORT_HASHES = {
    "arm64-v8a": "71592ea77d4e6aed7877bbc3139a15cb77785c7d2a5b273c2832c3e56aca91b4",
    "x86_64": "f8875eef0e3587895fb79384908021952b0d5a8bbf55b707f7e9db54512e80ae",
}


def checked(data: bytes, expected: str, name: str) -> bytes:
    actual = hashlib.sha256(data).hexdigest()
    if actual != expected:
        raise RuntimeError(f"{name}: SHA-256 mismatch: {actual}")
    return data


def put(path: Path, data: bytes, expected: str) -> None:
    checked(data, expected, str(path))
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_bytes(data)
    temporary.replace(path)
    print(path.relative_to(APP))


def existing(path: Path, expected: str) -> bool:
    return path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == expected


def download(url: str, expected: str) -> bytes:
    with urllib.request.urlopen(url, timeout=180) as response:
        return checked(response.read(), expected, url)


def main() -> None:
    for name in ("dtln_aec_512_1.tflite", "dtln_aec_512_2.tflite"):
        destination = MODELS / name
        if not existing(destination, HASHES[name]):
            url = f"https://raw.githubusercontent.com/breizhn/DTLN-aec/{DTLN_COMMIT}/pretrained_models/{name}"
            put(destination, download(url, HASHES[name]), HASHES[name])
    frontend = MODELS / "localvqe14_frontend.f32"
    if not existing(frontend, HASHES[frontend.name]):
        source = APP / "ios/NeuralMicModels/localvqe14_frontend.f32"
        if not source.is_file():
            raise RuntimeError("Run tools/export_mic_aec14_frontend.py first to prepare LocalVQE weights")
        put(frontend, source.read_bytes(), HASHES[frontend.name])
    nkf = MODELS / "nkf_gain.onnx"
    if not existing(nkf, HASHES[nkf.name]):
        raise RuntimeError("Run tools/export_android_nkf_onnx.py with the pinned PyTorch checkpoint, then verify its SHA-256")
    vocals = MODELS / "UVR-MDX-NET-Voc_FT.onnx"
    if not existing(vocals, HASHES[vocals.name]):
        put(vocals, download(VOCALS_URL, HASHES[vocals.name]), HASHES[vocals.name])

    if any(not existing(ANDROID_LIBS / abi / "libtensorflowlite_jni.so", HASHES[abi])
           for abi in ("arm64-v8a", "x86_64")):
        archive = zipfile.ZipFile(io.BytesIO(download(AAR_URL, AAR_SHA256)))
        for abi in ("arm64-v8a", "x86_64"):
            destination = ANDROID_LIBS / abi / "libtensorflowlite_jni.so"
            if not existing(destination, HASHES[abi]):
                put(destination, archive.read(f"jni/{abi}/libtensorflowlite_jni.so"), HASHES[abi])
    if any(not existing(ANDROID_LIBS / abi / "libonnxruntime.so", ORT_HASHES[abi])
           for abi in ORT_HASHES):
        archive = zipfile.ZipFile(io.BytesIO(download(ORT_AAR_URL, ORT_AAR_SHA256)))
        for abi, expected in ORT_HASHES.items():
            destination = ANDROID_LIBS / abi / "libonnxruntime.so"
            if not existing(destination, expected):
                put(destination, archive.read(f"jni/{abi}/libonnxruntime.so"), expected)


if __name__ == "__main__":
    main()
