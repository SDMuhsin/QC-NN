"""Exact block moves on the last QC conv of the trained 1-bit QC network (measurement only, train / val splits):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.tail RUN/best.pt [--ng 10000] [--zthr 2] [--blocks 500] [--rounds 3]
                                                          [--per-round 2000]

blocks.7.c2 has no binary activation behind it: its output goes through the per-channel BN scale, the residual add, ReLU,
average pool and the FC.  With the upstream bits fixed, the change of the logits caused by changing one 8x8 block of that conv
is therefore computed EXACTLY (no chaotic amplification of the move), for every image of a set, from cached tensors.  The BN
affine of the conv is kept fixed (no recalibration), the stored v of the conv is edited in memory only and restored at the
end; every modified block is asserted to be a legal QC block (<= 2 nonzeros, all in {-1, 0, 1}).
Sets (augmented once with qc18b.data.augment, fixed for the whole run; seeded):
  G = train[0:ng]          selection set: every acceptance decision is taken on G only,
  H = train[35000:45000]   held-out training images (disjoint from G), never used for a decision,
  V = val (exact images)   never used for a decision.  The test set is never touched.
Two selection criteria, each starting from the original v:
  recipe  the training recipe loss (qc18.train.train_loss: (1 - kd) CE + kd T^2 KL against the dense teacher of the
          checkpoint, kd / T from its args); search = `blocks` random blocks of the conv, each evaluated in all 129 legal
          states (zero, one entry +-1 at one of 8 shifts, two entries +-1 at distinct shifts); the best state is applied.
  CE      plain cross-entropy (kd = 0); search = `rounds` rounds of single moves proposed by the exact first-order gradient
          of the conv (qcacc65.diag.polish.moves: swap / add / drop / flip, top `per-round` blocks of positive predicted
          gain per round), each proposed move applied in turn.
Acceptance rule (both): the mean over G of the per-image change of the selection loss is negative and its paired z-score,
mean / (std / sqrt(ng)), is below -zthr.  The accepted move changes the cached outputs of G, H and V alike, so later
decisions see the earlier ones.
Printed per criterion: blocks tried, blocks with a significantly better state (z < -zthr; recipe: the best state of the
block, CE: the proposed move), moves applied, blocks of the conv that differ from the original, then before -> after of
  G / H / V loss  = mean selection loss (recipe or CE, as the criterion) on G / H / V (V: exact images),
  G / H / V acc   = top-1 accuracy in %,
  V 4 dithered    = CE and accuracy of the full network on val, mean over 4 passes with input dither +-0.01 pixel
                    (qcacc65.diag.polish.evaluate), original vs modified v (confirms the cached evaluation end to end).
"""
import argparse
import time

import torch
import torch.nn.functional as F

import qc18.diag.common as common
from qc.structure import to_matrix
from qc18.qcconv import vset
from qc18.train import train_loss
from qc18b import c100, data
from qc18b.diag.diagnose import build_fp
from qc18b.verify_bin import build

from .polish import evaluate, moves

BLOCK = 7                        # blocks.7.c2
BS, CHUNK = 1000, 2000
SHIFT = lambda dev: (torch.arange(8, device=dev)[None, :] + torch.arange(8, device=dev)[:, None]) % 8   # [s, i] -> (i+s) % 8


class Tail:
    """Cached upstream of blocks.7.c2 for one image set; evaluates block changes of that conv exactly."""

    def __init__(self, model, teacher, x, y):
        self.dev = x.device
        blk = model.blocks[BLOCK]
        bn = blk.c2.bn
        self.g = (bn.weight / torch.sqrt(bn.running_var + bn.eps)).detach()
        self.Wfc, self.bfc = model.fc.weight.detach(), model.fc.bias.detach()
        self.idx = SHIFT(self.dev)
        xb, out, lg, tl = [], [], [], []
        with torch.no_grad():
            hb = (bn.bias - bn.running_mean * self.g).detach()
            for i in range(0, len(x), BS):
                xin = data.prep(x[i:i + BS])
                s = model.blocks[:BLOCK](model.stem(xin))
                b = blk.b2(blk.c1(blk.b1(s)))
                o = self.g.view(1, -1, 1, 1) * blk.c2.conv(b) + hb.view(1, -1, 1, 1) + F.relu(s)
                xb.append(F.pad(b, (1, 1, 1, 1)).half())
                out.append(o.float())
                lg.append(F.relu(o).mean((2, 3)).float() @ self.Wfc.T + self.bfc)
                tl.append(teacher(xin).float())
        self.xb, self.out, self.lg, self.tl, self.y = torch.cat(xb), torch.cat(out).contiguous(), torch.cat(lg), torch.cat(tl), y

    def clone(self):
        new = object.__new__(Tail)
        new.__dict__.update(self.__dict__)
        new.out, new.lg = self.out.clone(), self.lg.clone()
        return new

    @torch.no_grad()
    def delta(self, R, c, dv):
        """dv [K, 8] change of v[R, c] -> new out rows [K, N, 8, 4, 4] and new logits [K, N, 100]."""
        tap, G = divmod(c, 64)
        kh, kw = divmod(tap, 3)
        U = self.xb[:, 8 * G:8 * G + 8, kh:kh + 4, kw:kw + 4].float()[:, self.idx]       # [N, s, i, 4, 4]
        o0 = self.out[:, 8 * R:8 * R + 8]
        o1 = o0[None] + self.g[8 * R:8 * R + 8].view(1, 1, 8, 1, 1) * torch.einsum("ks,nsihw->knihw", dv, U)
        df = (F.relu(o1) - F.relu(o0)[None]).mean((3, 4))                                 # [K, N, 8]
        return o1, self.lg[None] + df @ self.Wfc[:, 8 * R:8 * R + 8].T

    def apply(self, R, c, dv):
        """Make the move dv [8] of block (R, c) part of the cached state."""
        o1, lg1 = self.delta(R, c, dv[None])
        self.out[:, 8 * R:8 * R + 8], self.lg = o1[0], lg1[0]

    @torch.no_grad()
    def grad_v(self, kd, T, R_, C_):
        """exact d(mean selection loss)/dv [R, C, 8] of the conv on the cached set (conv.v layout)."""
        lg = self.lg.clone().requires_grad_(True)
        with torch.enable_grad():
            gl, = torch.autograd.grad(per_image(lg, self, kd, T).mean(), lg)
        gW = torch.zeros(512, 512, 3, 3, device=self.dev)
        for i in range(0, len(lg), CHUNK):
            go = (gl[i:i + CHUNK] @ self.Wfc)[:, :, None, None] * (self.out[i:i + CHUNK] > 0) / 16 * self.g.view(1, -1, 1, 1)
            gW += torch.nn.grad.conv2d_weight(self.xb[i:i + CHUNK, :, 1:5, 1:5].float(), gW.shape, go, padding=1)
        B = to_matrix(gW, 8).reshape(R_, 8, C_, 8).permute(0, 2, 1, 3)
        i8 = torch.arange(8, device=self.dev)
        return B[:, :, i8[None, :], (i8[None, :] + i8[:, None]) % 8].sum(-1)


def per_image(lg, d, kd, T):
    """Selection loss per image for logits [..., N, 100]: (1 - kd) CE + kd T^2 KL(teacher || net) (as train_loss)."""
    ce = -F.log_softmax(lg, -1).gather(-1, d.y.expand(lg.shape[:-1])[..., None]).squeeze(-1)
    if kd == 0:
        return ce
    lt = F.log_softmax(d.tl / T, -1)
    kl = (lt.exp() * (lt - F.log_softmax(lg / T, -1))).sum(-1)
    return (1 - kd) * ce + kd * T * T * kl


def stats(d, kd, T):
    """(mean selection loss, top-1 accuracy %) of a cached set."""
    return per_image(d.lg, d, kd, T).mean().item(), 100 * (d.lg.argmax(1) == d.y).float().mean().item()


def significant(diff):
    """(mean change, paired z-score) of per-image loss changes diff [N]."""
    m = diff.mean()
    return m.item(), (m / (diff.std() / len(diff) ** 0.5 + 1e-12)).item()


def accept(sets, R, c, dv, v, new):
    for d in sets:
        d.apply(R, c, dv)
    v[R, c] = new


@torch.no_grad()
def search_exhaustive(sets, v, V, nblocks, kd, T, zthr, gen):
    """Random blocks, all legal states each, best state applied if significantly better on sets[0] = G."""
    G = sets[0]
    R_, C_ = v.shape[:2]
    tried = better = applied = 0
    for bidx in torch.randperm(R_ * C_, generator=gen)[:nblocks].tolist():
        R, c = divmod(bidx, C_)
        dv = V - v[R, c][None]
        diff = per_image(G.delta(R, c, dv)[1], G, kd, T) - per_image(G.lg, G, kd, T)[None]       # [K, N]
        k = int(diff.mean(1).argmin())
        m, z = significant(diff[k])
        tried += 1
        if m < 0 and z < -zthr:
            better += 1
            applied += 1
            accept(sets, R, c, dv[k], v, V[k])
    return tried, better, applied


@torch.no_grad()
def search_gradient(sets, v, rounds, per_round, kd, T, zthr):
    """Rounds of single moves proposed by the exact first-order gradient, each verified exactly on sets[0] = G."""
    G = sets[0]
    R_, C_ = v.shape[:2]
    tried = better = applied = 0
    for _ in range(rounds):
        gain, w = moves(v.reshape(-1, 8), G.grad_v(kd, T, R_, C_).reshape(-1, 8))
        order = gain.argsort(descending=True)[:per_round]
        for bidx in order[gain[order] > 0].tolist():
            R, c = divmod(bidx, C_)
            dv = w[bidx] - v[R, c]
            diff = per_image(G.delta(R, c, dv[None])[1][0], G, kd, T) - per_image(G.lg, G, kd, T)
            m, z = significant(diff)
            tried += 1
            if m < 0 and z < -zthr:
                better += 1
                applied += 1
                accept(sets, R, c, dv, v, w[bidx])
    return tried, better, applied


def check_cache(model, V, kd, T, x, y):
    """The cached tail reproduces the full network on val (original v)."""
    with torch.no_grad():
        out = torch.cat([model(data.prep(x[i:i + BS])).float() for i in range(0, len(x), BS)])
    assert (out - V.lg).abs().max().item() < 1e-2, "cached tail differs from the full model"
    ref = train_loss(V.lg, y, V.tl, kd, T).item()
    assert abs(ref - per_image(V.lg, V, kd, T).mean().item()) < 1e-4, "per-image loss differs from qc18.train.train_loss"


def run_criterion(label, model, v, v0, base, sets_x, kd, T, args, search):
    """One criterion from the original v: search, then before -> after table; v restored by the caller."""
    t1 = time.time()
    sets = [d.clone() for d in base]
    before = [stats(d, kd, T) for d in sets]
    dith0 = evaluate(model, *sets_x["V"], v.device)[:2]
    tried, better, applied = search(sets, v)
    after = [stats(d, kd, T) for d in sets]
    changed = (v != v0).any(-1)
    assert ((v != 0).sum(-1) <= 2).all() and ((v == 0) | (v.abs() == 1)).all(), "illegal QC block"
    assert (((v[changed] != 0).sum(-1) <= 2).all()), "illegal QC block"
    dith1 = evaluate(model, *sets_x["V"], v.device)[:2]
    print(f"[{label}] selection loss kd={kd:g}; blocks tried {tried}, with a significantly better state {better}, "
          f"moves applied {applied}, blocks changed {changed.sum().item()} of {changed.numel()}  ({time.time() - t1:.0f}s)")
    for n, b, a in zip("GHV", before, after):
        print(f"  {n} loss {b[0]:.4f} -> {a[0]:.4f}   {n} acc {b[1]:.2f} -> {a[1]:.2f}")
    print(f"  V 4 dithered passes: CE {dith0[0]:.4f} -> {dith1[0]:.4f}   acc {dith0[1]:.2f} -> {dith1[1]:.2f}", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--ng", type=int, default=10000)
    ap.add_argument("--zthr", type=float, default=2.0)
    ap.add_argument("--blocks", type=int, default=500)
    ap.add_argument("--rounds", type=int, default=3)
    ap.add_argument("--per-round", type=int, default=2000)
    a = ap.parse_args()
    c100.apply()
    common.prep = data.prep
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev = "cuda"
    torch.manual_seed(0)
    t0 = time.time()
    model, ck = build(a.ckpt, dev)[:2]
    args = ck["args"]
    kd, T = args["kd"], args["kd_t"]
    teacher = build_fp(args["teacher"], dev)[0].eval().requires_grad_(False)
    (xt, yt), (xv, yv) = data.split(dev)
    xg, yg, xh, yh = data.augment(xt[:a.ng]), yt[:a.ng], data.augment(xt[35000:45000]), yt[35000:45000]
    base = [Tail(model, teacher, x, y) for x, y in ((xg, yg), (xh, yh), (xv, yv))]
    check_cache(model, base[2], kd, T, xv, yv)
    v = model.blocks[BLOCK].c2.conv.v
    v0 = v.clone()
    print(f"{a.ckpt}: epoch {ck['epoch']}; G = train[0:{a.ng}] (selection), H = train[35000:45000] (held out), V = val; "
          f"zthr {a.zthr}; cache {time.time() - t0:.0f}s")
    gen = torch.Generator().manual_seed(0)
    V = vset(8, True).to(dev)
    sets_x = {"V": (xv, yv)}
    try:
        run_criterion("recipe", model, v, v0, base, sets_x, kd, T, args,
                      lambda s, v_: search_exhaustive(s, v_, V, a.blocks, kd, T, a.zthr, gen))
        v.copy_(v0)
        run_criterion("CE", model, v, v0, base, sets_x, 0.0, T, args,
                      lambda s, v_: search_gradient(s, v_, a.rounds, a.per_round, 0.0, T, a.zthr))
    finally:
        v.copy_(v0)
    print(f"wall time {time.time() - t0:.0f}s")


if __name__ == "__main__":
    main()
