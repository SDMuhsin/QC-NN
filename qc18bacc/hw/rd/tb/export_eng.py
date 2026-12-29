#!/usr/bin/env python3
"""Vectors of the layer-engine bench (hw/rd/tb/tb_eng.sv, run_eng.sh): the program image and the stream words of one block-6 layer engine (eng_i8).

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/export_eng.py RUN/best.pt OUTDIR --layer b6.c2 --npe 27 [--fault lane_row]
        [--images N | --images-idx i,j,... | --worst N --rate-cache FILE] [--split test|val]

Layer = b6.c1 (KIND 0), b6.sc (KIND 1) or b6.c2 (KIND 2).  Every golden number comes from the compile path (dataflow.do_pass on the real images of the
split, the test split by default = the set rdpipe sizes on; all earlier passes run; PE codes from export_lpe.code_rows, window input words from
export_win.slice_words), nothing is re-derived.  Image selection: --images N = the first N images of the split in file order (default 8),
--images-idx = those split indices in the given order, --worst N = the N images the cycle model (i8rate.Rate.worst_images) ranks slowest for this layer
at --npe PEs, slowest first (the plane counts come from --rate-cache FILE, measured over the whole split and written when the file is missing).  Files in OUTDIR:
  pg.mem     program image, one 32-b beat per line (eng_pg): ENGCFG, PECFG + CODE + NNEG per PE, LANEP / LANET per (group, slot), END
  in.mem     the layer's input stream (window former words, 64 b), all images back to back
  rs.mem     residual stream (KIND 2: the b6.sc output r, one word per group: 8 x 19 b, pixel raster order, groups ascending)
  outb.mem   expected `ob` words (KIND 0: plane-pair words = the input stream of b6.c2; KIND 2: 32-b binary slices = the input stream of b7.c1)
  outr.mem   expected `or` words (KIND 1: r groups; KIND 2: the saturated stream y, 19 b sign-extended, groups of 8)
  meta.txt   "images npix_per_image n_in n_rs n_ob n_or n_pg" (n_pg = program beats)
  idx.txt    split index of every exported image, one per line
--fault lane_row corrupts one lane parameter row (m0 bit 20 of channel 100) in the program image only; the expected words stay golden.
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
import export_win as W  # noqa: E402
from qc18bacc.compile import dataflow as D  # noqa: E402
from qc18bacc.compile import i8rate as I8  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402

KIND = {"wc1": 0, "wsc": 1, "wc2": 2}
NL = {KIND[k]: v for k, v in I8.NL_ENGINE.items()}   # wide lanes per layer (i8rate: smallest NL whose NG ceil(8 / NL) slots fit the cycles per pixel at the rdpipe interval)
RW, AW = P.RW_W, 6
T_CODE, T_NNEG, T_PECFG, T_ENGCFG, T_LANEP, T_LANET, T_SEG, T_END = 0, 1, 2, 3, 4, 5, 6, 15


def beats(v, nbits):
    return [(v >> (32 * i)) & 0xFFFFFFFF for i in range((nbits + 31) // 32)]


def rec(ty, pe, addr, payload=0, nbits=0):
    return [(ty << 28) | (pe << 20) | addr] + beats(payload, nbits)


def group_words(v, rw=RW):
    """[N, L, C] ints -> hex words of the group stream (8 channels x rw b, channel 8 g + i at [rw i +: rw]), pixel raster order, groups ascending."""
    n, L, C = v.shape
    a = (v.reshape(n * L, C // 8, 8).cpu().numpy().astype(np.int64)) & ((1 << rw) - 1)
    return [format(sum(int(a[i, g, j]) << (rw * j) for j in range(8)), "0%dx" % ((8 * rw + 3) // 4)) for i in range(n * L) for g in range(C // 8)]


def plane_words(bits):
    """[N, INB, L, C] 0/1 -> window input words (export_win.slice_words) of the map with Ho x Wo = L."""
    n, nb, L, C = bits.shape
    h = int(round(L ** 0.5))
    return W.slice_words(bits.permute(0, 1, 3, 2).reshape(n, nb, C, h, h).to(torch.uint8).cpu().numpy())


def read_r(bf, sc, L):
    """the b6.sc output r [N, L, C] from the stream buffer S (two entries per value unless the pass stores it in one: dataflow wc2)."""
    r = bf.read("S", L, sc.cout)
    return r if sc.p.get("r1") else r + (bf.read("S", L, sc.cout, off=L * sc.cout) << 16)


def program_image(p, W8, blk, nl, kind, fault):
    nch, cout = p.nchunk, p.cout
    pe, nneg = E.code_rows(W8)
    ns = (8 + nl - 1) // nl
    sb = max(1, (ns - 1).bit_length())
    out = rec(T_ENGCFG, 0, 0, nch, 5)
    for pi, (r0, r1) in enumerate(blk):
        segs = E.segments(r0, r1, nch)
        mrow, j0 = (1 << AW) - 1, 0
        for g, c0, c1, lead in segs:
            if c1 != nch - 1 and not lead:
                mrow = j0
            j0 += c1 - c0 + 1
        nout = sum(1 for s in segs if not s[3])
        out += rec(T_PECFG, pi, 0, (r1 - r0) | ((r0 % nch) << 6) | (mrow << 11) | ((r0 // nch) << 17) | (nout << 23), 29)
        for j in range(r1 - r0):
            u = r0 + j
            code = sum(int(pe[u // nch, u % nch, b]) << (10 * b) for b in range(P.KB))
            out += rec(T_CODE, pi, j, code, 10 * P.KB) + rec(T_NNEG, pi, j, int(nneg[u // nch, u % nch]), 7)
    bias, m0, sh = (torch.as_tensor(p.p[k]).long().cpu() for k in ("bias", "m0", "sh"))
    sgn = torch.as_tensor(p.sgn).long().cpu()
    T = torch.as_tensor(p.p["T"]).long().cpu() if kind == 2 else None
    for g in range(cout // 8):
        for s in range(ns):
            lp = tp = 0
            for l in range(nl):
                j = s * nl + l
                if j >= 8:
                    continue
                c = 8 * g + j
                m = int(m0[c]) ^ ((1 << 20) if fault == "lane_row" and c == 100 else 0)
                lp |= ((int(sgn[c] < 0) << 57) | ((int(bias[c]) & 0xFFFFF) << 37) | (m << 6) | (int(sh[c]) - 1)) << (58 * l)
                if kind == 2:
                    tp |= (int(T[c]) & 0x1FFFFF) << (21 * l)
            out += rec(T_LANEP, 0, (g << sb) | s, lp, 58 * nl)
            if kind == 2:
                out += rec(T_LANET, 0, (g << sb) | s, tp, 21 * nl)
    return out + rec(T_END, 0, 0)


def select_images(a, prog, p, val):
    """split indices of the exported images (see the module header): --images-idx, --worst, else the first --images."""
    if a.images_idx:
        idx = [int(v) for v in a.images_idx.split(",")]
        assert all(0 <= i < len(val[0]) for i in idx), f"--images-idx outside the {len(val[0])} images of the split"
        return idx
    if a.worst:
        assert a.rate_cache, "--worst needs --rate-cache FILE"
        rate = I8.measure(prog, val, len(val[0]), cache=a.rate_cache)
        return rate.worst_images(p, a.npe, a.worst)
    return list(range(a.images))


def engine(p, W8, npe, fault=None):
    """eng_i8 of the block-6 pass p on npe PEs: (generics, program image)."""
    kind = KIND[p.kind]
    _, n, blk = E.layer_split(p, npe)
    assert min(b - a_ for a_, b in blk) >= p.nchunk or n == 1, "merge rule ROWS >= NCH violated"
    gens = dict(KIND=kind, NPE=n, K=p.k, S=p.stride, W=p.Win, H=p.Hin, NB=p.cin // 32, COUT=p.cout, NL=NL[kind], DH=I8.GROUP_DEPTH[p.kind])
    return gens, program_image(p, W8, blk, NL[kind], kind, fault)


def out_words(p, bf):
    """golden (ob, or) words of the block-6 pass p after it ran on the buffers bf ([] where the engine has no such stream)."""
    kind, L = KIND[p.kind], p.Hout * p.Wout
    ob = orr = []
    if kind == 0:
        ob = plane_words(torch.stack([bf.read("Z", L, p.cout, plane=b) for b in range(8)], 1))
    if kind == 1:
        orr = group_words(read_r(bf, p, L))
    if kind == 2:
        ob = plane_words(bf.read("B1", L, p.cout)[:, None])
        orr = group_words(bf.read("S", L, p.cout))
    return ob, orr


@torch.no_grad()
def export(a, prog, val, dev):
    p = next(q for q in prog.passes if q.name == a.layer)
    kind = KIND[p.kind]
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    idx = select_images(a, prog, p, val)
    x = val[0][idx]
    N, L, Li = len(x), p.Hout * p.Wout, p.Hin * p.Win
    bf = D.Bufs(N, dev)
    D.load_image(prog, bf, x, dev)
    for q in prog.passes:
        if q is p:
            break
        D.do_pass(prog, q, bf, Ws, dev, {})
    planes = torch.stack([D.nchw(bf.read(p.src, Li, p.cin, plane=b), p.Hin, p.Win) for b in range(8)], 1).to(torch.uint8).cpu().numpy()
    res = None
    if kind == 2:
        sc = next(q for q in prog.passes if q.block == p.block and q.kind == "wsc")
        res = read_r(bf, sc, L)
    D.do_pass(prog, p, bf, Ws, dev, {})
    w = lambda name, lines: open(os.path.join(a.out, name), "w").write("\n".join(lines) + "\n")
    os.makedirs(a.out, exist_ok=True)
    inw = W.slice_words(planes)
    w("in.mem", inw)
    n_rs = n_ob = n_or = 0
    if kind == 2:
        rs = group_words(res)
        w("rs.mem", rs)
        n_rs = len(rs)
    ob, orr = out_words(p, bf)
    if ob:
        w("outb.mem", ob)
        n_ob = len(ob)
    if orr:
        w("outr.mem", orr)
        n_or = len(orr)
    gens, img = engine(p, Ws[p.name], a.npe, a.fault)
    n = gens["NPE"]
    w("pg.mem", [format(v, "08x") for v in img])
    w("meta.txt", [f"{N} {L} {len(inw)} {n_rs} {n_ob} {n_or} {len(img)}"])
    w("idx.txt", [str(i) for i in idx])
    print(f"ENG_EXPORT {p.name}: kind {kind} npe {n} nl {NL[kind]} images {N} pixels/image {L} words in {len(inw)} rs {n_rs} ob {n_ob} or {n_or} "
          f"program beats {len(img)}{' fault ' + a.fault if a.fault else ''}")
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out")
    ap.add_argument("--layer", required=True, choices=("b6.c1", "b6.sc", "b6.c2"))
    ap.add_argument("--npe", type=int, required=True)
    ap.add_argument("--images", type=int, default=8, help="the first N images of the split (default 8)")
    ap.add_argument("--images-idx", help="comma-separated split indices of the images, in this order")
    ap.add_argument("--worst", type=int, help="the N images the cycle model ranks slowest for this layer at --npe PEs (needs --rate-cache)")
    ap.add_argument("--rate-cache", help="file of the plane counts of the whole split (i8rate.measure cache; written when missing)")
    P.add_split_arg(ap, "test")
    ap.add_argument("--fault", choices=("lane_row",))
    a = ap.parse_args()
    prog, _, val = P.build_program(a.ckpt, split=a.split)
    return export(a, prog, val, "cuda")


if __name__ == "__main__":
    sys.exit(main())
