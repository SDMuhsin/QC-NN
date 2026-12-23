#!/usr/bin/env python3
"""Vectors of the lpe_i8 bench (hw/rd/tb/tb_lpe_i8.sv): one int8 (bit-plane) conv pass of block 6 split over n leaf PEs.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/export_lpe_i8.py RUN/best.pt OUTDIR --layer b6.c2 [--mode real|rand|worst|skew]
        [--images 8] [--npe N] [--seed 0]
    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/export_lpe_i8.py RUN/best.pt --table

Everything is imported from the compile path and from export_lpe.py (work split, segments, 8-b code -> 10-b PE code decode, N_neg), nothing is
copied.  Layer = int8 conv pass (b6.c1, b6.sc, b6.c2); the golden raw sum M x of every output is dataflow.pe_array (plane-major, sign plane
negative, zero-plane skip, 20-b wrap check).  Modes (the bit planes of the input map of the pass):
  real   the real planes of val[:images] (all earlier passes run by dataflow.do_pass); block 6 inputs are relu-clamped [0, 127]: plane 7 = 0
  rand   random int8 maps over the full range [-128, 127] (alternating dense / small-signed / sparse non-negative images): every plane incl. the
         sign plane is used, planes of whole chunks are empty in the sparse images
  skew   dense full-range int8 maps with channels 0..31 zero: chunk 0 costs 1 cycle, every other chunk 8 (directed carry-wait race, see run_lpe_i8.sh)
  worst  witness maps for the largest positive and negative sums over the nonnegative range [0, 127] and over all int8 (the output pixel
         (1, 1) of the channel with the largest weight sums gets the extreme patch, all other cells plane-0 noise (value 1) so that every pixel is distinct): the bound is attained
Files in OUTDIR (all hex words):
  cfg.mem     npix, NCH, then per PE: ROWS, c0 = r0 mod NCH, segments, expected outputs, mrow (first row of the lead-out segment, 2^AW - 1 = none)
  code<p>.mem code rows of PE p; nneg<p>.mem N_neg of every code row; act.mem the 288-b patch of (pixel, chunk, plane) at ((pix NCH + chunk) 8 + plane)
  exp<p>.mem  {seg, 8 raw sums (ACC_W b each)} per pixel and non-lead segment; pixel = image * L + position
The bench (and the engine) derive the plane masks from act.mem (plane patch != 0).
"""
import argparse
import os
import sys

import numpy as np
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))

import export_lpe as E  # noqa: E402
from qc18bacc.compile import dataflow as D  # noqa: E402
from qc18bacc.compile import i8rate as I8  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402

ACC_W, AW, PAW, KB = 19, 6, 6, P.KB          # lpe_i8 defaults: signed sum width, row counter width, segment index width


def bounds(W):
    """exact worst-case |sum| per output over the codes: nonnegative inputs [0, 127] and all int8 inputs [-128, 127]."""
    pos, neg = W.pos.sum((0, 1)).long(), W.neg.sum((0, 1)).long()
    return 127 * torch.maximum(pos, neg), torch.maximum(127 * pos + 128 * neg, 128 * pos + 127 * neg)


NOISE_DEN = 4           # worst mode: one cell in NOISE_DEN carries plane-0 noise (value 1: distinct pixels, one plane per row)
RATE_IMAGES = 96        # images the default PE count (rdpipe n at T 3628) is measured on


def table(prog, val, dev):
    rate = I8.measure(prog, val, RATE_IMAGES, dev)
    print("pass   cout nch units  n  rows cuts  max |sum| [0,127]  max |sum| int8  signed bits (nonneg / int8)  max N_neg row")
    for p in I8.i8_passes(prog):
        W = D.PEWeights(p, dev)
        b01, b8 = (int(t.max()) for t in bounds(W))
        U, n, blk = E.layer_split(p, rate=rate)
        print(f"{p.name:7s}{p.cout:4d}{p.nchunk:4d}{U:6d}{n:4d}{max(b - a for a, b in blk):5d}{sum(1 for a, _ in blk[1:] if a % p.nchunk):5d}"
              f"{b01:18d}{b8:16d}{b01.bit_length() + 1:14d} /{b8.bit_length() + 1:3d}{int(W.nneg.max()):16d}")


def planes_of(x):
    """int8 map [N, C, H, W] (long) -> [(bit map float, negative)] of the 8 planes."""
    return [(((x & 0xFF) >> b & 1).float(), b == 7) for b in range(8)]


def rand_maps(p, n, seed, dev, skew=False):
    g = torch.Generator(device="cpu").manual_seed(seed)
    shape = (n, p.cin, p.Hin, p.Win)
    out = []
    for i in range(n):
        kind = 0 if skew else i % 3
        if kind == 0:
            x = torch.randint(-128, 128, shape[1:], generator=g)
        elif kind == 1:
            x = torch.randint(-8, 8, shape[1:], generator=g)
        else:
            x = torch.randint(0, 128, shape[1:], generator=g) * (torch.rand(shape[1:], generator=g) < 0.35)
            x = x >> torch.randint(0, 5, (p.cin, 1, 1), generator=g)
        if skew:
            x[:32] = 0                                                              # chunk 0 empty (1 cycle), every other chunk 8 planes
        out.append(x)
    return torch.stack(out).long().to(dev)


def worst_maps(p, W, dev, seed=0):
    """4 images: the patch of output pixel (1, 1) of the channel with the largest sum (over [0, 127]: images 0, 1 = +, -; over int8: images 2, 3) set to
    the extreme values (value where the coefficient is > 0, value where it is < 0).  Every other cell is plane-0 noise (value 1, density
    1 / NOISE_DEN): the pixels stay distinct (a stale or repeated sum is seen by the data compare) and use only plane 0 (1 cycle per row)."""
    b01, b8 = bounds(W)
    ids = torch.arange(1, p.cin * p.Hin * p.Win + 1, dtype=torch.float32, device=dev).view(1, p.cin, p.Hin, p.Win)
    cell = D.patches(ids, p).long()[0, p.Wout + 1]                                   # [nchunk, 288] map cell id + 1 (0 = padding)
    g = torch.Generator(device="cpu").manual_seed(seed)
    x = (torch.rand(4, p.cin * p.Hin * p.Win, generator=g) < 1.0 / NOISE_DEN).long().to(dev)
    ok = cell > 0
    chs = []
    for i, (b, hi, lo) in enumerate(((b01, 127, 0), (b01, 0, 127), (b8, 127, -128), (b8, -128, 127))):
        ch = int(torch.argmax(b))
        chs.append(ch)
        cf = (W.pos[:, :, ch] - W.neg[:, :, ch]).long()[ok]
        x[i, cell[ok] - 1] = torch.where(cf > 0, hi, torch.where(cf < 0, lo, 0))
    return x.view(4, p.cin, p.Hin, p.Win), chs


@torch.no_grad()
def export(a, prog, val, dev):
    p = next(q for q in I8.i8_passes(prog) if q.name == a.layer)
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    W = Ws[p.name]
    note = ""
    if a.mode == "real":
        planes = I8.real_planes(prog, p, val[0][:a.images], dev, Ws)
    elif a.mode == "skew":
        planes = planes_of(rand_maps(p, a.images, a.seed, dev, skew=True))
    elif a.mode == "rand":
        planes = planes_of(rand_maps(p, a.images, a.seed, dev))
    else:
        x, chs = worst_maps(p, W, dev, a.seed)
        planes = planes_of(x)
        note = f", witness channels {chs}"
    N = planes[0][0].shape[0]
    acc, items = D.pe_array(p, planes, True, W)                                        # raw M x [N, L, cout] (golden)
    nch, L = p.nchunk, p.Hout * p.Wout
    lim = 1 << (ACC_W - 1)
    acc = acc.reshape(-1, p.cout).cpu().numpy()
    assert np.abs(acc).max() < lim, "raw sum outside ACC_W"
    npix = acc.shape[0]
    pe, nneg = E.code_rows(W)                                                          # [G, nchunk, KB] 10-b codes, [G, nchunk]
    U, n, blk = E.layer_split(p, a.npe, None if a.npe else I8.measure(prog, val, RATE_IMAGES, dev))
    assert min(b - a_ for a_, b in blk) >= nch or n == 1, "merge rule ROWS >= NCH violated"
    assert max(b - a_ for a_, b in blk) < (1 << AW) - 1, "ROWS does not fit the row counter"
    os.makedirs(a.out, exist_ok=True)
    w = lambda name, lines: open(os.path.join(a.out, name), "w").write("\n".join(lines) + "\n")
    pw = np.stack([D.patches(m, p).round().long().cpu().numpy().astype(np.uint8) for m, _ in planes], 3)  # [N, L, nchunk, 8, 288]
    words = np.packbits(pw.reshape(npix, nch, 8, 288), axis=-1, bitorder="little")  # [npix, nchunk, 8, 36]
    if a.mode != "real":                                                              # synthetic modes: every pixel's patch words are distinct
        assert len({r.tobytes() for r in words.reshape(npix, -1)}) == npix, "pixels of the vectors repeat (a stale sum would go unseen)"
    w("act.mem", [bytes(r[::-1]).hex() for r in words.reshape(-1, 36)])
    cfg = [npix, nch]
    for pi, (r0, r1) in enumerate(blk):
        segs = E.segments(r0, r1, nch)
        assert len(segs) <= 1 << PAW
        rows = [sum(int(pe[(r0 + j) // nch, (r0 + j) % nch, b]) << (10 * b) for b in range(KB)) for j in range(r1 - r0)]
        nn = [int(nneg[(r0 + j) // nch, (r0 + j) % nch]) for j in range(r1 - r0)]
        exp_, j0, mrow = [[] for _ in range(npix)], 0, (1 << AW) - 1
        for si, (g, c0, c1, lead) in enumerate(segs):
            if c1 != nch - 1 and not lead:                                             # lead-out segment: the group continues in the next PE
                mrow = j0
            j0 += c1 - c0 + 1
            if lead:
                continue
            for pix in range(npix):
                s = sum((int(acc[pix, 8 * g + i]) & (2 ** ACC_W - 1)) << (ACC_W * i) for i in range(8))
                exp_[pix].append((si << (8 * ACC_W)) | s)
        w(f"code{pi}.mem", [E.hexw(r, 10 * KB) for r in rows])
        w(f"nneg{pi}.mem", [E.hexw(v, 8) for v in nn])
        w(f"exp{pi}.mem", [E.hexw(v, PAW + 8 * ACC_W) for pix in exp_ for v in pix])
        cfg += [r1 - r0, r0 % nch, len(segs), sum(len(e) for e in exp_), mrow]
    w("cfg.mem", [f"{v:08x}" for v in cfg])
    b01, b8 = (int(t.max()) for t in bounds(W))
    print(f"EXPORT {p.name}: mode {a.mode} cout {p.cout} nch {nch} units {U} n {n} rows/PE {max(b - a_ for a_, b in blk)} pixels {npix} (images {N}), "
          f"merged groups {sum(1 for r0, _ in blk[1:] if r0 % nch)}, raw sum range [{acc.min()}, {acc.max()}], layer bound [0,127] {b01} int8 {b8}{note}")
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--layer")
    ap.add_argument("--mode", default="real", choices=("real", "rand", "worst", "skew"))
    ap.add_argument("--images", type=int, default=8)
    ap.add_argument("--npe", type=int)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--table", action="store_true")
    a = ap.parse_args()
    prog, _, val = P.build_program(a.ckpt)
    if a.table:
        table(prog, val, "cuda")
        return 0
    assert a.layer and a.out, "--layer and OUTDIR required"
    return export(a, prog, val, "cuda")


if __name__ == "__main__":
    sys.exit(main())
