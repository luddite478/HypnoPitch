#!/usr/bin/env python3
"""Export the exact pinned NKF gain network to an explicit-state ONNX graph.

Developer-only conversion; normal Android builds use the exported file. The
adaptive filter, alignment, STFT and overlap processing live in native code.
"""
import argparse
import hashlib
from pathlib import Path
import urllib.request

import onnx
import torch
from torch import nn
from torch.nn import functional as F

CHECKPOINT_SHA256 = "850ac29d41870b3256f0ef5d9651a3b9ceef8f475d475bd4cbaf79ff7273c231"
CHECKPOINT_URL = "https://raw.githubusercontent.com/fjiang9/NKF-AEC/8ac58fb8fb9ced48579f9aa310745c54f98d7e1f/src/nkf_epoch70.pt"


class Dense(nn.Module):
    def __init__(self, inputs, outputs):
        super().__init__()
        self.linear_real = nn.Linear(inputs, outputs)
        self.linear_imag = nn.Linear(inputs, outputs)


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
        reset = torch.sigmoid(ir + hr)
        update = torch.sigmoid(iz + hz)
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
    parser.add_argument("--output", type=Path, default=Path(__file__).parents[1] / "assets/mic_models/nkf_gain.onnx")
    args = parser.parse_args()
    checkpoint = args.checkpoint
    if checkpoint is None:
        checkpoint = Path(__file__).parents[1] / ".dart_tool/mic_nkf/nkf_epoch70.pt"
        if not checkpoint.exists():
            checkpoint.parent.mkdir(parents=True, exist_ok=True)
            with urllib.request.urlopen(CHECKPOINT_URL, timeout=60) as response:
                checkpoint.write_bytes(response.read())
    if hashlib.sha256(checkpoint.read_bytes()).hexdigest() != CHECKPOINT_SHA256:
        raise ValueError("NKF checkpoint integrity mismatch")
    network = GainNetwork().eval()
    state = torch.load(checkpoint, map_location="cpu", weights_only=True)
    network.load_state_dict({k.removeprefix("kg_net.").replace(".1.prelu.weight", ".1.weight"): v
                             for k, v in state.items()}, strict=True)
    inputs = tuple(torch.zeros(513, size) for size in (9, 9, 18, 18, 18, 18))
    names = ("feature_real", "feature_imag", "state_rr", "state_ir", "state_ri", "state_ii")
    outputs = ("gain_real", "gain_imag", "next_rr", "next_ir", "next_ri", "next_ii")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    torch.onnx.export(network, inputs, str(args.output), opset_version=17,
                      input_names=names, output_names=outputs,
                      do_constant_folding=True)
    onnx.checker.check_model(str(args.output))
    print(f"{args.output}: sha256={hashlib.sha256(args.output.read_bytes()).hexdigest()}")


if __name__ == "__main__":
    main()
