"""How much of the training-gradient noise of a checkpoint is chaos (measurement only, train split):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.gradnoise RUN/best.pt [--state CKPT] [--fp] [--eps 0.01]

Training forward of the recipe (train mode: batch-statistics BN, hard QC weights + STE, BinAct STE, bf16 autocast, loss =
qc18.train.train_loss with the checkpoint's dense teacher and KD weights), on N fixed augmented batches of BS train
images.  Every batch is forwarded K times, each time with an independent input dither of amplitude +-eps pixel units
(far below the int8 input rounding); g = gradient of the batch loss.
With g = signal + data noise (batch) + chaos noise (dither draw):
  cos_same = mean cosine of two draws of one batch   = (signal + data) / total
  cos_diff = mean cosine of draws of two batches     = signal / total
  -> chaos = 1 - cos_same, data = cos_same - cos_diff, signal = cos_diff (fractions of the squared gradient norm).
Reported for the QC latents (all theta, and per conv), and for the other trained parameters (BN, thresholds, FC);
sign = fraction of coordinates whose gradient sign agrees between two draws of one batch (Adam on theta is sign-like).
--state CKPT: load another state_dict of the same run (e.g. snap/ckpt_ep150.pt) into the model built from RUN/best.pt.
--fp: RUN is an FP-activation QC checkpoint (control, qc18b.diag.diagnose.build_fp).
"""
import argparse
import itertools

import torch

from qc18.train import train_loss
from qc18b import data
from qc18b.diag.diagnose import build_fp
from qc18b.verify_bin import build

from .common import dither, prep_float

N, K, BS = 4, 4, 128


def cos(a, b):
    return (torch.dot(a, b) / (a.norm() * b.norm()).clamp_min(1e-30)).item()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--state", default="")
    ap.add_argument("--fp", action="store_true")
    ap.add_argument("--eps", type=float, default=0.01)
    a = ap.parse_args()
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev = "cuda"
    if a.fp:
        model, ck = build_fp(a.ckpt, dev)
    else:
        model, ck = build(a.ckpt, dev)[:2]
    if a.state:
        model.load_state_dict(torch.load(a.state, map_location=dev, weights_only=False)["state"])
    args = ck["args"]
    teacher, tk = build_fp(args["teacher"], dev)
    assert tk["args"]["mode"] == "dense"
    teacher.eval().requires_grad_(False)
    model.train()
    for m in model.modules():
        if isinstance(m, torch.nn.BatchNorm2d):
            m.momentum = 0.0                      # batch statistics in the forward, running statistics untouched
    names = [n for n, p in model.named_parameters() if p.requires_grad]
    params = [p for _, p in model.named_parameters() if p.requires_grad]
    th = [i for i, n in enumerate(names) if n.endswith("theta")]
    ot = [i for i, n in enumerate(names) if not n.endswith("theta")]
    (xt, yt), _ = data.split(dev)
    gen = torch.Generator(device=dev).manual_seed(0)
    torch.manual_seed(0)
    G = []                                        # G[batch][draw] = tuple of gradients
    for _ in range(N):
        idx = torch.randperm(len(xt), generator=gen, device=dev)[:BS]
        x, y = data.augment(xt[idx]), yt[idx]
        row = []
        for _ in range(K):
            xin = prep_float(dither(x, a.eps, gen))
            with torch.autocast("cuda", torch.bfloat16):
                out = model(xin)
                with torch.no_grad():
                    tout = teacher(xin)
            loss = train_loss(out, y, tout, args["kd"], args["kd_t"])
            row.append([g.detach().float().flatten() for g in torch.autograd.grad(loss, params)])
        G.append(row)

    def stat(sel):
        v = lambda b, k: torch.cat([G[b][k][i] for i in sel])
        same = [cos(v(b, i), v(b, j)) for b in range(N) for i, j in itertools.combinations(range(K), 2)]
        diff = [cos(v(b, k), v(c, k)) for b, c in itertools.combinations(range(N), 2) for k in range(K)]
        sign = [(torch.sign(v(b, 0)) == torch.sign(v(b, 1))).float().mean().item() for b in range(N)]
        s, d = sum(same) / len(same), sum(diff) / len(diff)
        return s, d, sum(sign) / N

    print(f"{a.state or a.ckpt}: eps {a.eps}, {N} batches x {K} draws, batch {BS}")
    print("group            cos_same cos_diff | chaos  data  signal | sign agreement")
    for label, sel in [("theta (all)", th), ("BN / t / FC", ot)] + [(names[i][:-6], [i]) for i in th]:
        s, d, sg = stat(sel)
        print(f"{label:16s} {s:7.3f} {d:8.3f} | {1 - s:5.3f} {s - d:5.3f} {d:6.3f} | {sg:.3f}")


if __name__ == "__main__":
    main()
