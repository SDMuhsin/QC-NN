#!/usr/bin/env python3
"""Throughput check of the window former (win) at the rdpipe pixel rate: per conv pass, cycles available vs needed.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/rate_win.py RUN/best.pt [--t 3628] [--images 10000] [--rate-cache FILE]

For the rdpipe plan at the interval target T (same model, PE counts, int8 sizing as `python3 -m qc18bacc.compile.rdpipe`): the engine of a pass runs
cycles = rdpipe cycles per image; the window former must keep up on three paths (cycles per image, need vs available, per output row):
  former   patch generation of one output row = NC x NP x RC reads (3 x 3; RC = W + 2 stride 1, W + 1 stride 2) or NP x Wout x NB (1x1), + 4
           (start / drain); available: cycles per output row = cycles / Hout
  input    the producer writes W x NB x (NP / IW) words per input row, one word per cycle; available: cycles / H per input row
  patches  one patch per cycle into the PE buffers: patches per row = Wout x NC x NP vs the former cycles (patch rate <= 1 / cycle by construction)
`util` = need / available (< 1: the former never stalls the PEs at the steady rate).
"""
import argparse
import os
import sys

import torch

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "..")))

from qc18bacc.compile import i8rate as I8  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402
from qc18bacc.compile import rdpipe as RP  # noqa: E402

OVERHEAD = 4        # cycles per output row: start condition / pipeline drain of win_fmt (cool 2 + issue-to-emit latency)


def need(p):
    """(former cycles per output row, input words per input row, patches per output row) of pass p."""
    nb, np_ = p.cin // 32, p.inb
    wo = p.Wout
    if p.k == 3:
        rc = p.Win + 2 if p.stride == 1 else p.Win + 1
        return nb * np_ * rc + OVERHEAD, p.Win * nb * (np_ // (2 if np_ > 1 else 1)), wo * nb * np_
    return np_ * wo * nb + OVERHEAD, p.Win * nb * (np_ // (2 if np_ > 1 else 1)), wo * np_


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--t", type=int, default=RP.T_REF)
    ap.add_argument("--images", type=int, default=RP.IMAGES)
    ap.add_argument("--rate-cache")
    a = ap.parse_args()
    torch.backends.cudnn.deterministic, torch.backends.cudnn.benchmark = True, False
    prog, _, val = P.build_program(a.ckpt, split=RP.SPLIT)
    rate = I8.measure(prog, val, a.images, cache=a.rate_cache)
    layers = RP.conv_layers(prog, rate, RP.SIZE_Q)
    plan = RP.plan(prog, layers, a.t, 2.0, RP.Cost())
    print(f"rdpipe plan T {a.t}: images [0:{a.images}] (int8 sizing: worst image)")
    print("pass   geometry          n  cyc/img | former need/avail per out row  util | input words need/avail per in row  util | cyc/px avail  patch/px")
    worst = 0.0
    for L, row in zip(layers, plan["rows"]):
        p, n, cyc = L.p, row[3], row[4]
        fo, iw_, pt = need(p)
        av_o, av_i = cyc / p.Hout, cyc / p.Hin
        uf, ui = fo / av_o, iw_ / av_i
        worst = max(worst, uf, ui)
        geo = f"{p.k}x{p.k} s{p.stride} W{p.Win:<2} cin{p.cin:<3} {'i8' if p.inb > 1 else 'b '}"
        print(f"{p.name:<6} {geo:<17}{n:3d} {cyc:7.0f} | {fo:6d} / {av_o:7.1f}  {uf:5.2f} | {iw_:6d} / {av_i:7.1f}  {ui:5.2f} | {cyc / (p.Hout * p.Wout):7.1f}  {pt / p.Wout:6.1f}")
    print(f"worst utilisation {worst:.2f} ({'OK: no stall at the rdpipe rate' if worst < 1 else 'OVER 1: the window limits the rate'})")
    return 0 if worst < 1 else 1


if __name__ == "__main__":
    sys.exit(main())
