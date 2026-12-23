#!/usr/bin/env python3
"""Synthetic vectors of the lpe bench (tb_lpe.sv) that drive the raw sums out of the ACC_W = 11 range (wrap test of the binary leaf PE).

    python3 qc18bacc/hw/rd/tb/export_lpe_wrap.py OUTDIR [--npe 7] [--groups 8] [--nch 20] [--pixels 48] [--seed 0]

No network: random PE codes (10-b codes of lpe_sel: k1 t1 k2 t2) with a sign bias per group (even groups mostly +1, odd groups mostly -1), random
activation chunks with a density per pixel (all ones, dense, random, sparse).  A lane sum is  S = sum over the terms of t * a  (the PE computes
popcount - N_neg modulo 2^ACC_W); one lane reaches +-72 NCH, so with NCH = 20 the sums go far beyond +-1023.  Golden: S wrapped to ACC_W bits
two's complement (the merge of partial sums across PEs is a modular sum too), compare bit = (wrapped >= thr) ^ inv with random thr / inv.
Work split, segments, file formats = export_lpe.py (imported); the bench is run_lpe.sh OUTDIR NPE (run_lpe.sh --wrap does both).
Prints the number of raw sums outside [-2^(ACC_W-1), 2^(ACC_W-1) - 1] and the extremes: the test is only meaningful when that count is > 0.
"""
import argparse
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))

import export_lpe as E  # noqa: E402
from qc18bacc.compile import i8rate as I8  # noqa: E402

KB, ACC_W = E.KB, E.ACC_W


def make_codes(rng, groups, nch):
    """[G, nch, KB, 4] = (k1, t1, k2, t2) with a sign bias per group."""
    k = rng.integers(0, 8, (groups, nch, KB, 2))
    pos = np.arange(groups) % 2 == 0
    p_plus = np.where(pos, 0.80, 0.05)[:, None, None, None]
    p_minus = np.where(pos, 0.05, 0.80)[:, None, None, None]
    u = rng.random((groups, nch, KB, 2))
    t = np.where(u < p_plus, 1, np.where(u < p_plus + p_minus, 3, 0))
    return k, t


def lane_sums(k, val, a):
    """[G, 8] true lane sums of one pixel: a [nch, KB * 8] 0/1 activations."""
    G, nch = k.shape[:2]
    S = np.zeros((G, 8), np.int64)
    ab = a.reshape(nch, KB, 8)
    for i in range(8):
        sel = ab[np.arange(nch)[None, :, None, None], np.arange(KB)[None, None, :, None], (i + k) % 8]       # [G, nch, KB, 2]
        S[:, i] = (val * sel).sum((1, 2, 3))
    return S


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--npe", type=int, default=7)
    ap.add_argument("--groups", type=int, default=8)
    ap.add_argument("--nch", type=int, default=20)
    ap.add_argument("--pixels", type=int, default=48)
    ap.add_argument("--seed", type=int, default=0)
    a = ap.parse_args()
    rng = np.random.default_rng(a.seed)
    G, nch = a.groups, a.nch
    units = G * nch
    blk = I8.split(units, a.npe)
    assert min(b - c for c, b in blk) >= nch or a.npe == 1, "merge rule ROWS >= NCH violated"
    k, t = make_codes(rng, G, nch)
    lim = 1 << (ACC_W - 1)
    dens = [1.0, 0.95, 0.7, 0.3]
    acts = np.stack([(rng.random((nch, KB * 8)) < dens[i % 4]).astype(np.uint8) for i in range(a.pixels)])        # [pix, nch, 288]
    val = np.where(t == 1, 1, np.where(t == 3, -1, 0))
    S = np.stack([lane_sums(k, val, acts[i]) for i in range(a.pixels)])                                           # [pix, G, 8]
    wrapped = ((S + lim) % (2 * lim)) - lim
    thr = rng.integers(-lim, lim, (G, 8))
    inv = rng.integers(0, 2, (G, 8))
    bit = ((wrapped >= thr[None]) ^ inv[None].astype(bool))
    nneg = (t == 3).sum((2, 3))                                                                                  # [G, nch] N_neg per code row
    code = np.zeros((G, nch, KB), np.int64)
    code[:] = (k[..., 0] << 7) | (t[..., 0] << 5) | (k[..., 1] << 2) | t[..., 1]            # {k1, t1, k2, t2}, trit 01 = +1, 11 = -1, 00 = 0
    os.makedirs(a.out, exist_ok=True)
    w = lambda name, lines: open(os.path.join(a.out, name), "w").write("\n".join(lines) + "\n")
    w("act.mem", [E.hexw(sum(int(acts[i, c, e]) << e for e in range(8 * KB)), 8 * KB) for i in range(a.pixels) for c in range(nch)])
    cfg = [a.pixels, nch]
    for pi, (r0, r1) in enumerate(blk):
        segs = E.segments(r0, r1, nch)
        assert len(segs) <= E.PDEPTH and r1 - r0 <= E.DEPTH
        rows = [sum(int(code[(r0 + j) // nch, (r0 + j) % nch, b]) << (10 * b) for b in range(KB)) for j in range(r1 - r0)]
        par, exp_ = [], [[] for _ in range(a.pixels)]
        for si, (g, c0, c1, lead) in enumerate(segs):
            if lead:
                par.append(0)
                continue
            word = sum((int(thr[g, i]) & (2 ** ACC_W - 1)) << (ACC_W * i) for i in range(8))
            word |= sum(int(inv[g, i]) << i for i in range(8)) << (8 * ACC_W)
            word |= ((-int(nneg[g].sum())) & (2 ** ACC_W - 1)) << (8 * ACC_W + 8)
            par.append(word)
            for pix in range(a.pixels):
                s = sum((int(wrapped[pix, g, i]) & (2 ** ACC_W - 1)) << (ACC_W * i) for i in range(8))
                b = sum(int(bit[pix, g, i]) << i for i in range(8))
                exp_[pix].append((si << (8 * ACC_W + 8)) | (b << (8 * ACC_W)) | s)
        w(f"code{pi}.mem", [E.hexw(r, 10 * KB) for r in rows])
        w(f"par{pi}.mem", [E.hexw(v, E.PRW) for v in par])
        w(f"exp{pi}.mem", [E.hexw(v, 16 + 8 * ACC_W) for pix in exp_ for v in pix])
        cfg += [r1 - r0, r0 % nch, len(segs), sum(len(e) for e in exp_)]
    w("cfg.mem", [f"{v:08x}" for v in cfg])
    out = int(((S < -lim) | (S >= lim)).sum())
    print(f"EXPORT wrap: groups {G} nch {nch} PEs {a.npe} rows/PE {max(b - c for c, b in blk)} pixels {a.pixels}; raw sums {S.size}, outside "
          f"[{-lim}, {lim - 1}]: {out}; min {S.min()} max {S.max()}; compare bits set {int(bit.sum())} of {bit.size}")
    assert out > 0, "no raw sum leaves the ACC_W range: not a wrap test"


if __name__ == "__main__":
    main()
