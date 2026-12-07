"""Occupancy of the QC block states over the epochs of a snapshotted run, and the accuracy of the consensus structure
(measurement only, train / val splits):

    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.diag.consensus RUN [--at 150,160,170,180,190,200] [--win 10,30 | --win 0]

RUN: a qc18b.train_bin run made with --snap 1 (snap/v_epEEE.pt every epoch, snap/ckpt_epEEE.pt at --snap-ckpt).
For every checkpoint epoch E in --at and window W in --win, D = mean of the hard v over the epoch ends E-W+1 .. E
(signed duty cycle of every shift, in [-1, 1]).  W = 0: D = mean over the step snapshots inside epoch E
(snap/steps_epEEE.pt, run made with --snap-steps E), and [0] is printed.
[0] (W = 0) per block over the step snapshots of the epoch: fraction of blocks that never change, mean number of state
    changes and of distinct states per changing block, fraction of changes that return to a state already visited.
[1] occupancy: mean over blocks of the three largest |D| per block, fraction of block entries that are ON in some epoch
    of the window but not in all of them ("moving"), fraction of blocks whose state at E equals the consensus state.
[2] accuracy (val / train[10000:20000], BN statistics re-estimated on train[:10000], all other parameters = checkpoint E):
    snapshot   v = hard v at epoch E (the trained network of that epoch);
    consensus  per block the two shifts of largest |D| with |D| >= TAU (sign of D), TAU in (0.5, 0.25, 0+);
    mean       v = D itself (real-valued time average of the structure; NOT a QC network, diagnostic only).
"""
import argparse
import os

import torch

import qc18.diag.common as common
from qc18.train import accuracy
from qc18b import c100, data
from qc18b.verify_bin import build

TAUS = (0.5, 0.25, 1e-9)


def snaps(snap, E, W):
    """hard-v snapshots (list over time of lists over convs) of window W ending at epoch E; W = 0: the steps of epoch E."""
    if W:
        return [torch.load(os.path.join(snap, f"v_ep{e:03d}.pt")) for e in range(E - W + 1, E + 1)]
    return torch.load(os.path.join(snap, f"steps_ep{E:03d}.pt"))["v"]


def chatter(vs, b=8):
    """(never-changing fraction, changes per changing block, distinct states per changing block, returning fraction)."""
    nblk = same = nch = ndist = nret = 0
    w = 3 ** torch.arange(b)
    for i in range(len(vs[0])):
        code = torch.stack([((v[i].long() + 1) * w).sum(-1) for v in vs]).flatten(1)      # [T, blocks] state id
        ch = code[1:] != code[:-1]
        moving = ch.any(0)
        seen = torch.zeros_like(ch)
        for t in range(1, code.shape[0]):
            seen[t - 1] = (code[:t] == code[t]).any(0) & ch[t - 1]
        srt = code[:, moving].sort(0).values
        nblk += code.shape[1]
        same += int((~moving).sum())
        nch += int(ch.sum())
        ndist += int((srt[1:] != srt[:-1]).sum()) + int(moving.sum())
        nret += int(seen.sum())
    m = max(1, nblk - same)
    return same / nblk, nch / m, ndist / m, nret / max(1, nch)


def duty(vs, dev):
    D = [torch.stack([v[i].float() for v in vs]).mean(0).to(dev) for i in range(len(vs[0]))]
    mov = [(torch.stack([v[i] != 0 for v in vs]).any(0) & ~torch.stack([v[i] != 0 for v in vs]).all(0)) for i in range(len(vs[0]))]
    on = [torch.stack([v[i] != 0 for v in vs]).any(0) for i in range(len(vs[0]))]
    return D, sum(int(m.sum()) for m in mov) / sum(int(o.sum()) for o in on)


def consensus(D, tau):
    out = []
    for d in D:
        idx = d.abs().sort(dim=-1, descending=True, stable=True).indices[..., :2]
        g = d.gather(-1, idx)
        out.append(torch.zeros_like(d).scatter(-1, idx, torch.sign(g) * (g.abs() >= tau)))
    return out


@torch.no_grad()
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--at", default="150,160,170,180,190,200")
    ap.add_argument("--win", default="10,30")
    a = ap.parse_args()
    c100.apply()
    common.prep = data.prep
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    dev, snap = "cuda", os.path.join(a.run, "snap")
    model = build(os.path.join(a.run, "best.pt"), dev)[0]
    (xt, yt), (xv, yv) = data.split(dev)
    xh, yh = xt[10000:20000], yt[10000:20000]

    def ev(vs):
        for c, v in zip(model.qconvs(), vs):
            c.v.copy_(v)
        common.recal_v(model, xt[:10000])
        return 100 * accuracy(model, xv, yv), 100 * accuracy(model, xh, yh), sum(int((v != 0).sum()) for v in vs)

    for E in (int(t) for t in a.at.split(",")):
        ck = torch.load(os.path.join(snap, f"ckpt_ep{E:03d}.pt"), map_location=dev, weights_only=False)
        model.load_state_dict(ck["state"])
        vE = [c.v.clone() for c in model.qconvs()]
        print(f"epoch {E} (logged val {100 * ck['val']:.2f}): snapshot            val %.2f  train %.2f  kept %d" % ev(vE))
        for W in (int(t) for t in a.win.split(",")):
            vs = snaps(snap, E, W)
            if not W:
                print("  [0] steps of the epoch (%d snapshots): never-changing blocks %.3f, changes / changing block %.2f, "
                      "distinct states %.2f, returning changes %.3f" % ((len(vs),) + chatter(vs)))
            D, mov = duty(vs, dev)
            top = torch.cat([d.abs().sort(-1, descending=True).values[..., :3].flatten(0, 1) for d in D]).mean(0).tolist()
            print(f"  window {W:3d}: mean top-3 |D| {top[0]:.2f} {top[1]:.2f} {top[2]:.2f}  moving entries {mov:.3f}")
            print("    mean (not QC):       val %.2f  train %.2f  kept %d" % ev(D))
            for tau in TAUS:
                vc = consensus(D, tau)
                same = sum(int((x == y).all(-1).sum()) for x, y in zip(vc, vE)) / sum(x.shape[0] * x.shape[1] for x in vE)
                print(f"    consensus tau {tau:4.2f}: val %.2f  train %.2f  kept %d" % ev(vc) + f"  blocks equal to snapshot {same:.3f}")


if __name__ == "__main__":
    main()
