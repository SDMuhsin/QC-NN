#!/usr/bin/env python3
"""Cycles per pixel of the int8 leaf PE (lpe_i8) on real block-6 data (report of the model rdpipe uses: compile/i8rate.py).

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/rate_i8.py RUN/best.pt [--images 96]

The counting (plane masks, lockstep max over the PEs of rdpipe's n) is compile/i8rate.py; this script prints it per layer with the plane
histogram and the plane count of the golden's tile skip (dataflow.pe_array items, one 16-pixel tile).
"""
import argparse
import sys

import numpy as np
import torch

import export_lpe as E
from qc18bacc.compile import dataflow as D, i8rate as I8, program as P, rdpipe as RP


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--images", type=int, default=96)
    ap.add_argument("--batch", type=int, default=16)
    a = ap.parse_args()
    dev = "cuda"
    prog, _, val = P.build_program(a.ckpt)
    tile = {}

    def hook(p, planes, k, W):                                                          # golden tile skip: items per (image, tile, chunk)
        _, items = D.pe_array(p, planes, True, W)
        tile.setdefault(p.name, []).append(items.sum().item() / (items.shape[0] * items.shape[1] * p.nchunk))

    rate = I8.measure(prog, val, a.images, dev, a.batch, hook)
    print("layer  n  rows  pixels  planes/word(pixel mask)  planes/word(golden tile) | cycles/image: engine interval (i8rate.Rate.pipeline)  mean-PE  "
          "rdpipe (same) | worst image  mean cycles/pixel  | % of (pixel, chunk) with 0..8 planes")
    for p in I8.i8_passes(prog):
        U, n, blk = E.layer_split(p, rate=rate)
        L = p.Hout * p.Wout
        lk, mn = rate.per_image(p, n)
        hist = torch.bincount(rate.cnt[p.name].flatten().long(), minlength=9)
        hs = " ".join(f"{100 * h / hist.sum():.0f}" for h in hist.tolist())
        print(f"{p.name:6s}{n:3d}{max(b - a_ for a_, b in blk):5d}{L:7d}{rate.planes(p):18.3f}{np.mean(tile[p.name]):26.3f} |"
              f"{lk.float().mean():24.1f}{mn.mean():9.1f}{RP.Layer(p, rate, RP.SIZE_Q).cycles(n, E.OVH):14.1f} |{lk.max().item():8.0f}{lk.float().mean() / L:14.2f}  | {hs}")
        sl = rate.carry_slack(p, n)
        print(f"       carry wait over {len(lk)} images: {int(rate.carry_wait(p, n).sum())} cycles, minimum slack {'-' if sl.min() >= I8.NO_CARRY else int(sl.min())} cycles (wait if < 0)")
        print("       per image (engine interval incl. carry wait, start bubble, window, lane stage): mean / p50 / p95 / p99 / max = " + " / ".join(f"{v:.0f}" for v in rate.dist(p, n)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
