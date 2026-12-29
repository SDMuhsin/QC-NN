#!/usr/bin/env python3
"""Vectors of the binary layer-engine bench (hw/rd/tb/tb_bin.sv, run_bin.sh): the program image and the stream words of one binary conv pass on eng_bin.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/export_bin.py RUN/best.pt OUTDIR --layer b2.c2 [--npe N] [--images 8 | --images-idx i,j,...] [--split test|val]
        [--fault lane_row] [--nl N]

Layer = any binary conv pass (b0 - b5, b7: c1, c2, sc) or b6.hm (eng_hm: head stage, no PE); PE count = rdpipe's at T 3,628 unless --npe.  Every golden number comes from the compile path (dataflow.do_pass on the
real images, all earlier passes run; PE codes from export_lpe.code_rows, window input words from export_win.slice_words), nothing is re-derived.  Files in OUTDIR:
  pg.mem      program image (eng_pg): ENGCFG {period, nch}, per PE PECFG + CODE rows + SEG offsets, LANEP / LANET per PE and (group of the PE, slot), END
  in.mem      the layer's input stream (32 b window slices), all images back to back
  rs<p>.mem   residual groups of PE p (c2: the S buffer before the pass: sc sum r or the previous block's y; 8 x 17 b per word), pixel raster order, the PE's groups ascending
  or<p>.mem   expected group stream of PE p (sc: r, c2: y saturated; 8 x 17 b)
  outb.mem    expected `ob` words (c1, c2 with a threshold: the 32-channel binary slices of the next layer's window input)
  cnt.txt     per PE "n_rs n_or" words;  meta.txt "images npix n_in n_ob n_pg";  idx.txt split index of every image
  gen.txt     the generics of eng_bin for this layer (`-G` options of run_bin.sh): PE count, window geometry, lanes per PE NL, FIFO depths, lane modes
Lane rows: c2 / sc (rq_lane) = the program's fused-lane parameters (m, sel, h, sign); c1 (compare only: eng_tl) = threshold rows {inv, thr} (compile/binthr.py, proved exact).
--fault lane_row: the lane parameter row of channel cout / 2 is that of the next channel (the expected words stay golden); --fault thr_off (c1): every threshold one too high.
"""
import argparse
import os
import sys

import numpy as np
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))

import export_eng as EE  # noqa: E402
import export_lpe as E  # noqa: E402
import export_win as W  # noqa: E402
from qc18bacc.compile import binrate as B  # noqa: E402
from qc18bacc.compile import binthr as TH  # noqa: E402
from qc18bacc.compile import dataflow as D  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402

ACC_W, RWB, AW, PAW = 11, 17, 10, 6          # eng_bin: raw sum width, group word channel width, PE row counter width (DEPTH 512), segment index width
OMODE = {"bc1": 0, "bsc": 1, "bc2": 0}


def lane_rows(p):
    """per channel (sgn bit, bias, m, sel, h, t) of the rq_lane row of the bsc / bc2 pass p (see the module header); bc1: threshold rows, thr_words."""
    n = p.cout
    neg = (torch.as_tensor(p.sgn) < 0).long().tolist()
    m, sel, h = (torch.as_tensor(p.p[k]).long().expand(n).tolist() for k in ("m", "sel", "h"))
    T = torch.as_tensor(p.p["T"]).long().tolist() if p.p.get("T") is not None else [0] * n
    rows = [(neg[c], 0, m[c], sel[c], h[c], T[c]) for c in range(n)]
    assert all(r[2] < 1 << 28 and 0 <= r[3] < 16 and -2 ** 15 <= r[4] < 2 ** 15 and -2 ** 15 <= r[5] < 2 ** 15 for r in rows), "lane row outside the rq_lane fields"
    return rows


def rmode(p):
    if p.kind != "bc2":
        return 0
    if p.p["res"] == "r":
        return 1
    assert "idm_j" in p.p, "identity residual of the p2 golden expected"
    return 2 if p.p["idm_j"] == 0 else 3


def thr_words(p, fault):
    """per group of 8 channels the threshold row of eng_tl: 8 x {inv, thr (ACC_W + 1 b)} (binthr.rows); fault thr_off: every threshold one too high."""
    thr, inv = TH.rows(p)
    if fault == "thr_off":
        thr = thr + 1
    return [sum(((int(thr[8 * g + j]) & ((1 << TH.THR_W) - 1)) | int(inv[8 * g + j]) << TH.THR_W) << ((TH.THR_W + 1) * j) for j in range(8)) for g in range(p.cout // 8)]


def program_image(p, W8, blk, period, nl, lanes, fault):
    nch, cout = p.nchunk, p.cout
    pe, nneg = E.code_rows(W8)
    ns = -(-8 // nl) if nl else 1
    sb = max(1, (ns - 1).bit_length())
    tw = thr_words(p, fault) if p.kind == "bc1" else None
    out = EE.rec(EE.T_ENGCFG, 0, 0, nch | (period << 10), 21)
    info = []
    for pi, (r0, r1) in enumerate(blk):
        segs = E.segments(r0, r1, nch)
        outs = [s_ for s_ in segs if not s_[3]]
        g0, nout = (outs[0][0], len(outs)) if outs else (0, 0)
        assert all(s_[0] == g0 + i for i, s_ in enumerate(outs)), "PE output groups are not consecutive"
        pecfg = (r1 - r0) | ((r0 % nch) << AW) | (((1 << AW) - 1) << (AW + 5)) | (g0 << (2 * AW + 5)) | (nout << (2 * AW + 11))
        out += EE.rec(EE.T_PECFG, pi, 0, pecfg, 2 * AW + 17)
        for j in range(r1 - r0):
            u = r0 + j
            code = sum(int(pe[u // nch, u % nch, b]) << (10 * b) for b in range(P.KB))
            out += EE.rec(EE.T_CODE, pi, j, code, 10 * P.KB)
        for si, (g, c0, c1, lead) in enumerate(segs):
            out += EE.rec(EE.T_SEG, pi, si, 0 if lead else (-int(nneg[g].sum())) & ((1 << ACC_W) - 1), 32)
        for kk in range(nout if p.kind == "bc1" else 0):
            out += EE.rec(EE.T_LANET, pi, kk, tw[g0 + kk], 8 * (TH.THR_W + 1))
        for kk in range(nout if p.kind != "bc1" else 0):
            for s in range(ns):
                lp = tp = 0
                for l in range(nl):
                    j = s * nl + l
                    if j >= 8:
                        continue
                    sg, bias, m, sel, h, t = lanes[8 * (g0 + kk) + j]
                    lp |= (sg << 44 | (bias & 0xFFFF) << 28 | m) << (45 * l)
                    tp |= (sel << 32 | (h & 0xFFFF) << 16 | (t & 0xFFFF)) << (36 * l)
                out += EE.rec(EE.T_LANEP, pi, (kk << sb) | s, lp, 45 * nl) + EE.rec(EE.T_LANET, pi, (kk << sb) | s, tp, 36 * nl)
        info.append((g0, nout))
    return out + EE.rec(EE.T_END, 0, 0), info


def gen_words(v):
    return EE.group_words(v, RWB)


def pe_words(v, info, rw=RWB):
    """per PE (info: (g0, nout) of every PE) the group words of the map v [N, L, C] the PE owns: pixel raster order, the PE's groups ascending."""
    words = EE.group_words(v, rw)
    ng, npx = v.shape[2] // 8, v.shape[0] * v.shape[1]
    return [[words[i * ng + g0 + k] for i in range(npx) for k in range(nout)] for g0, nout in info]


def kinds(p):
    """(has_res, has_y, has_b) of the binary pass p: residual input (c2), integer output stream (sc, c2), binary output map (c1, c2 with a threshold)."""
    return p.kind == "bc2", p.kind in ("bsc", "bc2"), p.kind == "bc1" or (p.kind == "bc2" and p.p["T"] is not None)


def engine(p, W8, npe=None, nl=None, fault=None):
    """eng_bin of the binary pass p: (generics, program image, per-PE (g0, nout), binrate plan); PE count = rdpipe's at T 3,628 unless npe, lanes per PE = the plan's unless nl."""
    _, n, blk = E.layer_split(p, npe)
    pl = B.plan_of(p, n, nl)
    lanes = None if p.kind == "bc1" else lane_rows(p)
    if fault == "lane_row":
        c = p.cout // 2
        lanes[c] = lanes[c + 1]
    img, info = program_image(p, W8, blk, pl.period, pl.nl, lanes, fault)
    assert max(i[1] for i in info) == pl.nout
    has_res, has_y, has_b = kinds(p)
    gens = dict(NPE=n, K=p.k, S=p.stride, W=p.Win, H=p.Hin, NB=p.cin // 32, COUT=p.cout, NL=max(pl.nl, 1), DH=pl.dh, DG=pl.dg, NOB=pl.nob, PXT=pl.nob.bit_length() - 1,
                GWK=pl.gwk, HAS_RES=int(has_res), HAS_Y=int(has_y), HAS_B=int(has_b), OMODE=OMODE[p.kind], RMODE=rmode(p))
    return gens, img, info, pl


def ob_words(p, bf):
    """golden `ob` words of the binary pass p after it ran on the buffers bf (None: the pass has no binary output map)."""
    return EE.plane_words(bf.read("B2" if p.kind == "bc1" else "B1", p.Hout * p.Wout, p.cout)[:, None]) if kinds(p)[2] else None


def run_to(prog, p, x, dev):
    """(buffers after every pass before p ran on the images x, PEWeights of every pass)."""
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    bf = D.Bufs(len(x), dev)
    D.load_image(prog, bf, x, dev)
    for q in prog.passes:
        if q is p:
            break
        D.do_pass(prog, q, bf, Ws, dev, {})
    return bf, Ws


def image_idx(a, val):
    idx = [int(v) for v in a.images_idx.split(",")] if a.images_idx else list(range(a.images))
    assert all(0 <= i < len(val[0]) for i in idx), f"--images-idx outside the {len(val[0])} images of the split"
    return idx


@torch.no_grad()
def export(a, prog, val, dev):
    p = next(q for q in prog.passes if q.name == a.layer)
    assert p.k and p.inb == 1 and p.kind in OMODE, "binary conv pass expected"
    idx = image_idx(a, val)
    N, L, Li = len(idx), p.Hout * p.Wout, p.Hin * p.Win
    bf, Ws = run_to(prog, p, val[0][idx], dev)
    planes = D.nchw(bf.read(p.src, Li, p.cin), p.Hin, p.Win).to(torch.uint8)[:, None].cpu().numpy()
    res = bf.read("S", L, p.cout).clone() if p.kind == "bc2" else None
    D.do_pass(prog, p, bf, Ws, dev, {})
    gens, img, info, pl = engine(p, Ws[p.name], a.npe, a.nl, a.fault)
    _, has_y, _ = kinds(p)
    w = lambda name, lines: open(os.path.join(a.out, name), "w").write("\n".join(lines) + "\n")
    os.makedirs(a.out, exist_ok=True)
    inw = W.slice_words(planes)
    w("in.mem", inw)
    cnt = []
    ow = pe_words(bf.read("S", L, p.cout), info) if has_y else [[] for _ in info]
    rw = pe_words(res, info) if res is not None else [[] for _ in info]
    for pi in range(len(info)):
        w(f"or{pi}.mem", ow[pi] or ["0"])
        w(f"rs{pi}.mem", rw[pi] or ["0"])
        cnt.append(f"{len(rw[pi])} {len(ow[pi])}")
    ob = ob_words(p, bf)
    n_ob = len(ob) if ob else 0
    if ob:
        w("outb.mem", ob)
    w("cnt.txt", cnt)
    w("pg.mem", [format(v, "08x") for v in img])
    w("meta.txt", [f"{N} {L} {len(inw)} {n_ob} {len(img)}"])
    w("idx.txt", [str(i) for i in idx])
    w("gen.txt", [" ".join(f"-G{k}={v}" for k, v in gens.items())])
    w("top.txt", ["tb_bin"])
    print(f"BIN_EXPORT {p.name}: kind {p.kind} npe {gens['NPE']} rows/PE {pl.period} nl {pl.nl} dh {pl.dh} dg {pl.dg} nob {pl.nob} groups/PE <= {pl.nout} images {N} "
          f"pixels/image {L} words in {len(inw)} ob {n_ob} program beats {len(img)}{' fault ' + a.fault if a.fault else ''}")
    return 0


def hm_engine(p, nl=None):
    """eng_hm of the head stage b6.hm: (generics, program image); lanes = the fewest meeting T 3,628 unless nl."""
    assert p.kind == "hm" and "f" in p.p, "fused hm pass expected"
    f = p.p["f"]
    m, sel = (torch.as_tensor(f[k]).long().expand(p.cin).tolist() for k in ("m", "sel"))
    assert all(v < 1 << 28 for v in m) and not torch.as_tensor(f["bias"]).any(), "hm lane row outside the rq_lane fields"
    ng, nl = p.cin // 8, nl or B.hm_lanes(p, E.T_TARGET)
    ns = -(-8 // nl)
    sb = max(1, (ns - 1).bit_length())
    img = []
    for g in range(ng):
        for s in range(ns):
            lp = tp = 0
            for l in range(nl):
                j = s * nl + l
                if j < 8:
                    lp |= m[8 * g + j] << (45 * l)
                    tp |= sel[8 * g + j] << (32 + 36 * l)
            img += EE.rec(EE.T_LANEP, 0, (g << sb) | s, lp, 45 * nl) + EE.rec(EE.T_LANET, 0, (g << sb) | s, tp, 36 * nl)
    img += EE.rec(EE.T_END, 0, 0)
    return dict(NG=ng, NL=nl, DH=B.DH_MAX), img


def hm_ob_words(p, bf):
    """golden `ob` words of b6.hm after it ran on bf: the 8 bit planes of HQ as plane-pair words."""
    L = p.Hout * p.Wout
    return EE.plane_words(torch.stack([bf.read("HQ", L, p.cout, plane=b) for b in range(8)], 1))


@torch.no_grad()
def export_hm(a, prog, val, dev):
    """b6.hm (eng_hm, tb_hm): the group stream of b5.c2 (S buffer) in, the 8 bit planes of the int8 map HQ out as plane-pair words (the input of b6.c1 / b6.sc)."""
    p = next(q for q in prog.passes if q.name == a.layer)
    idx = image_idx(a, val)
    N, L = len(idx), p.Hout * p.Wout
    bf, Ws = run_to(prog, p, val[0][idx], dev)
    s_in = bf.read("S", L, p.cin).clone()
    D.do_pass(prog, p, bf, Ws, dev, {})
    gens, img = hm_engine(p, a.nl)
    ob = hm_ob_words(p, bf)
    inw = gen_words(s_in)
    os.makedirs(a.out, exist_ok=True)
    w = lambda name, lines: open(os.path.join(a.out, name), "w").write("\n".join(lines) + "\n")
    w("in.mem", inw)
    w("outb.mem", ob)
    w("pg.mem", [format(v, "08x") for v in img])
    w("meta.txt", [f"{N} {L} {len(inw)} {len(ob)} {len(img)}"])
    w("idx.txt", [str(i) for i in idx])
    w("gen.txt", [" ".join(f"-G{k}={v}" for k, v in gens.items())])
    w("top.txt", ["tb_hm"])
    print(f"BIN_EXPORT {p.name}: kind hm nl {gens['NL']} images {N} pixels/image {L} groups/pixel {gens['NG']} words in {len(inw)} ob {len(ob)} program beats {len(img)}")
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out")
    ap.add_argument("--layer", required=True)
    ap.add_argument("--npe", type=int, help="PE count (default: rdpipe's at T 3,628)")
    ap.add_argument("--nl", type=int, help="lanes per PE (default: the fewest that keep the input FIFO within %d entries)" % B.DH_MAX)
    ap.add_argument("--images", type=int, default=8, help="the first N images of the split (default 8)")
    ap.add_argument("--images-idx", help="comma-separated split indices of the images, in this order")
    P.add_split_arg(ap, "test")
    ap.add_argument("--fault", choices=("lane_row", "thr_off"))
    a = ap.parse_args()
    prog, _, val = P.build_program(a.ckpt, split=a.split)
    return (export_hm if a.layer.endswith(".hm") else export)(a, prog, val, "cuda")


if __name__ == "__main__":
    sys.exit(main())
