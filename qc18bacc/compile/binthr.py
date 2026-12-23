"""Threshold form of the binary-output requant of the binary layer engine (hw/rd/rtl/eng_tl) and its exhaustive equivalence proof against the golden pass.

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.binthr CKPT          proof for every bc1 pass of the program, exit status 0 = exact

Golden (dataflow.do_pass, kind bc1):  b = (sgn * acc >= T)  with acc the raw sum of the PEs (ACC_W_ENG = 11 b signed in eng_bin: the compile asserts the worst-case |acc|
fits, `acc_bound`), sgn = +-1 the sign of the channel gain, T the 16-b clamped threshold of the pass.  Threshold lane (hardware): per channel (thr, inv), thr 12 b signed,
    b = (acc >= thr) ^ inv:     sgn = +1:  thr = clamp(T, -2^10, 2^10),        inv = 0
                                sgn = -1:  thr = clamp(1 - T, -2^10, 2^10),    inv = 1        (-acc >= T  <=>  not (acc >= 1 - T))
                                sgn =  0:  constant 0 >= T: thr = -2^10 (1) or 2^10 (0), inv = 0
The clamp to +-2^10 is exact on the 11-b domain [-2^10, 2^10 - 1] (acc >= -2^10 always, acc >= 2^10 never).  The proof runs every channel of the pass over EVERY value of the
domain (a superset of the reachable raw sums), not a sample.

Passes with an integer output are not threshold passes: bsc (r, 17 b) and bc2 (y, 17 b: the S buffer is the residual of the next block, y feeds the next block's c2 / sc)
need the fused lane (multiply by m, window shift sel, + h + residual, saturate); their binary output b = sat(y) > T is a by-product of y, and for a given channel it is a
threshold of the raw sum only for ONE residual value (y = f(x) + h + rs, rs data dependent, 17 b): `residual_dependence` counts the channels / residual values.
"""
import sys

import numpy as np
import torch

ACC_W_ENG = 11                    # raw-sum width of eng_bin (export_bin.ACC_W)
THR_W = ACC_W_ENG + 1             # threshold width (signed): domain bounds +-2^(ACC_W - 1)
LO, HI = -(1 << (ACC_W_ENG - 1)), (1 << (ACC_W_ENG - 1)) - 1


def rows(p):
    """per channel (thr, inv) of the threshold lane of the bc1 pass p (module header)."""
    sgn = torch.as_tensor(p.sgn).long()
    T = torch.as_tensor(p.p["T"]).long().expand(p.cout)
    lim = 1 << (ACC_W_ENG - 1)
    thr = torch.where(sgn > 0, T, torch.where(sgn < 0, 1 - T, torch.where(T <= 0, torch.full_like(T, -lim), torch.full_like(T, lim))))
    return thr.clamp(-lim, lim), (sgn < 0).long()


def golden(acc, sgn, T):
    """dataflow.do_pass kind bc1: b = (sgn acc >= T)."""
    return (acc * sgn >= T).long()


def lane(acc, thr, inv):
    """the threshold lane: b = (acc >= thr) ^ inv."""
    return ((acc >= thr).long() ^ inv)


def prove(p):
    """(channels, values per channel, mismatches) of the threshold lane vs the golden over the whole ACC_W_ENG domain; also asserts the reachable range is inside it."""
    assert p.kind == "bc1", f"{p.name}: threshold lane exists for bc1 passes only"
    assert p.acc_bound <= HI, f"{p.name}: worst-case |acc| {p.acc_bound} does not fit the {ACC_W_ENG}-b raw sum of eng_bin"
    thr, inv = rows(p)
    assert int(thr.abs().max()) <= 1 << (ACC_W_ENG - 1)
    x = torch.arange(LO, HI + 1).long()[None, :]
    sgn = torch.as_tensor(p.sgn).long()[:, None]
    T = torch.as_tensor(p.p["T"]).long().expand(p.cout)[:, None]
    g = golden(x, sgn, T)
    h = lane(x, thr[:, None], inv[:, None])
    return p.cout, x.numel(), int((g != h).sum())


@torch.no_grad()
def residual_dependence(prog, val, images=32, dev="cuda"):
    """bc2 passes: per pass (channels, channels whose b = sat(y) > T has a different threshold of the raw sum at the smallest and at the largest residual r seen on  test images).
    For fixed r the output b is a threshold of the raw sum (y monotone in x); across r it is not: r is data (the S buffer: sum r of the sc pass or the relu / shifted input), so the
    threshold moves with it and the pass needs y = fused lane (multiply, shift, + h + r, saturate) anyway: y is the integer output the next block reads."""
    from . import dataflow as D
    from . import program as PG
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    bf = D.Bufs(images, dev)
    D.load_image(prog, bf, val[0][:images], dev)
    out = []
    for q in prog.passes:
        if q.kind == "bc2" and q.p["T"] is not None:
            x = torch.arange(-q.acc_bound, q.acc_bound + 1, device=dev).long()[None, :]      # the reachable raw sums (sign-adjusted)
            L = q.Hout * q.Wout
            sin = bf.read("S", L, q.cout).clone()                                   # [N, L, C] the residual source before the pass
            if q.p["res"] == "idm":
                sin = PG.idm_shift(sin.clamp(min=0), q.p["idm_j"])
            rlo, rhi = sin.amin((0, 1)), sin.amax((0, 1))
            col = lambda k: torch.as_tensor(q.p[k]).long().expand(q.cout).to(dev)[:, None]
            m, sel, h, t = col("m"), col("sel"), col("h"), col("T")
            thr = []
            for r in (rlo, rhi):
                _, b = PG.lane_s8(x, m, sel, h, r[:, None], t)
                thr.append(b.long().sum(1))                                          # b monotone in x: the count of true values fixes the threshold
            out.append((q.name, q.cout, int((thr[0] != thr[1]).sum())))
        D.do_pass(prog, q, bf, Ws, dev, {})
    return out


def main():
    from . import program as PG
    prog, _, val = PG.build_program(sys.argv[1], split="test")
    bad = 0
    tot = 0
    for p in prog.passes:
        if p.kind != "bc1":
            continue
        c, n, mism = prove(p)
        sg = torch.as_tensor(p.sgn)
        print(f"{p.name}: {c} channels x {n} raw sums = {c * n} cases, mismatches {mism}; gain sign + {int((sg > 0).sum())} / - {int((sg < 0).sum())} / 0 {int((sg == 0).sum())}; "
              f"thresholds outside the domain (constant channels): {int((rows(p)[0].abs() >= 1 << (ACC_W_ENG - 1)).sum())}; acc_bound {p.acc_bound}")
        bad += mism
        tot += c * n
    print("integer-output passes (residual dependence of the binary output; 32 test images): " + "; ".join(f"{n}: {d} of {c} channels" for n, c, d in residual_dependence(prog, val)))
    print(f"threshold lane proof: {tot} cases, {bad} mismatches: {'EXACT' if bad == 0 else 'FAIL'}")
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
