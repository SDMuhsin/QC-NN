"""Block gains of a "top-2 real" qc18b network (measurement only, train / val splits, never the test set):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.gains RUN/best.pt

RUN is a qc18b 1-bit-activation run trained with `--relax top2`: every 8x8 block of a conv keeps its two largest-|theta|
shifts (qc18.qcconv.top2) and uses the REAL theta values on them; eval uses these relaxed weights, `v` holds the +-1
version of the same mask.  The rows test whether the function of such a net lives in ONE gain per block, which the
+-1 QC format cannot express.  Weights below: W = top2(theta) [R, Cb, 8] (<= 2 nonzeros per block); block gain
g = mean of the kept |W| of the block; row scales are free (the BN after every conv absorbs them).
[1] magnitude statistics per conv and pooled over all convs: ratio of the smaller to the larger kept |w| of a block
    (median); the block gain normalised by the mean gain of its row: coefficient of variation within a row (mean over
    rows), and the pooled q10 / q50 / q90 of the normalised gains.
[2] accuracy after surgery on the weights, BN statistics re-estimated on train[:10000] for every row (the convs in eval
    mode, qc18.diag.common.recal_v, on the SAME modified weights); val and train[10000:20000] (no augmentation).
      as trained        the stored real top-2 weights
      gains -> 1        all kept magnitudes 1, signs kept = the stored +-1 structure: a legal QC network (legal)
      block mean        both kept entries of a block get the block gain g
      2 levels          per row the gains split at their median into the upper / lower half, each half gets the mean
                        gain of the half
      shuffled          the block gains permuted among the blocks of the same row (seed 0)
      code t1,t2 scale  3-level block code n = (z >= t1) + (z >= t2), z = g / alpha_r (qc18.qcconv.row_alpha, the
      code t1,t2 count  row threshold scale), for the pairs (t1, t2) in PAIRS: "scale" = TRUE SCALING, both entries
                        get sign * (0, 0.5, 1)[n]; "count" = ENTRY COUNT, n entries of magnitude 1 (n = 1: only the
                        larger kept entry), a legal QC network (legal).
      1 group -> 1      gains -> 1 in one layer group only (stem; the 1x1 shortcuts; blocks 0-1; 2-3; 4-5; 6-7), the
                        other convs as trained
Surgery mechanism: every conv is put in relax = "circ" (forward = theta itself), the modified real weights are
written into theta (zeros off the kept entries), recal_v + evaluation run, and the original theta and relax are
restored at the end (try / finally).  Sanity gates: the "as trained" val is within 0.3 pt of the checkpoint's stored
val; every legal row has <= 2 nonzeros in {-1, 0, 1} per block.
"""
import argparse
import time

import torch

import qc18.diag.common as common
from qc18.qcconv import row_alpha
from qc18.train import accuracy
from qc18b import c100, data
from qc18b.verify_bin import build

PAIRS = ((0.25, 0.75), (0.5, 1.0), (0.5, 1.25), (0.75, 1.25))
LEVELS = torch.tensor((0.0, 0.5, 1.0))
GROUPS = (("stem", lambda n: n == "stem"),
          ("1x1 shortcuts", lambda n: n.endswith(".sc")),
          ("blocks 0-1", lambda n: n.startswith(("blocks.0.", "blocks.1."))),
          ("blocks 2-3", lambda n: n.startswith(("blocks.2.c", "blocks.3."))),
          ("blocks 4-5", lambda n: n.startswith(("blocks.4.c", "blocks.5."))),
          ("blocks 6-7", lambda n: n.startswith(("blocks.6.c", "blocks.7."))))


def top2_real(theta):
    """[R, Cb, 8] theta on its two largest-|theta| shifts (qc18.qcconv.top2 selection), zeros elsewhere."""
    idx = theta.abs().sort(dim=-1, descending=True, stable=True).indices[..., :2]
    return torch.zeros_like(theta).scatter(-1, idx, theta.gather(-1, idx))


def gain(W):
    """[R, Cb] block gain = mean of the kept |W|."""
    return W.abs().sum(-1) / (W != 0).sum(-1).clamp(min=1)


def sgn(W):
    return torch.sign(W)


def block_mean(W):
    return sgn(W) * gain(W)[..., None]


def two_levels(W):
    g = gain(W)
    hi = g > g.median(1, keepdim=True).values
    mean = lambda mask: (g * mask).sum(1, keepdim=True) / mask.sum(1, keepdim=True).clamp(min=1)
    return sgn(W) * torch.where(hi, mean(hi), mean(~hi))[..., None]


def shuffled(W, gen):
    g = gain(W)
    perm = torch.rand(g.shape, generator=gen, device=W.device).argsort(1)
    return sgn(W) * g.gather(1, perm)[..., None]


def code(W, alpha, t1, t2):
    """3-level block code n [R, Cb] in {0, 1, 2} from z = gain / alpha_r."""
    z = gain(W) / alpha[..., 0]
    return (z >= t1).long() + (z >= t2).long()


def scaled(W, alpha, t1, t2):
    return sgn(W) * LEVELS.to(W.device)[code(W, alpha, t1, t2)][..., None]


def counted(W, alpha, t1, t2):
    """n entries of magnitude 1: the kept entries are the larger (n >= 1) and the smaller (n = 2) of the block."""
    n = code(W, alpha, t1, t2)
    big = W.abs() >= W.abs().max(-1, keepdim=True).values
    keep = torch.where((n == 2)[..., None], W != 0, big & (W != 0))
    return sgn(W) * keep * (n >= 1)[..., None]


def is_legal(W):
    return bool(((W == 0) | (W.abs() == 1)).all() and ((W != 0).sum(-1) <= 2).all())


class Surgery:
    """Model whose convs read the weights set by apply(); the original theta / relax come back on close()."""

    def __init__(self, model):
        self.names = [n for n, _ in model.convbns()]
        self.convs = model.qconvs()
        self.theta = [c.theta.data.clone() for c in self.convs]
        self.relax = [c.relax for c in self.convs]
        self.base = [top2_real(t) for t in self.theta]
        self.alpha = [row_alpha(t) for t in self.theta]
        for c in self.convs:
            c.relax = "circ"

    def apply(self, fn, select=lambda name: True):
        """fn(W, alpha) -> new weights for the convs the selection picks, the trained weights elsewhere."""
        out = []
        for n, c, W, a in zip(self.names, self.convs, self.base, self.alpha):
            out.append(fn(W, a) if select(n) else W)
            c.theta.data.copy_(out[-1])
        return out

    def close(self):
        for c, t, r in zip(self.convs, self.theta, self.relax):
            c.theta.data.copy_(t)
            c.relax = r


def stats(Ws):
    """(median ratio smaller / larger kept |w|, CV of the row-normalised gain, q10 / q50 / q90) of the weights Ws."""
    ratio = torch.cat([(a[..., 1] / a[..., 0]).flatten() for a in (W.abs().topk(2, -1).values for W in Ws)])
    norm = [gain(W) / gain(W).mean(1, keepdim=True) for W in Ws]
    cv = torch.cat([(g.std(1) / g.mean(1)) for g in norm])
    g = torch.cat([x.flatten() for x in norm]).sort().values
    q = [g[int(f * (len(g) - 1))].item() for f in (0.1, 0.5, 0.9)]
    return ratio.median().item(), cv.mean().item(), q


def print_stats(sg):
    print("[1] kept-magnitude statistics: conv | min/max kept |w| (median) | CV of the block gain in a row | q10/q50/q90 "
          "of the row-normalised gain")
    for name, W in list(zip(sg.names, sg.base)) + [("all convs", None)]:
        r, cv, q = stats(sg.base if W is None else [W])
        print(f"  {name:12s} | {r:.3f} | {cv:.3f} | {q[0]:.2f} {q[1]:.2f} {q[2]:.2f}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    a = ap.parse_args()
    t0 = time.time()
    c100.apply()
    common.prep = data.prep
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev = "cuda"
    model, ck, _, _, _ = build(a.ckpt, dev)
    (xt, yt), (xv, yv) = data.split(dev)
    xh, yh = xt[10000:20000], yt[10000:20000]
    print(f"{a.ckpt}: epoch {ck['epoch']}, stored val {100 * ck['val']:.2f}")
    sg = Surgery(model)
    try:
        print_stats(sg)
        print("[2] surgery, BN recalibrated on train[:10000]: val % / train[10000:20000] %")
        gen = torch.Generator(device=dev).manual_seed(0)

        def row(tag, fn, legal=False, select=lambda n: True):
            Ws = sg.apply(fn, select)
            if legal:
                assert all(is_legal(W) for W in Ws), f"{tag}: not a legal QC row"
            common.recal_v(model, xt[:10000])
            va, th = 100 * accuracy(model, xv, yv), 100 * accuracy(model, xh, yh)
            print(f"  {tag:34s}{'legal' if legal else '     '} {va:6.2f} / {th:6.2f}", flush=True)
            return va

        va = row("as trained", lambda W, al: W)
        assert abs(va - 100 * ck["val"]) <= 0.3, f"as trained {va:.2f} vs stored {100 * ck['val']:.2f}"
        row("gains -> 1", lambda W, al: sgn(W), True)
        row("block mean", lambda W, al: block_mean(W))
        row("2 levels", lambda W, al: two_levels(W))
        row("shuffled in row", lambda W, al: shuffled(W, gen))
        for t1, t2 in PAIRS:
            row(f"code ({t1}, {t2}) scale 0/.5/1", lambda W, al: scaled(W, al, t1, t2))
            row(f"code ({t1}, {t2}) count 0/1/2", lambda W, al: counted(W, al, t1, t2), True)
        for tag, sel in GROUPS:
            row(f"1 group -> 1: {tag}", lambda W, al: sgn(W), select=sel)
    finally:
        sg.close()
    print(f"time {time.time() - t0:.0f} s")


if __name__ == "__main__":
    with torch.no_grad():
        main()
