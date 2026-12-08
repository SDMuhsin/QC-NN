"""Where the self-generated logit noise of a trained 1-bit QC network comes from (measurement only, val split; fp32 eval forward):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.noise RUN/best.pt [--k 16] [--eps 0.5] [--n 5000]

The first --n val images are run K times with uniform input dither of amplitude +-eps (pixel units; 0.5 = the int8 input
rounding of the integer golden), one generator seed.  Stages: stem, blocks 0..7, head.  "noise variance" of a logit set =
mean over images of the sum over classes of the variance over the K passes (unbiased); "left" = relative to the plain
single pass of the same images.  Printed:
[A] partial averaging: per boundary X (input, stem output, after block 0..7, logits) the K passes are run up to X, the
    tensor at X is averaged over the passes, ONE pass continues to the logits.  Columns: val accuracy of that pass, noise
    variance left = sum over images and classes of (logits - mean over passes of the K plain-pass logits)^2 / the same for
    the plain passes.  Row 'single' = mean accuracy of the K plain passes; X = input is the mean-image pass, X = logits the
    K-pass ensemble (argmax of the mean softmax; variance left 0 by construction).
[B] block-7 knock-out with the upstream noise intact (the K passes run normally up to the input of block 7): (i) both block-7
    binarisations (b1, b2) see the pass mean of their pre-activation, so their bits are identical in all passes; (ii) the
    block-7 branch (c2 output) is replaced by its mean over the passes.  Columns: mean single-pass accuracy, gain over the
    unmodified passes in points, noise variance left (relative to the unmodified passes of this block), K-pass ensemble
    accuracy (argmax of the mean softmax).
[C] margin oracle on the two block-7 binarisations: every pre-activation whose pass mean lies within m per-channel std of
    its threshold (std over passes, positions and images of that channel) is moved to the band edge, threshold + m std, on the
    side of its pass mean (a constant offset, same in all passes; the noise is unchanged).  Per m: band mass (fraction of
    pre-activations in the band) of b1 and b2, single-pass accuracy gain, K-pass ensemble accuracy.
"""
import argparse

import torch
import torch.nn.functional as F

from qc18b import data
from qc18b.verify_bin import build

from .common import dither, prep_float

MARGINS = (0.1, 0.2, 0.4)
BS = 125


def _mean(t, k):
    """mean over the K pass-blocks of a (K*B, ...) tensor -> (B, ...)."""
    return t.view(k, -1, *t.shape[1:]).mean(0)


def _pm(t, k):
    """the pass mean broadcast back to all K passes."""
    return _mean(t, k).repeat(k, *[1] * (t.dim() - 1))


def _head(m, s):
    return m.fc(F.relu(s).mean((2, 3)))


def _run(stages, s):
    for st in stages:
        s = st(s)
    return s


def _edge(pre, thr, k, d, mass):
    """pre-activations within d std (per channel) of thr -> the band edge on the side of their pass mean."""
    u = _pm(pre, k) - thr.view(1, -1, 1, 1)
    w = d * pre.std((0, 2, 3)).view(1, -1, 1, 1)
    band = u.abs() < w
    mass.append(band.float().mean().item())
    return pre + torch.where(band, torch.sign(u) * w - u, torch.zeros_like(u))


def _block7(m, s, pre_h=lambda t: t, pre_z=lambda t: t, post=lambda t: t):
    """block 7 and head with hooks on the pre-activation of b1, of b2 and on the branch (the model's own pieces)."""
    blk = m.blocks[7]
    x = blk.c1(blk.b1(pre_h(s)))
    return _head(m, post(blk.c2(blk.b2(pre_z(x)))) + F.relu(s))


def _stats(L, y):
    """L: K x B x C logits -> (single-pass correct, ensemble correct, noise variance sum) over the B images."""
    k = len(L)
    one = (L.argmax(-1) == y).float().mean(0).sum()
    ens = (F.softmax(L, -1).mean(0).argmax(-1) == y).float().sum()
    return torch.stack([one, ens, ((L - L.mean(0)) ** 2).sum() / (k - 1)])


@torch.no_grad()
def measure(m, x, y, k, eps, seed=0):
    """-> (A rows {X: [accuracy, noise left]}, B/C configs {name: [single, ensemble, noise variance, band masses]})."""
    stages = [m.stem, *m.blocks]
    names = ["input", "stem"] + [f"block {j}" for j in range(8)]
    gen = torch.Generator(device=x.device).manual_seed(seed)
    a_hit, a_num, a_den, n = [0.0] * len(names), [0.0] * len(names), 0.0, len(y)
    cfg, mass = {}, {}
    for i in range(0, n, BS):
        xb, yb = x[i:i + BS], y[i:i + BS]
        s = prep_float(dither(xb.repeat(k, 1, 1, 1), eps, gen))
        means = [_mean(s, k)]
        for st in stages:
            s7, s = s, st(s)
            means.append(_mean(s, k))
        L = _head(m, s).view(k, len(yb), -1)
        lbar = L.mean(0)
        a_den += _stats(L, yb)[2].item()
        for j, mean in enumerate(means):
            c = _head(m, _run(stages[j:], mean))
            a_hit[j] += (c.argmax(1) == yb).sum().item()
            a_num[j] += ((c - lbar) ** 2).sum().item()
        runs = {"none": L, "bits identical": _block7(m, s7, lambda t: _pm(t, k), lambda t: _pm(t, k)),
                "branch mean": _block7(m, s7, post=lambda t: _pm(t, k))}
        for d in MARGINS:
            ms = ([], [])
            runs[f"margin {d}"] = _block7(m, s7, lambda t: _edge(t, m.blocks[7].b1.t, k, d, ms[0]),
                                          lambda t: _edge(t, m.blocks[7].b2.t, k, d, ms[1]))
            mass[f"margin {d}"] = [mass.get(f"margin {d}", [0, 0])[q] + ms[q][0] * len(yb) for q in (0, 1)]
        for name, lg in runs.items():
            cfg[name] = cfg.get(name, 0) + _stats(lg.view(k, len(yb), -1), yb).cpu()
    rows = {nm: [100 * a_hit[j] / n, a_num[j] / a_den] for j, nm in enumerate(names)}
    return rows, {nm: v / n for nm, v in cfg.items()}, {nm: [q / n for q in v] for nm, v in mass.items()}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--k", type=int, default=16)
    ap.add_argument("--eps", type=float, default=0.5)
    ap.add_argument("--n", type=int, default=5000)
    o = ap.parse_args()
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    m = build(o.ckpt, "cuda")[0]
    x, y = data.split("cuda")[1]
    rows, cfg, mass = measure(m, x[:o.n], y[:o.n], o.k, o.eps)
    base = cfg["none"]
    print(f"== {o.ckpt}  val[:{o.n}]  K {o.k}  eps {o.eps}")
    print(f"[A] single {100 * base[0]:.2f}")
    for nm, (acc, left) in rows.items():
        print(f"[A] {nm:8s} acc {acc:.2f}  noise left {left:.2f}")
    print(f"[A] logits   acc {100 * base[1]:.2f}  noise left 0.00  (ensemble: mean softmax)")
    for nm, v in cfg.items():
        extra = f"  band mass b1 {100 * mass[nm][0]:.1f} %  b2 {100 * mass[nm][1]:.1f} %" if nm in mass else ""
        print(f"[{'C' if nm.startswith('margin') else 'B'}] {nm:15s} single {100 * v[0]:.2f}  gain {100 * (v[0] - base[0]):+.2f}  "
              f"noise left {v[2] / base[2]:.2f}  ens {100 * v[1]:.2f}{extra}")


if __name__ == "__main__":
    main()
