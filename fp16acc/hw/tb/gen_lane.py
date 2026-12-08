#!/usr/bin/env python3
"""Stimulus + expected outputs for tb_qf_lane.sv (one qf_lane).

    python3 -I fp16acc/hw/tb/gen_lane.py --lat LAT --ckpt CKPT [--n 300000] [--seed 1] --out DIR

LAT is the lane latency as compiled (run_tb_lane.sh asks the bench for qf_pkg::qf_lane_lat).  The expected values
come from the golden package: fp16acc.oracle.lane for every vector, cross-checked against fp16acc.arith.lane on every
vector inside arith.lane's asserted domain; nothing of the arithmetic is restated here.  Vector classes:
  a  N random lanes, every field over its full format (acc 52 b, gm 18 b, gs 0..40, h 32 b, r 16 b, relu), drawn
     uniformly, log-uniformly or from the format extremes;
  b  every lane evaluated by the directed and IEEE tests of fp16acc.selftest_arith (ties on the normal / subnormal
     grid, 65520 saturation, subnormal / normal boundary, -0, rounding to zero, the 1152-term accumulator, E = 31
     residuals, all finite patterns round-tripped, numpy float16 rounding): the tests are run with their arith.lane
     calls tapped, so the cases are the module's own;
  c  real lanes of the golden trace (fp16acc.net.Golden(CKPT).forward(image, trace)) of the first 2 VAL images,
     sampled evenly over all passes; the expected y is the trace's own y (and must equal oracle.lane);
  g  gs 41..63 (never produced): the RTL reads gs as 40, expected oracle.lane(..., 40, ...).
Writes DIR/stim.txt (per cycle: ctl = {rst_n, vld}, acc gm gs h r relu, hex two's complement) and DIR/exp.txt (per
cycle, after that cycle's clock edge: y_vld, y hex, sat; y / sat are meaningful only with y_vld).  Cycles: random
valid gaps (~15 %) and rare reset pulses (the vectors a pulse drops are sent again); an input of cycle m appears
after the edge of cycle m + LAT - 1 iff rst_n = 1 in cycles m .. m + LAT - 1.  Last, DIR/cfg.txt: the line
"QF_LANE_CFG lat LAT" (the bench's +cfg line; run_tb_lane.sh runs a directory only if they are equal).
"""
import argparse
import os
from collections import deque
import random
import sys

import numpy as np
import torch

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
from fp16acc import arith, oracle, selftest_arith  # noqa: E402
from fp16acc.net import Golden, image  # noqa: E402

GS_HW_MAX = 40      # qf_lane reads gs 41..63 as 40
N_REAL = 21000
FIELDS = ((52, "%013x"), (18, "%05x"), (6, "%02x"), (32, "%08x"), (16, "%04x"), (1, "%x"))


def rand_lanes(n, rng):
    """Class a: (acc, gm, gs, h, r, relu) over the full formats, mixed with the format extremes."""
    def full(bits, ext):
        k = rng.random()
        if k < 0.10:
            return rng.choice(ext)
        if k < 0.45:
            return rng.getrandbits(bits) - (1 << (bits - 1))
        m = rng.getrandbits(rng.randint(0, bits - 1))                # log-uniform magnitude
        return -m if rng.random() < 0.5 else m

    acc_ext = [(1 << 51) - 1, -(1 << 51) + 1, -(1 << 51), 0, 1, -1]
    gm_ext = [-(1 << 17), (1 << 17) - 1, -(1 << 17) + 1, 0, 1, -1, 1 << 16, -(1 << 16)]
    h_ext = [-(1 << 31), (1 << 31) - 1, 0, 1, -1]
    r_ext = [0x0000, 0x8000, 0x0001, 0x83FF, 0x7BFF, 0xFBFF, 0x7C00, 0xFFFF, 0x0400]

    def resid():
        k, sg = rng.random(), rng.getrandbits(1) << 15
        if k < 0.10:
            return rng.choice(r_ext)
        if k < 0.25:
            return sg | rng.getrandbits(10)                            # subnormal / +-0
        if k < 0.32:
            return sg | 0x7C00 | rng.getrandbits(10)                   # E = 31
        return rng.getrandbits(16)

    out = []
    for _ in range(n):
        gs = rng.choice([0, 1, 34, 35, 40]) if rng.random() < 0.15 else rng.randint(0, 40)
        out.append((full(52, acc_ext), full(18, gm_ext), gs, full(32, h_ext), resid(), rng.random() < 0.5))
    return out


class _ArithTap:
    """Stands in for fp16acc.arith inside selftest_arith: records every lane evaluated, forwards everything."""

    def __init__(self):
        self.cases = []

    def __getattr__(self, name):
        return getattr(arith, name)

    def lane(self, acc, gm, gs, h, r, relu):
        b = torch.broadcast_tensors(acc, gm, gs, h, torch.zeros_like(acc) if r is None else r)
        cols = [x.reshape(-1).tolist() for x in b]
        self.cases += [(*row, bool(relu)) for row in zip(*cols)]
        return arith.lane(acc, gm, gs, h, r, relu)


DIRECTED = ("a_tie_normal", "a_tie_subnormal", "a_below_65520", "a_eq_65520_saturates", "a_65536_saturates",
            "a_subnormal_normal_boundary", "a_neg_zero_input", "a_round_to_zero_from_below", "a_acc_1152_terms",
            "a_e31_inputs", "b_roundtrip_all_finite", "b_rne_numpy")


def directed_lanes():
    """Class b: the lanes of selftest_arith's directed / IEEE tests (each test must still pass)."""
    tap = _ArithTap()
    tests = dict(selftest_arith.tests(20000))
    selftest_arith.arith = tap
    try:
        for name in DIRECTED:
            ok, msg = tests[name]()
            assert ok, f"selftest_arith {name}: {msg}"
    finally:
        selftest_arith.arith = arith
    return tap.cases


def real_lanes(ckpt, n):
    """Class c: (lane, y) sampled evenly over every pass of the golden trace of the first 2 VAL images."""
    from qc18b import data
    golden = Golden(ckpt)
    _, (x, _) = data.split("cpu")
    tr = {}
    golden.forward(image(x[:2]), trace=tr)
    rng = np.random.default_rng(7)
    per = -(-n // len(golden.passes))
    out = []
    for p in golden.passes:
        t, ln = tr[p.name], golden.lanes[p.name]
        acc = t["acc"]
        shp = acc.shape
        c = np.broadcast_to(np.arange(shp[1])[None, :, None, None], shp)
        res = np.zeros(shp, np.int64) if t["res"] is None else t["res"].astype(np.int64)
        idx = rng.choice(acc.size, min(per, acc.size), replace=False)
        gm, gs, h = (v.reshape(-1).numpy() for v in (ln.gm, ln.gs, ln.h))
        for i in idx:
            ch = c.flat[i]
            out.append(((int(acc.flat[i]), int(gm[ch]), int(gs[ch]), int(h[ch]), int(res.flat[i]), bool(t["relu"])),
                        int(t["y"].flat[i])))
    return out, [p.name for p in golden.passes]


def in_arith_domain(v):
    acc, gm, gs, h, _, _ = v
    return abs(acc) < arith.ACC_MAX and arith.GM_LO <= abs(gm) < arith.GM_HI and 0 <= gs <= arith.GS_MAX \
        and abs(h) < arith.H_MAX


def cross_check(vecs, ref):
    """arith.lane must equal oracle.lane on every vector in its domain; returns the number checked."""
    idx = [i for i, v in enumerate(vecs) if in_arith_domain(v)]
    for relu in (False, True):
        sel = [i for i in idx if vecs[i][5] == relu]
        for k in range(0, len(sel), 65536):
            part = sel[k:k + 65536]
            cols = [torch.tensor([vecs[i][j] for i in part], dtype=torch.int64) for j in range(5)]
            y, s = arith.lane(*cols, relu)
            bad = [i for i, yy, ss in zip(part, y.tolist(), s.tolist()) if (yy, bool(ss)) != ref[i]]
            assert not bad, f"arith.lane != oracle.lane at {vecs[bad[0]]}"
    return len(idx)


def schedule(nvec, lat, rng):
    """Cycles [(rst_n, vector index or None)]: random valid gaps; rare reset pulses, each dropping the vectors still in
    the pipeline (the reset cycle's own one included), which are sent again later; 3 reset cycles first, an idle tail
    of lat cycles last."""
    q = deque(range(nvec))
    cyc = [(0, None)] * 3
    pulses = dropped = 0
    last_rst = len(cyc) - 1
    while q:
        if rng.random() < 0.15:
            if rng.random() < 0.0005:
                lost = [v for _, v in cyc[max(last_rst + 1, len(cyc) - lat + 1):] if v is not None]
                q.extendleft(reversed(lost))
                last_rst = len(cyc)
                cyc.append((0, q[0]))
                pulses += 1
                dropped += len(lost) + 1
            else:
                cyc.append((1, None))
        else:
            cyc.append((1, q.popleft()))
    return cyc + [(1, None)] * lat, pulses, dropped


def write(cyc, vecs, ref, lat, fs, fe):
    """stim / exp files of the cycle list; returns the number of expected outputs."""
    last_rst = -1
    nout = 0
    for n, (rst_n, v) in enumerate(cyc):
        x = (0,) * 6 if v is None else vecs[v]
        fs.write("%x " % (rst_n << 1 | (v is not None)) +
                 " ".join(f % (int(val) & ((1 << b) - 1)) for (b, f), val in zip(FIELDS, x)) + "\n")
        last_rst = n if not rst_n else last_rst
        m = n - lat + 1
        v = cyc[m][1] if m > last_rst else None
        fe.write("0 0000 0\n" if v is None else "1 %04x %d\n" % ref[v])
        nout += v is not None
    return nout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lat", type=int, required=True)
    ap.add_argument("--ckpt", required=True)
    ap.add_argument("--n", type=int, default=300000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    assert a.lat >= 2
    rng = random.Random(a.seed)
    va = rand_lanes(a.n, rng)
    vb = directed_lanes()
    rc, names = real_lanes(a.ckpt, N_REAL)
    vc = [v for v, _ in rc]
    vg = [(acc, gm, rng.randint(GS_HW_MAX + 1, 63), h, r, relu) for acc, gm, _, h, r, relu in rand_lanes(4000, rng)]
    ref = [oracle.lane(*v) for v in va + vb + vc]
    ref += [oracle.lane(acc, gm, GS_HW_MAX, h, r, relu) for acc, gm, _, h, r, relu in vg]
    bad = [v for (v, y), (yo, _) in zip(rc, ref[len(va) + len(vb):]) if y != yo]
    assert not bad, f"golden trace y != oracle.lane at {bad[0]}"
    vecs = va + vb + vc + vg
    nx = cross_check(vecs[:len(va) + len(vb) + len(vc)], ref)
    ya, sa = np.array([y for y, _ in ref[:len(va)]]), np.array([s for _, s in ref[:len(va)]])
    e = (ya >> 10) & 31
    cov = dict(zero=int((ya & 0x7FFF == 0).sum()), subnormal=int(((e == 0) & (ya & 0x3FF != 0)).sum()),
               normal=int(((e > 0) & ~sa).sum()), saturated=int(sa.sum()))
    order = list(range(len(vecs)))
    rng.shuffle(order)
    vecs, ref = [vecs[i] for i in order], [ref[i] for i in order]
    cyc, pulses, dropped = schedule(len(vecs), a.lat, rng)
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, "stim.txt"), "w") as fs, open(os.path.join(a.out, "exp.txt"), "w") as fe:
        nout = write(cyc, vecs, ref, a.lat, fs, fe)
    print("QF_LANE_GEN a %d b %d c %d (%d passes) g %d; arith cross-checked %d; cycles %d lat %d resets %d "
          "resent %d; a outputs %s" % (len(va), len(vb), len(vc), len(names), len(vg), nx, len(cyc), a.lat, pulses,
                                        dropped, " ".join("%s %d" % kv for kv in cov.items())))
    assert nout == len(vecs), "a vector is never checked"
    assert len(names) == 20 and pulses > 0 and all(cov.values())
    with open(os.path.join(a.out, "cfg.txt"), "w") as f:
        f.write("QF_LANE_CFG lat %d\n" % a.lat)


if __name__ == "__main__":
    main()
