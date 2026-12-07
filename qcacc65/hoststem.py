"""Host-side stem layout: CONSTRAINT RELAXATION, measurement only, not accepted by the unchanged qc18bacc flow.

The stem QC conv has cin = 3 zero-padded to 8 input-channel slots, so 5 of its 8 slots always read zeros.  Here the
stem reads 8 channels that the host computes from the RGB image (kind "gain": R, G, B, R/2, G/2, B/2, Y, Y/2 with
Y = (R+G+B)/3; kind "dup": R, G, B, R, G, B, R, G).  Every expanded channel is a fixed linear function of the int8
image, hence host-computable.  The trained network needs the host to write 8 image channels instead of 3 + 5 zeros:
no RTL change, but the image preprocessing and the export flow differ.  The latent theta keeps its shape [8, 9, 8]
and no parameter is added, so checkpoints keep the normal key set and shapes.  It measures what a different host-side
image layout would buy; it is not deployable on the existing hardware flow.
    CUDA_VISIBLE_DEVICES=1 python3 -m qcacc65.hoststem --host-stem gain|dup <qc18b.train_bin options> --out DIR
"""
import argparse
import sys

import torch

from qc18.model import ConvBN

from . import train


def expand(x, kind):
    """normalised NCHW image [N, 3, H, W] (R, G, B) -> [N, 8, H, W], channels_last, same dtype."""
    r, g, b = x[:, 0:1], x[:, 1:2], x[:, 2:3]
    if kind == "gain":
        y = (r + g + b) / 3
        out = torch.cat([r, g, b, r / 2, g / 2, b / 2, y, y / 2], 1)
    elif kind == "dup":
        out = torch.cat([r, g, b, r, g, b, r, g], 1)
    else:
        raise ValueError(kind)
    return out.contiguous(memory_format=torch.channels_last)


class HostStem(ConvBN):
    """stem ConvBN reading the 8 host-computed channels (kind set by attach)."""

    def forward(self, x):
        return self.bn(self.conv(expand(x, self.kind)))


def attach(model, kind):
    """Turn model.stem into a HostStem in place (no parameter added or replaced)."""
    stem = model.stem
    assert stem.conv.cin == 3 and stem.conv.mode in ("signed", "unsigned"), "stem must be a 3-channel QC conv"
    assert kind in ("gain", "dup")
    stem.conv.cin = 8
    stem.kind = kind
    stem.__class__ = HostStem
    return model


if __name__ == "__main__":
    p = argparse.ArgumentParser(allow_abbrev=False)
    p.add_argument("--host-stem", required=True, choices=["gain", "dup"])
    x, rest = p.parse_known_args()
    sys.argv = sys.argv[:1] + rest

    def bind(model):
        attach(model, x.host_stem)
        print(f"host-stem {x.host_stem} (constraint relaxation, not deployable on the existing flow)", flush=True)

    train.run(bind)
