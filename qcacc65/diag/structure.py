"""Structure of the trained QC weights of a qc18b binary-activation checkpoint (measurement only, train / val splits):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.structure RUN/best.pt [--fracs 0.1,0.2,0.3,0.5]

[1] per conv: fraction of blocks that are empty / one shift / two shifts, density (kept entries / 2 per block), and the
    latent ranks z_k = k-th largest |theta| / alpha_r of each block (medians; alpha_r = qc18.qcconv.row_alpha, keep rule
    z > 1/2): how far kept entries sit above the threshold and above the first dropped entry.
[2] pruning: in every conv, set a fraction f of the kept entries of v to 0, chosen as the weakest (smallest z), the
    strongest, or at random; BN statistics re-estimated on train[:10000] (qc18.diag.common.recal_v); accuracy on val and
    on train[10000:20000] (no augmentation).  Weakest-first pruning that costs nothing while random pruning costs
    accuracy means the weak entries carry no function.
"""
import argparse

import torch

import qc18.diag.common as common
from qc18.qcconv import row_alpha
from qc18.train import accuracy
from qc18b import c100, data
from qc18b.verify_bin import build


def ranks(conv):
    """z [R, Cb, b] = |theta| / alpha_r and its descending sort."""
    z = conv.theta.detach().abs() / row_alpha(conv.theta)
    return z, z.sort(-1, descending=True).values


@torch.no_grad()
def table(model):
    rows = []
    for (name, cb) in model.convbns():
        c = cb.conv
        nnz = (c.v != 0).sum(-1)
        _, zs = ranks(c)
        q = lambda t: t.flatten().median().item()
        rows.append((name, tuple(c.v.shape[:2]), (nnz == 0).float().mean().item(), (nnz == 1).float().mean().item(),
                     (nnz == 2).float().mean().item(), nnz.float().mean().item() / 2, q(zs[..., 0]), q(zs[..., 1]),
                     q(zs[..., 2]), (zs[..., 1] - zs[..., 2] < 0.1).float().mean().item()))
    return rows


@torch.no_grad()
def prune(model, v0, frac, how, gen):
    """v = v0 with `frac` of each conv's kept entries zeroed: how in weak | strong | rand."""
    for c, v in zip(model.qconvs(), v0):
        kept = v != 0
        n = int(kept.sum())
        k = int(round(frac * n))
        z, _ = ranks(c)
        key = torch.rand(z.shape, generator=gen, device=z.device) if how == "rand" else (z if how == "weak" else -z)
        key = torch.where(kept, key, torch.full_like(key, float("inf")))
        idx = key.flatten().topk(k, largest=False).indices
        w = v.clone().flatten()
        w[idx] = 0
        c.v.copy_(w.view_as(v))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--fracs", default="0.1,0.2,0.3,0.5")
    a = ap.parse_args()
    c100.apply()
    common.prep = data.prep
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev = "cuda"
    model, ck, _, _, fpb = build(a.ckpt, dev)
    (xt, yt), (xv, yv) = data.split(dev)
    xh, yh = xt[10000:20000], yt[10000:20000]
    print(f"{a.ckpt}: epoch {ck['epoch']}, val {100 * ck['val']:.2f}, fp_blocks {list(fpb)}")
    print("[1] conv (R, Cb) | empty one two density | median z1 z2 z3 | frac blocks z2 - z3 < 0.1")
    tot = [0, 0]
    for r in table(model):
        print(f"  {r[0]:12s} {str(r[1]):10s} | {r[2]:.3f} {r[3]:.3f} {r[4]:.3f} {r[5]:.3f} | {r[6]:.2f} {r[7]:.2f} {r[8]:.2f} | {r[9]:.3f}")
    for c in model.qconvs():
        tot[0] += int((c.v != 0).sum())
        tot[1] += 2 * c.v.shape[0] * c.v.shape[1]
    print(f"  all convs: kept entries {tot[0]} / {tot[1]} = {tot[0] / tot[1]:.3f}")
    v0 = [c.v.clone() for c in model.qconvs()]
    ev = lambda: (100 * accuracy(model, xv, yv), 100 * accuracy(model, xh, yh))
    print("[2] pruning of kept entries (every conv), BN recalibrated: val % / train[10000:20000] %")
    common.recal_v(model, xt[:10000])
    print("  none (recalibrated)      %.2f / %.2f" % ev())
    gen = torch.Generator(device=dev).manual_seed(0)
    for f in (float(t) for t in a.fracs.split(",")):
        for how in ("weak", "rand", "strong"):
            prune(model, v0, f, how, gen)
            common.recal_v(model, xt[:10000])
            print(f"  {how:6s} {f:.2f}              %.2f / %.2f" % ev())
    for c, v in zip(model.qconvs(), v0):
        c.v.copy_(v)


if __name__ == "__main__":
    main()
