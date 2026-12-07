"""Multi-pass inference on the unchanged integer network (measurement only, VAL split only, never the test set):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.multipass RUN/best.pt [RUN2/best.pt ...]

The network is the integer golden IntBin2 (qc18bacc.compile.program.load, golden="p2"); its input is a uint8 NHWC image
and its output the integer logits x per-class scale.  The host sends several versions of the same image through it and
averages the logits.  This changes the host-side inference protocol and the throughput (divided by the number of
passes), not the hardware or the weights.  Passes (all versions of the uint8 image):
  id        the image;                       flip      horizontal flip;
  sx+1/-1   shift one pixel right / left, the vacated column filled by edge replication;  sy+1/-1  down / up, likewise;
  d1..d3    the image + an integer dither in {-1,0,+1} per pixel and channel (fixed torch.Generator seed, three
            independent draws), clamped to [0,255];   "flip d1" / "flip sx+1" ...: the flip of that version.
Rows: each single pass; then the argmax of the mean of the logits over a set of passes.  Columns: number of passes, val
top-1 %, difference to the `id` pass in points.  Also printed: the fraction of images whose argmax differs between
the two passes of {id, flip}.
"""
import sys
import time

import torch

from qc18bacc.compile import program as P

SEED = 12345


def shift(x, dim, s):
    """shift uint8 NHWC x by s (+1 / -1) along dim (1 = H, 2 = W), edge replication in the vacated line."""
    n = x.shape[dim]
    idx = (torch.arange(n, device=x.device) - s).clamp(0, n - 1)
    return x.index_select(dim, idx)


def flip(x):
    return x.flip(2)


def versions(x, dith):
    v = {"id": x, "flip": flip(x)}
    for name, dim, s in (("sx+1", 2, 1), ("sx-1", 2, -1), ("sy+1", 1, 1), ("sy-1", 1, -1)):
        v[name] = shift(x, dim, s)
        v["flip " + name] = flip(v[name])
    for k, d in enumerate(dith, 1):
        v[f"d{k}"] = (x.short() + d).clamp(0, 255).to(torch.uint8)
        v[f"flip d{k}"] = flip(v[f"d{k}"])
    return v


SETS = [
    ("{id, flip}", ["id", "flip"]),
    ("{id, d1}", ["id", "d1"]),
    ("{id, d1, d2, d3}", ["id", "d1", "d2", "d3"]),
    ("{id, flip, d1, flip d1}", ["id", "flip", "d1", "flip d1"]),
    ("{id, flip, sx+1, sx-1}", ["id", "flip", "sx+1", "sx-1"]),
    ("{id, flip, sx+-1, sy+-1}", ["id", "flip", "sx+1", "sx-1", "sy+1", "sy-1"]),
    ("{id, flip, sx+-1, sy+-1, flip of the 4 shifts}",
     ["id", "flip", "sx+1", "sx-1", "sy+1", "sy-1", "flip sx+1", "flip sx-1", "flip sy+1", "flip sy-1"]),
]


def run(ckpt, dev):
    _, _, net, (xv, yv) = P.load(ckpt, dev, golden="p2")
    net.sat = 0
    g = torch.Generator().manual_seed(SEED)
    dith = [(torch.randint(0, 3, tuple(xv.shape), generator=g, dtype=torch.int16) - 1).to(dev) for _ in range(3)]
    names = ["id", "flip", "sx+1", "sx-1", "sy+1", "sy-1", "d1", "d2", "d3"]
    allnames = list(versions(xv[:1], [d[:1] for d in dith]))
    logits = {n: [] for n in allnames}
    for i in range(0, len(xv), 500):
        v = versions(xv[i:i + 500], [d[i:i + 500] for d in dith])
        for n in allnames:
            logits[n].append(net(v[n]))
    L = {n: torch.cat(t) for n, t in logits.items()}
    acc = lambda l: 100 * (l.argmax(1) == yv).double().mean().item()
    base = acc(L["id"])
    print(f"\n== {ckpt}  (val, {len(yv)} images; IntBin2 integer logits x fscale)")
    print("%-50s %7s %9s %9s" % ("variant", "passes", "val acc %", "d vs id"))
    for n in names:
        a = acc(L[n])
        print("%-50s %7d %9.2f %+9.2f" % ("single: " + n, 1, a, a - base))
    for label, s in SETS:
        a = acc(sum(L[n] for n in s) / len(s))
        print("%-50s %7d %9.2f %+9.2f" % ("mean: " + label, len(s), a, a - base))
    dis = (L["id"].argmax(1) != L["flip"].argmax(1)).double().mean().item()
    print("argmax differs between id and flip: %.2f %% of images" % (100 * dis))


def main():
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    t0 = time.time()
    with torch.no_grad():
        for ck in sys.argv[1:]:
            run(ck, "cuda")
    print("\nwall time %.0f s" % (time.time() - t0))


if __name__ == "__main__":
    sys.exit(main())
