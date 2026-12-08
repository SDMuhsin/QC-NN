"""Bring a trained 1-bit QC checkpoint into the hardware container of the qc18bacc flow (three bounds).

    CUDA_VISIBLE_DEVICES=1 python3 -m qcacc65.container IN/best.pt OUT/best.pt [--margin 0.97]

j bound (exact): the compile asserts first (program.idm_shift) that every identity block has the fused-lane shift
j = e[i+1] - e[i] in {0, -1}, e_k = floor(log2(v_0 / v_k)), v_k = max |s_k| over the calibration images (IntBin2).
Multiplying one channel of a whole stream stage (1: s0-s2, 2: s3-s4; later ones are read multi-bit) by a > 0 (BN weight
and bias of the producers, b1.t of every reader) preserves the function (up to float rounding) and moves v_k. Choice:
one channel (one of the TOP largest of a stream) x factor of GRID, accepted if all j are in {0, -1} and every
log2(v_0 / v_k) stays MARGIN_L from an integer; else two channels; among the accepted, v_0 unchanged first, then the
smallest sum |log a|.
r bound (projection): the compile (qc18bacc.compile.program, "wide lane y clamp not exact") needs |r| of the block-6
shortcut <= 2^(YW_W-1) - 1 - Q16 for the worst case over the whole input domain of each channel (all int8 inputs at an
extreme), far from what a trained network produces: bound_c = |requant(domain extreme + bias)|.
m bound (projection): the fused-lane parameter record (export_core.f_record) needs the multiplier m of every fused pass
(stem, binary shortcut, binary c2) below 2^MWF; m ~ |bn.weight / sqrt(running_var)| / output step.
A channel above its limit gets the BN weight and bias of its shortcut scaled by margin x limit / value; everything else
is carried over unchanged (the run log of IN, train.log or log.txt, is copied to OUT/log.txt: the loader reads it).
A violation in a stem or c2 pass has no safe float origin: exit naming pass, channel, value.
The bounds are coupled through the calibration (a shortcut edit moves the stream steps, hence the other bound), so the
written file is re-measured after every edit, j first, then r (the compile fails above it), then m; at most 5 rounds.
The projected checkpoint must be re-validated (qcacc65/accept.sh).
"""
import argparse
import itertools
import math
import os
import shutil
import sys
import tempfile
from unittest import mock

import torch
import torch.nn.functional as F

from qc18b import data
from qc18bacc.compile import program as P
from qc18bacc.compile.program import Q16, YW_W, build_program, domain, load

sys.path.insert(0, os.path.join(os.path.dirname(P.__file__), "..", "hw", "tb"))
from export_core import MWF  # noqa: E402

LIMIT_R = 2 ** (YW_W - 1) - 1 - Q16
LIMIT_M = 2 ** MWF - 1
ROUNDS = 5
STAGES = {1: (0, 1, 2), 2: (3, 4)}                      # rescalable stream stages (read only through b1 compares)
GRID = [round(0.5 + 0.05 * i, 2) for i in range(21) if i != 10]
MARGIN_L = 0.02
TOP = 3                                                 # candidate channels: the TOP largest of every stream


@torch.no_grad()
def r_bound(ckpt, dev):
    """per-channel worst-case |r| of the block-6 shortcut, [cout] (unclamped wide-lane requant of the compile)."""
    model, _, net, _ = load(ckpt, dev)
    d = net.blocks[6]
    lo, hi = domain(net.ic["blocks.6.sc"].W8[:, :model.blocks[6].sc.conv.cin], 0, 127)
    m0, sh = d["scm"][0].cpu(), d["scm"][1].cpu()
    b = d["scb"].cpu()
    y = [(((x.cpu() + b) * m0 >> (sh - 1)) + 1) >> 1 for x in (lo, hi)]
    return torch.maximum(y[0].abs(), y[1].abs()).double()


def measure(ckpt, dev):
    """[(bound, pass, values [cout], limit)]; the m bound only once the r bound holds (the compile asserts it)."""
    r = r_bound(ckpt, dev)
    if (r > LIMIT_R).any():
        return [("r", "b6.sc", r, LIMIT_R)]
    with tempfile.TemporaryDirectory() as tmp, mock.patch.object(P, "RESULTS", tmp):
        prog = build_program(ckpt, dev, golden="p2")[0]    # its lane-export cache is keyed by the run dir name
    return [("r", "b6.sc", r, LIMIT_R)] + [("m", p.name, p.p["m"].cpu().double().reshape(-1), LIMIT_M)
                                           for p in prog.passes if p.k and p.kind in ("stem", "bsc", "bc2")]


def scale(ck, key, ch, f):
    t = ck["state"][key]
    t[ch] = (t[ch].double() * f).to(t.dtype)


def project(ck, name, ch, f):
    """scale BN weight and bias of channel ch of the shortcut pass `name` (bN.sc) by f."""
    for k in ("weight", "bias"):
        scale(ck, f"blocks.{name[1:].split('.')[0]}.sc.bn.{k}", ch, f)


@torch.no_grad()
def stream_max(fn, xt):
    """per-channel max |s_k| (k = 0..4, the streams of the rescalable stages) over the calibration images, [C] each."""
    out = []
    for i in range(0, len(xt), 500):
        s = fn.aff(fn.conv(data.prep(xt[i:i + 500], torch.float64), "stem"), "stem")
        ss = [s]
        for k in range(4):
            e, p = fn.blocks[k], f"blocks.{k}"
            hin = (s > e["t1"][:, None, None]).double()
            z = (e["sigma"][:, None, None] * fn.conv(hin, p + ".c1") >= e["T"][:, None, None]).double()
            r = fn.aff(fn.conv(hin, p + ".sc"), p + ".sc") if e["sc"] else F.relu(s)
            s = fn.aff(fn.conv(z, p + ".c2"), p + ".c2") + r
            ss.append(s)
        cur = [x.abs().amax((0, 2, 3)).cpu() for x in ss]
        out = cur if not out else [torch.maximum(a, b) for a, b in zip(out, cur)]
    return out


def ladder_of(m, vhi, edits):
    """(l_k, e_k, v_0) of the streams after the edits [(stage, ch, f)]; m = stream_max, vhi = v_5.. (never edited)."""
    sc = [torch.ones_like(x) for x in m]
    for st, c, f in edits:
        for k in STAGES[st]:
            sc[k][c] *= f
    v = [(x * s).max().item() for x, s in zip(m, sc)] + vhi
    lg = [math.log2(v[0] / x) for x in v]
    return lg, [math.floor(x) for x in lg], v[0]


def j_measure(ckpt, dev):
    """(m, vhi, ident, shifts): stream maxima, v_5.., identity blocks and their j (compile calibration, checked)."""
    _, fn, net, _ = load(ckpt, dev)
    m = stream_max(fn, data.split(dev)[0][0][:2000])
    vhi = [net.S_cal[f"s{k}"] * Q16 for k in range(5, len(net.e))]
    ident = [i for i, b in enumerate(fn.blocks) if not b["sc"]]
    e = ladder_of(m, vhi, [])[1]
    assert e == net.e, "stream trace differs from the compile calibration"
    return m, vhi, ident, {i: e[i + 1] - e[i] for i in ident}


def search_j(m, vhi, ident):
    """smallest function-preserving edit list [(stage, ch, f)] that fixes every identity block, or None."""
    cand = sorted({(st, c) for st, ks in STAGES.items() for k in ks for c in m[k].topk(TOP).indices.tolist()})
    v0 = ladder_of(m, vhi, [])[2]
    for n in (1, 2):
        acc = []
        for chs in itertools.combinations(cand, n):
            for fs in itertools.product(GRID, repeat=n):
                ed = [(st, c, f) for (st, c), f in zip(chs, fs)]
                lg, e, v = ladder_of(m, vhi, ed)
                ok = all(e[i + 1] - e[i] in (0, -1) for i in ident)
                if ok and min(abs(x - round(x)) for x in lg[1:]) >= MARGIN_L:
                    acc.append((v != v0, sum(abs(math.log(f)) for f in fs), ed))
        if acc:
            return min(acc)[2]


def repair_j(ck, bad, m, vhi, ident):
    """apply the search result to ck (producers' BN, readers' b1.t); report lines, one per fixed block."""
    ed = search_j(m, vhi, ident)
    if ed is None:
        i, j = next(iter(bad.items()))
        rescalable = any(i in ks and i + 1 in ks for ks in STAGES.values())
        raise SystemExit(f"FAIL: j bound, block b{i}: idm shift {j:+d} outside {{0, -1}}, no one- or "
                         "two-channel rescale fixes it"
                         + ("" if rescalable else " (block in a stage that cannot be rescaled)"))
    S = ck["state"]
    for st, c, f in ed:
        for k in STAGES[st]:
            pre = f"blocks.{k - 1}."
            prod = ["stem"] if k == 0 else [pre + n for n in ("c2", "sc") if pre + n + ".bn.weight" in S]
            for p in prod:
                for q in ("weight", "bias"):
                    scale(ck, f"{p}.bn.{q}", c, f)
            scale(ck, f"blocks.{k}.b1.t", c, f)
    e = ladder_of(m, vhi, ed)[1]
    what = ", ".join(f"stage {st} channel {c} x {f:.6f}" for st, c, f in ed)
    return [f"j bound b{i}: {j:+d} -> {e[i + 1] - e[i]}, {what} (function-preserving)" for i, j in bad.items()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--margin", type=float, default=0.97)
    a = ap.parse_args()
    dev = "cuda" if torch.cuda.is_available() else "cpu"
    ck = torch.load(a.src, map_location="cpu", weights_only=False)
    dst = os.path.abspath(a.dst)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    srcdir = os.path.dirname(a.src)
    log = next(p for p in (os.path.join(srcdir, n) for n in ("train.log", "log.txt")) if os.path.exists(p))
    shutil.copyfile(log, os.path.join(os.path.dirname(dst), "log.txt"))
    cur, first, chg, jlog = a.src, {}, {}, []           # chg[(bound, pass, ch)] = [value before, factor]
    for rnd in range(ROUNDS + 1):
        m, vhi, ident, shifts = j_measure(cur, dev)
        bad = {i: j for i, j in shifts.items() if j not in (0, -1)}
        if bad:
            if rnd == ROUNDS:
                raise SystemExit(f"FAIL: j bound, block b{next(iter(bad))} after {ROUNDS} rounds")
            jlog += repair_j(ck, bad, m, vhi, ident)
            torch.save(ck, dst)
            cur = dst
            continue
        ms = measure(cur, dev)
        bad = [(b, n, c, v[c].item(), lim) for b, n, v, lim in ms for c in (v > lim).nonzero().flatten().tolist()]
        for b in {m[0] for m in ms} - first.keys():
            first[b] = max(v.max().item() for b2, _, v, _ in ms if b2 == b)
        if not bad:
            break
        for b, n, c, v, lim in bad:
            if not n.endswith(".sc") or rnd == ROUNDS:
                raise SystemExit(f"FAIL: {b} bound, pass {n}, channel {c}: {int(v)} > limit {lim}"
                                 + (f" after {ROUNDS} rounds" if n.endswith(".sc") else ", no safe float origin"))
            f = a.margin * lim / v
            chg.setdefault((b, n, c), [int(v), 1.0])[1] *= f
            project(ck, n, c, f)
        torch.save(ck, dst)
        cur = dst
    if cur == a.src:
        torch.save(ck, dst)
    if jlog:
        print(*jlog, sep="\n")
    final = {(b, n): v for b, n, v, _ in ms}
    for (b, n, c), (v0, f) in chg.items():
        print(f"{b} bound {n} channel {c}: {v0} factor {f:.6f} -> {int(final[b, n][c])}")
    for b, lim in (("r", LIMIT_R), ("m", LIMIT_M)):
        print(f"{b} bound: max {int(first[b])} -> {int(max(v.max() for b2, _, v, _ in ms if b2 == b))}, limit {lim}, "
              f"{sum(k[0] == b for k in chg)} channels changed, {rnd} rounds")


if __name__ == "__main__":
    main()
