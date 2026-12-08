"""Project a trained 1-bit QC checkpoint into the hardware container of the qc18bacc flow (two bounds on shortcut BN).

    CUDA_VISIBLE_DEVICES=1 python3 -m qcacc65.container IN/best.pt OUT/best.pt [--margin 0.97]

r bound: the compile (qc18bacc.compile.program, "wide lane y clamp not exact") needs |r| of the block-6 shortcut
<= 2^(YW_W-1) - 1 - Q16 for the worst case over the whole input domain of each channel (all int8 inputs at an extreme),
far from what a trained network produces: bound_c = |requant(domain extreme + bias)|.
m bound: the fused-lane parameter record (export_core.f_record) needs the multiplier m of every fused pass (stem,
binary shortcut, binary c2) below 2^MWF; m ~ |bn.weight / sqrt(running_var)| / output step.
A channel above its limit gets the BN weight and bias of its shortcut scaled by margin x limit / value; everything else
is carried over unchanged (the run log of IN, train.log or log.txt, is copied to OUT/log.txt: the loader reads it).
A violation in a stem or c2 pass has no safe float origin: exit naming pass, channel, value.
The bounds are coupled through the calibration (a shortcut edit moves the stream steps, hence the other bound), so the
written file is re-measured after every projection, r first (the compile fails above it), then m; at most 5 rounds.
The projected checkpoint must be re-validated (qcacc65/accept.sh).
"""
import argparse
import os
import shutil
import sys
import tempfile
from unittest import mock

import torch

from qc18bacc.compile import program as P
from qc18bacc.compile.program import Q16, YW_W, build_program, domain, load

sys.path.insert(0, os.path.join(os.path.dirname(P.__file__), "..", "hw", "tb"))
from export_core import MWF  # noqa: E402

LIMIT_R = 2 ** (YW_W - 1) - 1 - Q16
LIMIT_M = 2 ** MWF - 1
ROUNDS = 5


@torch.no_grad()
def r_bound(ckpt, dev):
    """per-channel worst-case |r| of the block-6 shortcut, float64 [cout] (unclamped wide-lane requant as the compile)."""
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


def project(ck, name, ch, f):
    """scale BN weight and bias of channel ch of the shortcut pass `name` (bN.sc) by f."""
    for k in ("weight", "bias"):
        t = ck["state"][f"blocks.{name[1:].split('.')[0]}.sc.bn.{k}"]
        t[ch] = (t[ch].double() * f).to(t.dtype)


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
    cur, first, chg = a.src, {}, {}                     # chg[(bound, pass, ch)] = [value before, factor]
    for rnd in range(ROUNDS + 1):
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
    if not chg:
        torch.save(ck, dst)
    final = {(b, n): v for b, n, v, _ in ms}
    for (b, n, c), (v0, f) in chg.items():
        print(f"{b} bound {n} channel {c}: {v0} factor {f:.6f} -> {int(final[b, n][c])}")
    for b, lim in (("r", LIMIT_R), ("m", LIMIT_M)):
        print(f"{b} bound: max {int(first[b])} -> {int(max(v.max() for b2, _, v, _ in ms if b2 == b))}, limit {lim}, "
              f"{sum(k[0] == b for k in chg)} channels changed, {rnd} rounds")


if __name__ == "__main__":
    main()
