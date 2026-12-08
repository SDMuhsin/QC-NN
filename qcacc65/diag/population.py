"""Run-to-run spread of one training recipe on the val split (measurement only; fp32 eval forward):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.population CKPT [CKPT ...] [--k 16] [--eps 0.5]

Every checkpoint is run on K dithered passes over the val images (paired.run: SAME dither draws for every checkpoint).
Printed: one line per checkpoint (mean single-pass accuracy over the K passes, K-pass ensemble accuracy), then
[pop]   n, mean and observed sd of the single-pass val accuracies;
[noise] model-specific measurement noise of one checkpoint's val: sd over 10000 bootstrap resamples of the images of
        the mean (over images) deviation of the checkpoint's c from the population mean c, averaged over checkpoints
        and scaled by sqrt(n / (n - 1)) (the population mean contains the checkpoint itself);
[true]  sd of the true accuracy sqrt(max(0, sd^2 - noise^2)) with the 95 % chi-square interval of the observed
        variance (noise subtracted, floored at 0);
[p]     p-value of "no true spread": (n-1) sd^2 / noise^2 against chi-square with n-1 degrees of freedom.
"""
import argparse
import time

import numpy as np
import torch
from scipy.stats import chi2

from qc18b import data
from qc18b.verify_bin import build

from .paired import NBOOT, run


def noise_sd(c, seed=0):
    """bootstrap sd (points) of each checkpoint's val deviation from the population mean, averaged over checkpoints."""
    rng = np.random.default_rng(seed)
    d = c - c.mean(0)  # n x N
    idx = rng.integers(0, d.shape[1], (NBOOT, d.shape[1]))
    return float(np.mean([100 * np.std(d[i][idx].mean(1), ddof=1) for i in range(len(d))]) / np.sqrt(1 - 1 / len(d)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt", nargs="+")
    ap.add_argument("--k", type=int, default=16)
    ap.add_argument("--eps", type=float, default=0.5)
    o = ap.parse_args()
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    t0 = time.time()
    _, (x, y) = data.split("cuda")
    r = [run(build(c, "cuda")[0], x, y, o.k, o.eps) for c in o.ckpt]
    c, ens = np.stack([q[0] for q in r]), np.stack([q[2] for q in r])
    print(f"== K {o.k} eps {o.eps} val {len(y)}")
    for ck, ci, ei in zip(o.ckpt, c, ens):
        print(f"{100 * ci.mean():.2f}  ens {100 * ei.mean():.2f}  {ck}")
    n, s = len(c), (100 * c.mean(1)).std(ddof=1)
    nz = noise_sd(c)
    lo, hi = (np.sqrt(max(0.0, (n - 1) * s * s / q - nz * nz)) for q in chi2.ppf([0.975, 0.025], n - 1))
    print(f"[pop]   n {n}  mean {100 * c.mean():.2f}  sd {s:.3f}")
    print(f"[noise] sd {nz:.3f}")
    print(f"[true]  sd {np.sqrt(max(0.0, s * s - nz * nz)):.3f}  95% [{lo:.3f}, {hi:.3f}]")
    print(f"[p]     {chi2.sf((n - 1) * s * s / nz ** 2, n - 1):.4f}")
    print(f"   {time.time() - t0:.0f} s")


if __name__ == "__main__":
    main()
