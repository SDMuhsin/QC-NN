#!/usr/bin/env python3
"""Vectors of the lpe bench (hw/rd/tb/tb_lpe.sv) from the real network: one binary conv pass of the program split over n leaf PEs.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/export_lpe.py RUN/best.pt OUTDIR --layer b7.c1 [--images 16] [--npe N]
        [--fault nneg|droprow|c0]
    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/export_lpe.py RUN/best.pt --table

The program, the integer golden model (dataflow.pe_array: raw sum M x of every output) and the PE code decode (pe_code) are
imported, nothing is copied.  Layer = binary pass name (b0.c1, b7.c1, b2.sc, ...); activations = the real 1-bit input map of
that pass for val[:images] (all earlier passes run by dataflow.do_pass).  Work split = lpe.sv: unit u = group * NCH + chunk, n
PEs (default rdpipe's n at T = 3628) take consecutive blocks of ceil(U / n) units.  Files in OUTDIR:
  cfg.mem        words: npix, NCH, then per PE: ROWS, c0 = r0 mod NCH, segments, expected outputs
  code<p>.mem    code rows of PE p (KB x 10-b, byte j at [10 j +: 10]); par<p>.mem segment words {ofs, inv[7:0], thr[7:0]} (lpe_pmem)
  act.mem        288-b activation chunk per (pixel, chunk), pixel = image * L + position; exp<p>.mem {seg[7:0], bit[7:0], 8 raw sums}
Golden outputs: raw sum = dataflow.pe_array acc, bit = (sgn * acc >= T) (T of the compare passes, 0 for the others: the bit
of a fused-lane pass is then only checked against that definition).  --fault seeds a defect into the DUT's program only
(expected words stay golden): nneg = N_neg offset of one segment + 1, droprow = the densest code row of PE 0 zeroed,
c0 = wrong chunk offset of PE 1.  --table: for every conv pass the PE split and whether the merge rule (ROWS >= NCH) holds.
"""
import argparse
import os
import sys

import numpy as np
import torch

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "..")))

from qc18bacc.compile import dataflow as D  # noqa: E402
from qc18bacc.compile import pe_code  # noqa: E402
from qc18bacc.compile import i8rate as I8  # noqa: E402
from qc18bacc.compile.i8rate import split  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402
from qc18bacc.compile import rdpipe as RP  # noqa: E402

DEPTH, PDEPTH = 512, 64                           # lpe: code rows (BRAM), segments per pixel run (the segment index is log2(PDEPTH) b and wraps silently)
KB, ACC_W, T_TARGET, OVH = P.KB, 11, 3628, 2.0     # rdpipe: the interval target and row overhead the PE counts come from
PRW = 9 * ACC_W + 8


def segments(r0, r1, nch):
    """lpe_seq model: [(group, first chunk, last chunk, lead)] of the rows [r0, r1)."""
    out, j = [], 0
    while r0 + j < r1:
        g, c = divmod(r0 + j, nch)
        k = j
        while r0 + k + 1 < r1 and (r0 + k + 1) % nch != 0:
            k += 1
        out.append((g, c, (r0 + k) % nch, j == 0 and c > 0))
        j = k + 1
    return out


def hexw(v, bits):
    return format(v & ((1 << bits) - 1), "0%dx" % ((bits + 3) // 4))


def code_rows(W):
    """PEWeights -> [G, nchunk, KB] 10-b PE codes and [G, nchunk] N_neg of every code row (checked block by block)."""
    M = (W.pos - W.neg).cpu().numpy().astype(np.int64)                  # [nchunk, 288, cout]  (bit e, channel o)
    nchunk, _, cout = M.shape
    G = cout // 8
    a = M.reshape(nchunk, KB, 8, G, 8)                                   # [c, byte j, bit b, group g, lane i]
    C = a[:, :, :, :, 0].transpose(0, 3, 1, 2)                           # [c, g, j, k] = coefficient of shift k (lane 0)
    for i in range(8):
        for k in range(8):
            assert np.array_equal(a[:, :, (i + k) % 8, :, i].transpose(0, 2, 1), C[..., k]), "block is not a QC block"
    c8 = P.encode(C)                                                     # [c, g, j] 8-b codes (legal states only)
    pe = np.array(pe_code.DEC, np.int64)[c8]
    assert np.array_equal(P.decode(c8), C), "code round trip"
    nneg = (C == -1).sum((2, 3))                                         # [c, g]
    assert np.array_equal(nneg.T, W.nneg.cpu().numpy().reshape(nchunk, G, 8)[:, :, 0].T), "N_neg != PEWeights"
    return pe.transpose(1, 0, 2), nneg.T                                 # [G, nchunk, KB], [G, nchunk]


def layer_split(p, npe=None, rate=None):
    """(units, n, blocks); n = npe or rdpipe's n at T_TARGET (int8 passes: from the measured i8rate.Rate `rate`)."""
    if npe:                                                              # explicit PE count: the split needs no rate model
        units = I8.units_of(p)
        return units, npe, split(units, npe)
    L = RP.Layer(p, rate, RP.SIZE_Q)
    n = L.n_for(T_TARGET, OVH)
    return L.units, n, split(L.units, n)


def table(prog):
    print("pass   cout nch units  n  rows  rule rows>=nch  groups cut per pixel  worst-case |sum|")
    for p in prog.passes:
        if not p.k or p.kind == "stem" or p.inb != 1:
            continue
        U, n, blk = layer_split(p)
        rows = max(b - a for a, b in blk)
        cuts = sum(1 for a, b in blk[1:] if a % p.nchunk)
        print(f"{p.name:7s}{p.cout:4d}{p.nchunk:4d}{U:6d}{n:4d}{rows:5d}   {'ok' if min(b - a for a, b in blk) >= p.nchunk or n == 1 else 'VIOLATED':8s}"
              f" {cuts:4d} {p.acc_bound:18d}")


@torch.no_grad()
def export(a, prog, val, dev):
    p = next(q for q in prog.passes if q.name == a.layer)
    assert p.k and p.inb == 1 and p.kind != "stem", "binary conv pass expected"
    x = val[0][:a.images]
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    bf = D.Bufs(len(x), dev)
    D.load_image(prog, bf, x, dev)
    for q in prog.passes:
        if q is p:
            break
        D.do_pass(prog, q, bf, Ws, dev, {})
    Li = p.Hin * p.Win
    amap = D.nchw(bf.read(p.src, Li, p.cin), p.Hin, p.Win).float()
    acc, _ = D.pe_array(p, [(amap, False)], False, Ws[p.name])           # raw M x [N, L, cout] (golden)
    pt = D.patches(amap, p).round().long().cpu().numpy()                 # [N, L, nchunk, 288]
    acc = acc.reshape(-1, p.cout).cpu().numpy()
    npix, nch = acc.shape[0], p.nchunk
    lim = 1 << (ACC_W - 1)
    assert np.abs(acc).max() < lim - 1 and p.acc_bound < lim - 1, "raw sum outside ACC_W"
    sgn = np.asarray(p.sgn)
    T = p.p["T"].cpu().numpy().astype(np.int64) if p.kind == "bc1" else np.zeros(p.cout, np.int64)
    bit = (acc * sgn >= T)                                               # [npix, cout]
    pe, nneg = code_rows(Ws[p.name])
    U, n, blk = layer_split(p, a.npe)
    assert min(b - a_ for a_, b in blk) >= nch or n == 1, "merge rule ROWS >= NCH violated"
    thr = np.clip(np.where(sgn > 0, T, 1 - T), -lim, lim - 1)
    inv = (sgn < 0)
    os.makedirs(a.out, exist_ok=True)
    w = lambda name, lines: open(os.path.join(a.out, name), "w").write("\n".join(lines) + "\n")
    words = [hexw(sum(int(pt[i, l, c, e]) << e for e in range(8 * KB)), 8 * KB) for i in range(pt.shape[0])
             for l in range(pt.shape[1]) for c in range(nch)]
    w("act.mem", words)
    cfg = [npix, nch]
    nseg_tot = 0
    for pi, (r0, r1) in enumerate(blk):
        segs = segments(r0, r1, nch)
        assert len(segs) <= PDEPTH and r1 - r0 <= DEPTH, f"PE {pi}: {len(segs)} segments (max {PDEPTH}), {r1 - r0} rows (max {DEPTH}) do not fit lpe"
        rows = [sum(int(pe[(r0 + j) // nch, (r0 + j) % nch, b]) << (10 * b) for b in range(KB)) for j in range(r1 - r0)]
        par, exp_ = [], [[] for _ in range(npix)]
        for si, (g, c0, c1, lead) in enumerate(segs):
            if lead:
                par.append(0)
                continue
            ofs = -int(nneg[g].sum())
            word = sum((int(thr[8 * g + i]) & (2 ** ACC_W - 1)) << (ACC_W * i) for i in range(8))
            word |= sum(int(inv[8 * g + i]) << i for i in range(8)) << (8 * ACC_W)
            word |= (ofs & (2 ** ACC_W - 1)) << (8 * ACC_W + 8)
            par.append(word)
            for pix in range(npix):
                s = sum((int(acc[pix, 8 * g + i]) & (2 ** ACC_W - 1)) << (ACC_W * i) for i in range(8))
                b = sum(int(bit[pix, 8 * g + i]) << i for i in range(8))
                exp_[pix].append((si << (8 * ACC_W + 8)) | (b << (8 * ACC_W)) | s)
        c0 = r0 % nch
        if a.fault == "nneg" and pi == len(blk) // 2:
            fi = next(i for i, s in enumerate(segs) if not s[3])
            par[fi] += 1 << (8 * ACC_W + 8)
        if a.fault == "droprow" and pi == 0:
            dens = [sum(1 for b in range(KB) if (r >> (10 * b)) & 0x3ff) for r in rows]
            rows[int(np.argmax(dens))] = 0
        if a.fault == "c0" and pi == 1 and nch > 1:
            c0 = (c0 + 1) % nch
        w(f"code{pi}.mem", [hexw(r, 10 * KB) for r in rows])
        w(f"par{pi}.mem", [hexw(v, PRW) for v in par])
        w(f"exp{pi}.mem", [hexw(v, 16 + 8 * ACC_W) for pix in exp_ for v in pix])
        cfg += [r1 - r0, c0, len(segs), sum(len(e) for e in exp_)]
        nseg_tot += len(segs)
    w("cfg.mem", [f"{v:08x}" for v in cfg])
    cuts = sum(1 for r0, _ in blk[1:] if r0 % nch)
    print(f"EXPORT {p.name}: cout {p.cout} nch {nch} units {U} n {n} rows/PE {max(b - a_ for a_, b in blk)} k {p.k} "
          f"pixels {npix} (images {len(x)}), merged groups {cuts}, raw sum range [{acc.min()}, {acc.max()}], fault {a.fault}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--layer")
    ap.add_argument("--images", type=int, default=4)
    ap.add_argument("--npe", type=int)
    ap.add_argument("--fault", choices=("nneg", "droprow", "c0"))
    ap.add_argument("--table", action="store_true")
    a = ap.parse_args()
    prog, _, val = P.build_program(a.ckpt)
    if a.table:
        table(prog)
        return 0
    assert a.layer and a.out, "--layer and OUTDIR required"
    export(a, prog, val, "cuda")
    return 0


if __name__ == "__main__":
    sys.exit(main())
