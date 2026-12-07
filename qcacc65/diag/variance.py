"""Error-variance budget of trained checkpoints (measurement only, train / val splits; fp32 eval forward):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.variance --bin A/best.pt B/best.pt [--fp C/best.pt D/best.pt]

--bin: qc18b binary-activation checkpoints (qc18b.verify_bin.build); --fp: FP-activation QC checkpoints
(qc18b.diag.diagnose.build_fp).  Per group (the checkpoints are seeds of one recipe):
[1] per model: accuracy on val and on train[10000:20000] (no augmentation), mean cross-entropy on both.
[2] seeds: argmax disagreement on val, accuracy of the mean-softmax ensemble, fraction of val images some seed gets right.
[3] input perturbation, first model: uniform noise of amplitude +-eps (uint8 pixel units) added to the image before
    normalisation, K draws: mean accuracy of one draw, argmax disagreement between two draws (mean over pairs), accuracy
    of the mean-softmax ensemble of the K draws.  eps = 0.5 is the size of the int8 input rounding of the integer golden.
"""
import argparse

import torch
import torch.nn.functional as F

from qc18b import data
from qc18b.diag.diagnose import build_fp
from qc18b.verify_bin import build

from .common import dither, prep_float

K = 8
EPS = (0.0, 0.01, 0.1, 0.5)


@torch.no_grad()
def probs(model, x, eps=0.0, gen=None, bs=500):
    out = []
    for i in range(0, len(x), bs):
        out.append(F.softmax(model(prep_float(dither(x[i:i + bs], eps, gen))).float(), 1))
    return torch.cat(out)


def acc(p, y):
    return 100 * (p.argmax(1) == y).float().mean().item()


def group(name, models, sets):
    (xv, yv), (xh, yh) = sets
    print(f"== {name}")
    pv = [probs(m, xv) for m in models]
    for i, (m, p) in enumerate(zip(models, pv)):
        ph = probs(m, xh)
        ce = lambda q, y: -q.gather(1, y[:, None]).clamp_min(1e-30).log().mean().item()
        print(f"[1] model {i}: val {acc(p, yv):.2f} %  train-heldin {acc(ph, yh):.2f} %  CE val {ce(p, yv):.3f}  train {ce(ph, yh):.3f}")
    if len(models) > 1:
        dis = 100 * (pv[0].argmax(1) != pv[1].argmax(1)).float().mean().item()
        anyc = 100 * torch.stack([p.argmax(1) == yv for p in pv]).any(0).float().mean().item()
        print(f"[2] seeds: disagree {dis:.2f} %  ensemble {acc(sum(pv) / len(pv), yv):.2f} %  any-correct {anyc:.2f} %")
    gen = torch.Generator(device=xv.device).manual_seed(0)
    for eps in EPS[1:]:
        ps = [probs(models[0], xv, eps, gen) for _ in range(K)]
        one = sum(acc(p, yv) for p in ps) / K
        pairs = [(i, j) for i in range(K) for j in range(i + 1, K)]
        dis = sum(100 * (ps[i].argmax(1) != ps[j].argmax(1)).float().mean().item() for i, j in pairs) / len(pairs)
        print(f"[3] eps {eps:4.2f}: one draw {one:.2f} %  pair disagree {dis:.2f} %  ensemble of {K} {acc(sum(ps) / K, yv):.2f} %")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", nargs="*", default=[])
    ap.add_argument("--fp", nargs="*", default=[])
    a = ap.parse_args()
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev = "cuda"
    (xt, yt), val = data.split(dev)
    sets = (val, (xt[10000:20000], yt[10000:20000]))
    if a.bin:
        group("binary-activation " + " ".join(a.bin), [build(c, dev)[0] for c in a.bin], sets)
    if a.fp:
        group("FP-activation " + " ".join(a.fp), [build_fp(c, dev)[0].eval() for c in a.fp], sets)


if __name__ == "__main__":
    main()
