"""Compare the production native adapter with pinned upstream PyTorch NKF.

Requires the host binary built from mic_nkf_model_test.mm, the compiled gain
model, and two synchronized 16 kHz float32 files. No audio upload or clean target.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).parents[1] / "tools"))
from evaluate_mic_nkf import infer, load_model


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native-binary", type=Path, required=True)
    parser.add_argument("--compiled-model-dir", type=Path, required=True)
    parser.add_argument("--nkf-dir", type=Path, required=True)
    parser.add_argument("--mic", type=Path, required=True)
    parser.add_argument("--reference", type=Path, required=True)
    args = parser.parse_args()
    model, _ = load_model(args.nkf_dir)
    torch.set_num_threads(1)
    with tempfile.TemporaryDirectory(prefix="nkf-parity-") as folder:
        output = Path(folder) / "native.f32"
        env = dict(os.environ, HP_MIC_NKF_MODEL_DIR=str(args.compiled_model_dir.resolve()))
        run = subprocess.run([str(args.native_binary.resolve()), str(args.mic.resolve()),
                              str(args.reference.resolve()), str(output)], env=env, capture_output=True, text=True)
        if run.returncode:
            raise RuntimeError(run.stderr or run.stdout)
        native_report = json.loads(run.stdout)
        mic = np.fromfile(args.mic, dtype="<f4")
        reference = np.fromfile(args.reference, dtype="<f4")
        # Compare identical streams and the native-reported delay, isolating
        # neural/STFT parity from GCC FFT-grid differences between hosts.
        aligned = np.pad(reference, (native_report["delaySamples"], 0))[:len(reference)]
        expected = infer(model, aligned, mic)
        native = np.fromfile(output, dtype="<f4")
        if native.shape != expected.shape:
            raise ValueError("Native/PyTorch length mismatch")
        error = native.astype(np.float64) - expected
        snr = float(10 * np.log10(np.sum(expected.astype(np.float64) ** 2) / max(1e-30, np.sum(error ** 2))))
        maximum = float(np.max(np.abs(error)))
        if snr < 60 or maximum > 1e-4:
            raise ValueError(f"Native/PyTorch mismatch: SNR={snr}, maximum={maximum}")
        print(json.dumps({"snrDb": snr, "maximumError": maximum, **native_report}, indent=2))


if __name__ == "__main__":
    main()
