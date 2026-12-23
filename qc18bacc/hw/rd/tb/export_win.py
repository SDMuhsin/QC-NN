#!/usr/bin/env python3
"""Vectors of the window-former benches (hw/rd/tb/run_win.sh): the PE vectors of export_lpe.py / export_lpe_i8.py (golden = dataflow.pe_array
and dataflow.patches, act.mem = the 288-b patch of every (pixel, chunk[, plane])) plus the input slice stream of the pass.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/export_win.py RUN/best.pt OUTDIR --layer b0.c1 [--images 2] [--npe N] [--mode real|rand]

Layer = any binary conv pass (3 x 3 stride 1 / 2, 1x1 stride 2) or int8 pass of block 6 (--mode real: the real planes of the pass, rand: random
int8 maps over the full range incl. the sign plane).  Extra files in OUTDIR:
  in.mem    one word per line (win_lb contract): image, row y, pixel x, chunk c (32 channels), plane b innermost; a word = IW slices of 32 b (IW 1
            binary, 2 int8: planes 2 j in the low half, 2 j + 1 in the high half); bit ch of a slice = bit b of channel 32 c + ch of pixel (y, x)
  geo.txt   "K S W H NB INB NPE" of the engine (win generics)
"""
import argparse
import os
import sys
import types

import numpy as np
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))

import export_lpe as E  # noqa: E402
import export_lpe_i8 as E8  # noqa: E402
from qc18bacc.compile import dataflow as D  # noqa: E402
from qc18bacc.compile import i8rate as I8  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402


@torch.no_grad()
def input_planes(prog, p, x, dev, mode, seed):
    """the bit planes [N, INB, cin, H, W] (uint8) of the input map of pass p on the images x (all earlier passes run)."""
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    if p.inb == 1:
        bf = D.Bufs(len(x), dev)
        D.load_image(prog, bf, x, dev)
        for q in prog.passes:
            if q is p:
                break
            D.do_pass(prog, q, bf, Ws, dev, {})
        planes = [(D.nchw(bf.read(p.src, p.Hin * p.Win, p.cin), p.Hin, p.Win).float(), False)]
    elif mode == "real":
        planes = I8.real_planes(prog, p, x, dev, Ws)
    else:
        planes = E8.planes_of(E8.rand_maps(p, len(x), seed, dev))
    return torch.stack([m.round().to(torch.uint8) for m, _ in planes], 1).cpu().numpy()


def slice_words(pl):
    """[N, INB, cin, H, W] bits -> hex words (IW slices of 32 b) in the stream order (image, y, x, chunk, plane pair)."""
    n, inb, cin, h, w = pl.shape
    t = pl.reshape(n, inb, cin // 32, 32, h, w).transpose(0, 4, 5, 2, 1, 3)       # [N, H, W, NB, INB, 32]
    packed = np.packbits(t.reshape(-1, 32), axis=-1, bitorder="little")           # [slices, 4]
    iw = 2 if inb > 1 else 1                                                       # slices per word (win_lb IW): plane pair (2 j, 2 j + 1), lower plane in the low half
    return [bytes(b for r in packed[i:i + iw][::-1] for b in r[::-1]).hex() for i in range(0, len(packed), iw)]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out")
    ap.add_argument("--layer", required=True)
    ap.add_argument("--images", type=int, default=2)
    ap.add_argument("--npe", type=int, required=True)
    ap.add_argument("--mode", default="real", choices=("real", "rand"))
    ap.add_argument("--seed", type=int, default=0)
    a = ap.parse_args()
    prog, _, val = P.build_program(a.ckpt)
    p = next(q for q in prog.passes if q.name == a.layer)
    dev = "cuda"
    pe = types.SimpleNamespace(ckpt=a.ckpt, out=a.out, layer=a.layer, images=a.images, npe=a.npe, fault=None, mode=a.mode, seed=a.seed)
    (E8 if p.inb == 8 else E).export(pe, prog, val, dev)
    pl = input_planes(prog, p, val[0][:a.images], dev, a.mode, a.seed)
    words = slice_words(pl)
    open(os.path.join(a.out, "in.mem"), "w").write("\n".join(words) + "\n")
    open(os.path.join(a.out, "geo.txt"), "w").write(f"{p.k} {p.stride} {p.Win} {p.Hin} {p.cin // 32} {p.inb} {a.npe}\n")
    print(f"WIN_EXPORT {p.name}: K {p.k} S {p.stride} W {p.Win} H {p.Hin} NB {p.cin // 32} INB {p.inb} NPE {a.npe} slices {len(words)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
