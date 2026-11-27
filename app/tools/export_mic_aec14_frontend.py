#!/usr/bin/env python3
"""Reproduce the bundled controller/window binary using Python's standard library."""
import ast
import hashlib
import io
import json
from pathlib import Path
import struct
import urllib.request
import zipfile

root = Path(__file__).resolve().parents[1] / "ios" / "NeuralMicModels"
entry = json.loads((root / "manifest.json").read_text())["echoOnlyFrontend"]
source = entry["source"]
with urllib.request.urlopen(source["url"], timeout=60) as response:
    data = response.read()
assert len(data) == source["bytes"] and hashlib.sha256(data).hexdigest() == source["sha256"]
parts = []
with zipfile.ZipFile(io.BytesIO(data)) as archive:
    for name in entry["arrays"]:
        file = io.BytesIO(archive.read(name + ".npy"))
        assert file.read(6) == b"\x93NUMPY"
        version = file.read(2)
        assert version in (b"\x01\x00", b"\x02\x00")
        length = struct.unpack("<H" if version[0] == 1 else "<I", file.read(2 if version[0] == 1 else 4))[0]
        header = ast.literal_eval(file.read(length).decode("latin1"))
        assert header["descr"] == "<f4" and not header["fortran_order"]
        parts.append(file.read())
output = b"".join(parts)
assert len(output) == entry["bytes"] and hashlib.sha256(output).hexdigest() == entry["sha256"]
(root / entry["path"]).write_bytes(output)
print("Reproduced and verified", entry["path"])
