#!/usr/bin/env python3
"""Reproduce the bundled NKF gain model from its pinned official checkpoint.

Developer-only: requires torch/coremltools. Normal app builds use the already
exported source package and fetch_mic_neural_model.py; they do not require torch.
NKF architecture/weights: Tencent, BSD-3-Clause; see bundled NKF-LICENSE.
"""
import argparse
import hashlib
import json
from pathlib import Path
import urllib.request

import coremltools as ct
import numpy as np
import torch
from torch import nn
from torch.nn import functional as F

CHECKPOINT_SHA = "850ac29d41870b3256f0ef5d9651a3b9ceef8f475d475bd4cbaf79ff7273c231"
CHECKPOINT_URL = "https://raw.githubusercontent.com/fjiang9/NKF-AEC/gh-pages/src/nkf_epoch70.pt"


class Dense(nn.Module):
    def __init__(self, input_size, output_size):
        super().__init__()
        self.linear_real = nn.Linear(input_size, output_size)
        self.linear_imag = nn.Linear(input_size, output_size)


class GainNetwork(nn.Module):
    def __init__(self):
        super().__init__()
        self.fc_in = nn.Sequential(Dense(9, 18), nn.PReLU())
        self.complex_gru = nn.Module()
        self.complex_gru.gru_r = nn.GRU(18, 18, batch_first=True)
        self.complex_gru.gru_i = nn.GRU(18, 18, batch_first=True)
        self.fc_out = nn.Sequential(Dense(18, 18), nn.PReLU(), Dense(18, 4))

    @staticmethod
    def cell(layer, x, hidden):
        ir, iz, inn = F.linear(x, layer.weight_ih_l0, layer.bias_ih_l0).chunk(3, dim=1)
        hr, hz, hn = F.linear(hidden, layer.weight_hh_l0, layer.bias_hh_l0).chunk(3, dim=1)
        reset, update = torch.sigmoid(ir + hr), torch.sigmoid(iz + hz)
        new = torch.tanh(inn + reset * hn)
        return (1 - update) * new + update * hidden

    def forward(self, feature_real, feature_imag, state_rr, state_ir, state_ri, state_ii):
        real = self.fc_in[1](self.fc_in[0].linear_real(feature_real))
        imag = self.fc_in[1](self.fc_in[0].linear_imag(feature_imag))
        rr = self.cell(self.complex_gru.gru_r, real, state_rr)
        ir = self.cell(self.complex_gru.gru_r, imag, state_ir)
        ri = self.cell(self.complex_gru.gru_i, real, state_ri)
        ii = self.cell(self.complex_gru.gru_i, imag, state_ii)
        real = self.fc_out[1](self.fc_out[0].linear_real(rr - ii))
        imag = self.fc_out[1](self.fc_out[0].linear_imag(ri + ir))
        return self.fc_out[2].linear_real(real), self.fc_out[2].linear_imag(imag), rr, ir, ri, ii


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path)
    parser.add_argument("--output", type=Path, default=Path(__file__).parents[1] / "native/models/NKFGain.mlpackage")
    args = parser.parse_args()
    checkpoint = args.checkpoint or Path(__file__).parents[1] / ".dart_tool/mic_nkf/nkf_epoch70.pt"
    if not checkpoint.exists():
        checkpoint.parent.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(CHECKPOINT_URL, timeout=30) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != CHECKPOINT_SHA:
            raise ValueError("NKF checkpoint integrity mismatch")
        checkpoint.write_bytes(data)
    if hashlib.sha256(checkpoint.read_bytes()).hexdigest() != CHECKPOINT_SHA:
        raise ValueError("NKF checkpoint integrity mismatch")
    network = GainNetwork().eval()
    state = torch.load(checkpoint, map_location="cpu", weights_only=True)
    network.load_state_dict({k.removeprefix("kg_net.").replace(".1.prelu.weight", ".1.weight"): v
                             for k, v in state.items()}, strict=True)
    names = ["feature_real", "feature_imag", "state_rr", "state_ir", "state_ri", "state_ii"]
    output_names = ["gain_real", "gain_imag", "next_rr", "next_ir", "next_ri", "next_ii"]
    examples = tuple(torch.zeros(513, size) for size in [9, 9, 18, 18, 18, 18])
    traced = torch.jit.trace(network, examples)
    model = ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT32,
        inputs=[ct.TensorType(name=n, shape=tuple(t.shape), dtype=np.float32) for n, t in zip(names, examples)],
        outputs=[ct.TensorType(name=n, dtype=np.float32) for n in output_names])
    model.author = "Tencent NKF-AEC; HypnoPitch real-valued Core ML conversion"
    model.short_description = "NKF-AEC gain network, 5302 parameters; BSD-3-Clause"
    args.output.parent.mkdir(parents=True, exist_ok=True)
    model.save(str(args.output))
    # Check manual GRU cells against PyTorch's native recurrent implementation.
    torch.manual_seed(13)
    x, h = torch.randn(513, 18), torch.randn(513, 18)
    with torch.no_grad():
        _, expected = network.complex_gru.gru_r(x[:, None, :], h[None, :, :])
        actual = network.cell(network.complex_gru.gru_r, x, h)
    if not torch.allclose(actual, expected[0], atol=2e-6, rtol=2e-6):
        raise ValueError("Manual GRU conversion mismatch")
    files = [{"path": str(p.relative_to(args.output)), "bytes": p.stat().st_size,
              "sha256": hashlib.sha256(p.read_bytes()).hexdigest()}
             for p in sorted(args.output.rglob("*")) if p.is_file()]
    print(json.dumps({"checkpointSha256": CHECKPOINT_SHA, "files": files}, indent=2))


if __name__ == "__main__":
    main()
