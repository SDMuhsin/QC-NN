"""Project a trained 1-bit QC checkpoint into the wide-lane container of the qc18bacc compile (block-6 shortcut r bound).

    CUDA_VISIBLE_DEVICES=1 python3 -m qcacc65.container IN/best.pt OUT/best.pt [--margin 0.97]

The compile (qc18bacc.compile.program, "wide lane y clamp not exact") needs |r| of the block-6 shortcut
<= 2^(YW_W-1) - 1 - Q16 for the worst case over the whole input domain of each channel (all int8 inputs at an extreme),
far from the values a trained network produces.  Per channel bound_c = |requant(domain extreme + bias)|
(m_c x max(|lo + b|, |hi + b|)).  Channels above the limit get `blocks.6.sc.bn.weight` and `.bias` scaled by one factor
so that the bound becomes margin x limit; everything else in the file is carried over unchanged (the run log of IN,
train.log or log.txt, is copied to OUT/log.txt: the loader reads it).  The projected checkpoint must be re-validated
(qcacc65/accept.sh).
"""
import argparse
import os
import shutil

import torch

from qc18bacc.compile.program import Q16, YW_W, domain, load

LIMIT = 2 ** (YW_W - 1) - 1 - Q16
NAME = "blocks.6.sc"


@torch.no_grad()
def bounds(ckpt, dev):
    """per-channel worst-case |r| of the block-6 shortcut, float64 [cout] (unclamped wide-lane requant, as the compile)."""
    model, _, net, _ = load(ckpt, dev)
    d = net.blocks[6]
    lo, hi = domain(net.ic[NAME].W8[:, :model.blocks[6].sc.conv.cin], 0, 127)
    m0, sh = d["scm"][0].cpu(), d["scm"][1].cpu()
    b = d["scb"].cpu()
    y = [(((x.cpu() + b) * m0 >> (sh - 1)) + 1) >> 1 for x in (lo, hi)]
    return torch.maximum(y[0].abs(), y[1].abs()).double()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--margin", type=float, default=0.97)
    a = ap.parse_args()
    dev = "cuda" if torch.cuda.is_available() else "cpu"
    before = bounds(a.src, dev)
    f = torch.where(before > LIMIT, a.margin * LIMIT / before, torch.ones_like(before))
    ck = torch.load(a.src, map_location="cpu", weights_only=False)
    for k in (NAME + ".bn.weight", NAME + ".bn.bias"):
        t = ck["state"][k]
        ck["state"][k] = (t.double() * f).to(t.dtype)
    os.makedirs(os.path.dirname(os.path.abspath(a.dst)), exist_ok=True)
    torch.save(ck, a.dst)
    log = next(p for p in (os.path.join(os.path.dirname(a.src), n) for n in ("train.log", "log.txt")) if os.path.exists(p))
    shutil.copyfile(log, os.path.join(os.path.dirname(os.path.abspath(a.dst)), "log.txt"))
    after = bounds(a.dst, dev)
    idx = (f < 1).nonzero().flatten().tolist()
    for c in idx:
        print(f"channel {c}: bound {int(before[c])} factor {f[c]:.6f} -> {int(after[c])}")
    print(f"max bound {int(before.max())} -> {int(after.max())}, limit {LIMIT}, {len(idx)} channels changed")
    if (after > LIMIT).any():
        raise SystemExit(f"FAIL: {int((after > LIMIT).sum())} channels still above the limit")


if __name__ == "__main__":
    main()
