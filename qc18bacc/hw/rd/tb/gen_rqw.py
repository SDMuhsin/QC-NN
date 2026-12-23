#!/usr/bin/env python3
"""Stimulus + golden outputs of the wide requant lane rqw_lane (tb_rqw.sv, run_rqw.sh), from the program's own lane function (program.lane_w):

    CUDA_VISIBLE_DEVICES=0 python3 -I qc18bacc/hw/rd/tb/gen_rqw.py RUN/best.pt OUTDIR [--seed 1] [--per-channel 24] [--synth 20000]

real rows: every channel of the three wide passes b6.c1 (omode 0, int8 map clamp [0, 127]), b6.sc (omode 1, r) and b6.c2 (omode 2, residual r of the
  channel's own sc output range, sat +-32767, threshold T of block 7): the worst-case ends of the channel's accumulator domain (program.domain over the
  input range [0, 127]) plus uniform draws inside; the DUT gets the raw accumulator acc = sgn x acc' and the row (sgn, bias, m0, k = sh - 1).
synthetic rows: random bias / m0 / sh over the whole contract range (sh 1 .. 63, m0 < 2^31, |x| < 2^19) in all three modes: the clamps (19 b y clamp,
  int8 clamp, +-32767) and the shifter at every shift are exercised.  Mode 1 rows are redrawn until |y| < 2^18 - 1 (the golden asserts it).
Files: stim.txt  per cycle  vld acc sgn bias m k omode r t  (hex; idle cycles carry vld 0 and random fields),   exp.txt  per valid element  y b  (hex).
"""
import argparse
import os
import random
import sys

import torch

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "..")))

from qc18bacc.compile import program as P  # noqa: E402

XW, ACCW = P.XW_W, 19


def hx(v, w):
    return format(int(v) & ((1 << w) - 1), "0%dx" % ((w + 3) // 4))


def golden(x, m0, sh, mode, r, t):
    """lane_w on int64 tensors -> (y, b) of the lane output (y 19 b, b 0 outside mode 2)."""
    if mode == 0:
        y, _ = P.lane_w(x, m0, sh, mode="u8")
        return y, torch.zeros_like(y)
    if mode == 1:
        y, _ = P.lane_w(x, m0, sh, mode="r")
        return y, torch.zeros_like(y)
    ys, b = P.lane_w(x, m0, sh, r=r, t=t)
    return ys, b.long()


def real_rows(prog, net, n, g):
    """[(mode, acc', sgn, bias, m0, sh, r, t)] lists per pass channel (acc' = sgn acc)."""
    rows = []
    sc = next(p for p in prog.passes if p.kind == "wsc")
    for p in prog.passes:
        if p.kind not in ("wc1", "wsc", "wc2"):
            continue
        mode = {"wc1": 0, "wsc": 1, "wc2": 2}[p.kind]
        ic = net.ic[p.conv]
        lo, hi = P.domain(ic.W8[:, :p.cin], 0, 127)
        lo, hi = lo.cpu(), hi.cpu()
        bias, m0, sh = (torch.as_tensor(p.p[k]).long().cpu() for k in ("bias", "m0", "sh"))
        sg = torch.as_tensor(p.sgn).long().cpu()
        assert int(torch.maximum((lo + bias).abs(), (hi + bias).abs()).max()) < 1 << (XW - 1)
        T = torch.as_tensor(p.p["T"]).long().cpu() if mode == 2 else torch.zeros(p.cout, dtype=torch.long)
        if mode == 2:                                                       # residual: the channel's own sc output range
            sclo, schi = P.domain(net.ic[sc.conv].W8[:, :sc.cin], 0, 127)
            sclo, schi = sclo.cpu(), schi.cpu()
            sm0, ssh, sbias = (torch.as_tensor(sc.p[k]).long().cpu() for k in ("m0", "sh", "bias"))
        for c in range(p.cout):
            a = [int(lo[c]), int(hi[c])] + [g.randint(int(lo[c]), int(hi[c])) for _ in range(n)]
            for acc in a:
                r = 0
                if mode == 2:
                    s = g.choice((int(sclo[c]), int(schi[c]), g.randint(int(sclo[c]), int(schi[c]))))
                    r = int(P.lane_w(torch.tensor([s + int(sbias[c])]), sm0[c:c + 1], ssh[c:c + 1], mode="r")[0][0])
                rows.append((mode, acc, int(sg[c]), int(bias[c]), int(m0[c]), int(sh[c]), r, int(T[c])))
    return rows


def synth_rows(n, g):
    rows = []
    while len(rows) < n:
        mode = g.randrange(3)
        sh = g.choice((1, 2, 17, 31, 32, 33, 44, 62, 63, g.randint(1, 63), g.randint(20, 50)))
        m0 = g.choice((0, 1, (1 << 31) - 1, 1 << 30, g.getrandbits(31), g.getrandbits(g.randint(1, 31))))
        bias = g.randint(-(1 << 18), (1 << 18) - 1) if g.random() < 0.7 else g.randint(-300, 300)
        acc = g.choice((-(1 << 18) + 1, (1 << 18) - 1, g.randint(-(1 << 18) + 1, (1 << 18) - 1), g.randint(-3000, 3000)))
        sg = g.choice((-1, 1))
        if abs(bias + acc) >= 1 << (XW - 1):
            continue
        r = g.randint(-(1 << 18) + 1, (1 << 18) - 1)
        t = g.choice((-(1 << 20), (1 << 20) - 1, 32767, -32767, 32766, g.randint(-40000, 40000), g.randint(-(1 << 20), (1 << 20) - 1)))
        rows.append((mode, acc, sg, bias, m0, sh, r, t))
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--per-channel", type=int, default=24)
    ap.add_argument("--synth", type=int, default=20000)
    a = ap.parse_args()
    g = random.Random(a.seed)
    prog, net, _ = P.build_program(a.ckpt)
    rows = real_rows(prog, net, a.per_channel, g) + synth_rows(a.synth, g)
    keep = []
    for mode in range(3):                                                    # golden per mode in one batch
        idx = [i for i, rw in enumerate(rows) if rw[0] == mode]
        x = torch.tensor([rows[i][1] + rows[i][3] for i in idx], dtype=torch.long)       # x = bias + acc' (acc' = sgn acc)
        m0 = torch.tensor([rows[i][4] for i in idx], dtype=torch.long)
        sh = torch.tensor([rows[i][5] for i in idx], dtype=torch.long)
        r = torch.tensor([rows[i][6] for i in idx], dtype=torch.long)
        t = torch.tensor([rows[i][7] for i in idx], dtype=torch.long)
        if mode == 1:                                                         # drop synthetic rows the golden contract excludes
            q = (x * m0) >> (sh - 1)
            ok = (((q + 1) >> 1).abs() < (1 << 18) - 1)
            idx = [i for i, k in zip(idx, ok.tolist()) if k]
            x, m0, sh, r, t = x[ok], m0[ok], sh[ok], r[ok], t[ok]
        y, b = golden(x, m0, sh, mode, r, t)
        for i, yy, bb in zip(idx, y.tolist(), b.tolist()):
            keep.append((i, yy, bb))
    keep.sort()
    os.makedirs(a.out, exist_ok=True)
    st, ex = [], []
    ctl = random.Random(a.seed + 1)
    for i, yy, bb in keep:
        mode, acc, sg, bias, m0, sh, r, t = rows[i]
        while ctl.random() < 0.15:                                            # idle cycle (vld 0, random fields)
            st.append(" ".join((hx(0, 1), hx(ctl.getrandbits(19), 19), hx(ctl.getrandbits(1), 1), hx(ctl.getrandbits(20), 20), hx(ctl.getrandbits(31), 31),
                                hx(ctl.getrandbits(6), 6), hx(ctl.getrandbits(2), 2), hx(ctl.getrandbits(19), 19), hx(ctl.getrandbits(21), 21))))
        raw = -acc if sg < 0 else acc                                         # DUT input: acc = sgn x acc'
        assert abs(raw) < 1 << (ACCW - 1)
        st.append(" ".join((hx(1, 1), hx(raw, 19), hx(1 if sg < 0 else 0, 1), hx(bias, 20), hx(m0, 31), hx(sh - 1, 6), hx(mode, 2), hx(r, 19), hx(t, 21))))
        ex.append(f"{hx(yy, 19)} {bb}")
    open(os.path.join(a.out, "stim.txt"), "w").write("\n".join(st) + "\n")
    open(os.path.join(a.out, "exp.txt"), "w").write("\n".join(ex) + "\n")
    print(f"RQW_GEN {len(ex)} elements ({len(st)} cycles) real + synthetic, seed {a.seed}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
