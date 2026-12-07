"""Is the trained 1-bit QC network a local optimum of its noise-averaged loss? (measurement only, train / val splits):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.polish RUN/best.pt [--ng 30000]

Gradient g = dL/dv of the recipe loss (qc18.train.train_loss, CE + KD mix with the checkpoint's dense teacher, kd / T from
the checkpoint args) w.r.t. the stored hard coefficients v of every QC conv, for the deployed network (eval mode, BN
running statistics, fp32): summed over G = train[0:ng] (batches of 500, every image augmented once and forwarded twice with
independent input dithers of +-0.01 pixel units), divided by the number of forwards.  First-order model per block (last
dim of v, <= 2 entries in {-1, +1}): dL = sum_s g_s (v'_s - v_s); the best single move of a block is the maximum gain of
  swap (drop the ON entry of least keep-utility u = -g v, add the OFF shift of largest |g| with sign -sign(g)),
  add (block with < 2 entries), drop, sign flip of an ON entry.
Two rankings of the blocks: "plain" = by predicted gain; "cautious" = only blocks of positive predicted gain outside the
stem and the 1x1 shortcuts, by predicted gain / mean |g| of the ON entries of their conv (per-layer normalisation).
First the number of blocks per conv among the plain top-250 and top-1000 is printed.  Each rank band (e.g. [250, 1000))
is applied alone to the original v, BN is re-estimated on train[:10000] (qc18.diag.common.recal_v) and the network is
evaluated on H = train[35000:45000] (held out of G) and on val, as the mean over 4 dithered passes of the per-pass CE and
accuracy (not the ensemble).  Controls: random = N random blocks with a random legal move of the same four types; worst =
the N lowest plain-ranked blocks, best move.
Columns: pred = sum of the predicted gains of the applied moves (loss units per image, first order; positive =
improvement), H CE / H acc / V CE / V acc = dithered-pass means (acc in %), diff = fraction of val predictions (first
dither pass) that differ from the unmodified network's, kept = nonzero entries of v over all convs.
"""
import argparse
import time

import torch
import torch.nn.functional as F

import qc18.diag.common as common
from qc18.train import train_loss
from qc18b import c100, data
from qc18b.diag.diagnose import build_fp
from qc18b.verify_bin import build

from .common import dither, prep_float

EPS, KG, KE, BS = 0.01, 2, 4, 500
BANDS = ((0, 250), (250, 1000), (1000, 4000), (4000, 16000), (16000, 64000))
CAUTIOUS = ((0, 1000), (1000, 4000), (4000, 16000))
CONTROLS = (3000, 12000)
INF = float("inf")


def gradient(model, ck, x, y, dev):
    """g [nblocks, 8] over all convs (concatenated blocks), averaged over images and forwards."""
    args = ck["args"]
    teacher = build_fp(args["teacher"], dev)[0].eval().requires_grad_(False)
    convs = model.qconvs()
    for c in convs:
        c.v.requires_grad_(True)
    gen = torch.Generator(device=dev).manual_seed(1)
    torch.manual_seed(1)
    for i in range(0, len(x), BS):
        xb, yb = data.augment(x[i:i + BS]), y[i:i + BS]
        for _ in range(KG):
            xin = prep_float(dither(xb, EPS, gen))
            with torch.no_grad():
                tout = teacher(xin)
            loss = train_loss(model(xin), yb, tout, args["kd"], args["kd_t"])
            (loss * len(xb) / (len(x) * KG)).backward()
    g = torch.cat([c.v.grad.reshape(-1, 8) for c in convs])
    for c in convs:
        c.v.requires_grad_(False)
        c.v.grad = None
    return g


def moves(v, g):
    """Best single move per block: gain [n], and new block values [n, 8] for the best move."""
    on = v != 0
    u = torch.where(on, -g * v, torch.full_like(g, INF))          # keep-utility of ON entries
    a = torch.where(on, torch.full_like(g, -INF), g.abs())        # add-utility of OFF shifts
    umin, ion = u.min(1)
    amax, ioff = a.max(1)
    nnz = on.sum(1)
    neg = torch.full_like(umin, -INF)
    gain = torch.stack([torch.where((nnz >= 1) & (nnz < 8), amax - umin, neg),          # swap
                        torch.where(nnz < 2, amax, neg),                                  # add
                        torch.where(nnz >= 1, -umin, neg),                                # drop
                        torch.where(nnz >= 1, -2 * umin, neg)], 1)                        # flip
    best, kind = gain.max(1)
    r = torch.arange(len(v), device=v.device)
    w = v.clone()
    add_val = -torch.sign(g[r, ioff])
    sw, ad, dr, fl = (kind == k for k in range(4))
    w[r[sw | dr | fl], ion[sw | dr | fl]] = torch.where(fl, -v[r, ion], torch.zeros_like(v[:, 0]))[sw | dr | fl]
    w[r[sw | ad], ioff[sw | ad]] = add_val[sw | ad]
    return best, w


def random_moves(v, n, gen):
    """n random distinct blocks with a random legal move (swap / add / drop / flip) each -> (idx, new blocks)."""
    vc = v.cpu()
    idx = torch.randperm(len(vc), generator=gen)[:n]
    out = vc[idx].clone()
    for j in range(n):
        b = out[j]
        on, off = (b != 0).nonzero().flatten(), (b == 0).nonzero().flatten()
        legal = [k for k, ok in enumerate([len(on) >= 1, len(on) < 2, len(on) >= 1, len(on) >= 1]) if ok]
        k = legal[int(torch.randint(len(legal), (1,), generator=gen))]
        pick = lambda t: t[int(torch.randint(len(t), (1,), generator=gen))]
        sgn = 1.0 if int(torch.randint(2, (1,), generator=gen)) else -1.0
        if k == 0:
            b[pick(on)] = 0
            b[pick(off)] = sgn
        elif k == 1:
            b[pick(off)] = sgn
        elif k == 2:
            b[pick(on)] = 0
        else:
            e = pick(on)
            b[e] = -b[e]
    return idx.to(v.device), out.to(v.device)


def write(model, vflat):
    o = 0
    for c in model.qconvs():
        n = c.v.shape[0] * c.v.shape[1]
        c.v.copy_(vflat[o:o + n].view_as(c.v))
        o += n
    assert o == len(vflat)
    assert ((vflat != 0).sum(1) <= 2).all() and ((vflat == 0) | (vflat.abs() == 1)).all(), "illegal block"


@torch.no_grad()
def evaluate(model, x, y, dev):
    ce = acc = 0.0
    pred0 = []
    gen = torch.Generator(device=dev).manual_seed(7)
    for k in range(KE):
        c = a = 0.0
        for i in range(0, len(x), 1000):
            out = model(prep_float(dither(x[i:i + 1000], EPS, gen)))
            if k == 0:
                pred0.append(out.argmax(1))
            c += F.cross_entropy(out.float(), y[i:i + 1000], reduction="sum").item()
            a += (out.argmax(1) == y[i:i + 1000]).sum().item()
        ce, acc = ce + c / len(x) / KE, acc + 100 * a / len(x) / KE
    return ce, acc, torch.cat(pred0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--ng", type=int, default=30000)
    a = ap.parse_args()
    c100.apply()
    common.prep = data.prep
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev = "cuda"
    t0 = time.time()
    model, ck = build(a.ckpt, dev)[:2]
    (xt, yt), (xv, yv) = data.split(dev)
    xh, yh = xt[35000:45000], yt[35000:45000]
    v0 = torch.cat([c.v.reshape(-1, 8) for c in model.qconvs()]).clone()
    g = gradient(model, ck, xt[:a.ng], yt[:a.ng], dev)
    off = v0 == 0
    print(f"{a.ckpt}: epoch {ck['epoch']}, {len(v0)} blocks, G = train[0:{a.ng}], gradient {time.time() - t0:.0f}s; "
          f"g != 0: OFF {(g[off] != 0).float().mean().item():.3f}, ON {(g[~off] != 0).float().mean().item():.3f}")
    gain, w = moves(v0, g)
    names = [n for n, _ in model.convbns()]
    convs = model.qconvs()
    sizes = [c.v.shape[0] * c.v.shape[1] for c in convs]
    conv_of = torch.repeat_interleave(torch.arange(len(convs), device=dev), torch.tensor(sizes, device=dev))
    order = gain.argsort(descending=True)
    print(f"predicted gain per block: max {gain.max().item():.2e}, median {gain.median().item():.2e}, "
          f"blocks with gain > 0: {(gain > 0).sum().item()}")
    for n in (250, 1000):
        cnt = torch.bincount(conv_of[order[:n]], minlength=len(convs)).tolist()
        print(f"top-{n} blocks per conv: " + " ".join(f"{nm}:{k}" for nm, k in zip(names, cnt) if k))
    mag = torch.stack([g[conv_of == i][v0[conv_of == i] != 0].abs().mean() for i in range(len(convs))])
    skip = torch.tensor([i == 0 or c.k == 1 for i, c in enumerate(convs)], device=dev)
    score = torch.where((gain > 0) & ~skip[conv_of], gain / mag[conv_of], torch.full_like(gain, -INF))
    corder = score.argsort(descending=True)[:int((score > -INF).sum())]
    print(f"cautious ranking: {len(corder)} eligible blocks")
    rows, base = [], []

    def run(label, idx, new):
        vf = v0.clone()
        vf[idx] = new
        write(model, vf)
        common.recal_v(model, xt[:10000])
        h, v = evaluate(model, xh, yh, dev), evaluate(model, xv, yv, dev)
        base.append(v[2]) if not base else None
        rows.append((label, float("nan") if label[0] == "r" else gain[idx].sum().item(), h[0], h[1], v[0], v[1],
                     (v[2] != base[0]).float().mean().item(), int((vf != 0).sum())))
        print("  done", label, f"{time.time() - t0:.0f}s", flush=True)

    run("none", order[:0], w[order[:0]])
    for lo, hi in BANDS:
        run(f"plain [{lo},{hi})", order[lo:hi], w[order[lo:hi]])
    for lo, hi in CAUTIOUS:
        run(f"cautious [{lo},{hi})", corder[lo:hi], w[corder[lo:hi]])
    gen = torch.Generator().manual_seed(3)
    for n in CONTROLS:
        run(f"random-{n}", *random_moves(v0, n, gen))
        run(f"worst-{n}", order[-n:], w[order[-n:]])
    write(model, v0)
    print("variant              pred/img    H CE  H acc |    V CE  V acc |   diff |   kept")
    for r in rows:
        print(f"{r[0]:18s} {r[1]:10.2e} {r[2]:7.4f} {r[3]:6.2f} | {r[4]:7.4f} {r[5]:6.2f} | {r[6]:6.3f} | {r[7]:8d}")
    print(f"wall time {time.time() - t0:.0f}s")


if __name__ == "__main__":
    main()
