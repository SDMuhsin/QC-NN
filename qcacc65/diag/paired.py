"""Paired comparison of two trained 1-bit QC checkpoints on the val split (measurement only; fp32 eval forward):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.paired A/best.pt B/best.pt [--k 16] [--eps 0.5]

A = reference, B = candidate (qc18b.verify_bin.build).  Both are run on K dithered passes over the val images
(uniform noise of amplitude +-eps pixel units; eps 0.5 = the int8 input rounding of the integer golden), with the SAME
dither draws for A and B (generator reseeded identically before each model).  Printed:
[single] mean single-pass accuracy of A and B (mean over images of c = fraction of the K passes whose argmax is
         correct), std of the K per-pass accuracies, difference B - A in points, paired bootstrap 95 % interval of
         the difference (10000 resamples of the images, the pair (c_A, c_B) resampled together) and the fraction of
         resamples with difference > 0.
[ens K]  the same for the K-pass ensemble (argmax of the mean softmax over the K passes): accuracy of A and B,
         difference, bootstrap interval, fraction of resamples > 0.
"""
import argparse
import time

import numpy as np
import torch

from qc18b import data
from qc18b.verify_bin import build

from .variance import probs

NBOOT = 10000


def run(model, x, y, k, eps, seed=0):
    gen = torch.Generator(device=x.device).manual_seed(seed)
    corr, psum = [], 0
    for _ in range(k):
        p = probs(model, x, eps, gen)
        corr.append((p.argmax(1) == y).float())
        psum = psum + p
    corr = torch.stack(corr)  # K x N
    return corr.mean(0).cpu().numpy(), 100 * corr.mean(1).cpu().numpy(), (psum.argmax(1) == y).float().cpu().numpy()


def boot(a, b, seed=0):
    """paired bootstrap of mean(b) - mean(a) in points: (lo, hi, fraction > 0)."""
    rng = np.random.default_rng(seed)
    d = b - a
    m = np.array([d[rng.integers(0, len(d), len(d))].mean() for _ in range(NBOOT)]) * 100
    return np.percentile(m, 2.5), np.percentile(m, 97.5), (m > 0).mean()


def line(tag, a, b, extra=""):
    lo, hi, f = boot(a, b)
    print(f"[{tag}] A {100 * a.mean():.2f}  B {100 * b.mean():.2f}{extra}  B-A {100 * (b.mean() - a.mean()):+.2f}  "
          f"95% [{lo:+.2f}, {hi:+.2f}]  P(B>A) {f:.3f}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("a")
    ap.add_argument("b")
    ap.add_argument("--k", type=int, default=16)
    ap.add_argument("--eps", type=float, default=0.5)
    o = ap.parse_args()
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev = "cuda"
    t0 = time.time()
    _, (x, y) = data.split(dev)
    r = [run(build(c, dev)[0], x, y, o.k, o.eps) for c in (o.a, o.b)]
    print(f"== A {o.a}\n   B {o.b}\n   K {o.k} eps {o.eps} val {len(y)}")
    line("single", r[0][0], r[1][0], f"  std(A) {r[0][1].std():.2f}  std(B) {r[1][1].std():.2f}")
    line(f"ens {o.k}", r[0][2], r[1][2])
    print(f"   {time.time() - t0:.0f} s")


if __name__ == "__main__":
    main()
