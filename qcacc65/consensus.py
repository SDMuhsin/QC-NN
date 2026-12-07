"""Consensus structure of QC convs: round the time-multiplexed QC structure deliberately instead of letting the
learning-rate decay freeze a random sample of it.

With hard(theta) in the forward, the top-2 selection of most 8x8 blocks changes several times per epoch (the shifts of
a block take turns), so BatchNorm, thresholds and FC adapt to the time average of the structure, and the cosine tail
freezes one sample of it (qcacc65/RESULTS.md).  A Controller owns the forward structure vc of every QC conv:
    training forward = vc, straight-through identity gradient to theta on the live (not yet frozen) blocks
    stored v (eval, BN recalibration, checkpoints) = vc
After every optimiser step the live blocks of vc follow the rule `live`:
    hard    vc = hard(theta)                      (qc18.qcconv; identical to the qc18 forward)
    sticky  vc = hard(theta) with hysteresis: a shift that is in vc with the sign of its theta gets the bonus
            delta * alpha_r on its key |theta|, so it is replaced or dropped only once another shift leads by that margin
consensus(D, tau): per block the two shifts of largest |D| with |D| >= tau, value sign(D): a legal QC block.
Progressive freezing (fz_from <= fz_to, 0-based epochs): at the start of every epoch e in [fz_from, fz_to] the frozen
fraction of every conv is raised to (e - fz_from + 1) / (fz_to - fz_from + 1).  D = mean of vc over the steps of the last
`win` epochs; the live blocks with the smallest rounding error |consensus(D, tau) - D|_1 are frozen at consensus(D, tau)
(their theta is held, so alpha_r of the row does not drift).  fz_from = fz_to: the whole structure in one shot;
fz_from = 0: no step has run yet, the initial structure itself is frozen.
Optimisers, learning rates and schedules are untouched.  All buffers added here are non-persistent: checkpoints keep
the qc18b key set and hold the consensus structure in v.
"""
import torch

from qc18.qcconv import QCConv2d, hard, row_alpha


def consensus(D, tau):
    """D [R, Cb, b] signed duty cycles -> QC coefficients: per block the top-2 |D| that reach tau, value sign(D)."""
    idx = D.abs().sort(dim=-1, descending=True, stable=True).indices[..., :2]
    g = D.gather(-1, idx)
    return torch.zeros_like(D).scatter(-1, idx, torch.sign(g) * (g.abs() >= tau))


def sticky(theta, alpha, vc, delta):
    """hard(theta) (qc18.qcconv, signed) with the key |theta| + delta alpha on the entries of vc whose sign theta keeps."""
    t = theta.detach()
    key = t.abs() + delta * alpha * (vc * torch.sign(t) > 0)
    idx = key.sort(dim=-1, descending=True, stable=True).indices[..., :2]
    keep = key.gather(-1, idx) > alpha / 2
    return torch.zeros_like(t).scatter(-1, idx, keep.to(t.dtype) * torch.sign(t.gather(-1, idx)))


class ConsensusConv(QCConv2d):
    """QCConv2d (signed QC, ste, no relaxation) whose training forward and stored v are the Controller's vc."""

    def coef(self):
        if not self.training:
            return self.v
        th = self.theta
        return self.vc + torch.where(self.fz, torch.zeros_like(th), th - th.detach())

    @torch.no_grad()
    def refresh(self):
        self.v.copy_(self.vc)


class Controller:
    """Module doc.  Driven by the trainer: bind(model) once, epoch_start(ep) before, step() after every optimiser step."""

    def __init__(self, live="hard", delta=0.0, tau=0.5, fz_from=-1, fz_to=-1, win=1):
        assert live in ("hard", "sticky") and 0 < tau <= 1 and win >= 1
        assert live != "sticky" or delta > 0
        assert fz_from == fz_to == -1 or 0 <= fz_from <= fz_to
        self.live, self.delta, self.tau, self.fz_from, self.fz_to, self.win = live, delta, tau, fz_from, fz_to, win
        self.acc = []                                              # per epoch of the window: [n steps, [sum of vc per conv]]

    def bind(self, model):
        self.convs = model.qconvs()
        for c in self.convs:
            assert c.relax == "none" and c.estimator == "ste" and c.homotopy == "none" and not c.frozen and c.signed
            c.register_buffer("vc", c.v.clone(), persistent=False)
            c.register_buffer("fz", torch.zeros(c.v.shape[:2] + (1,), dtype=torch.bool, device=c.v.device), persistent=False)
            c.register_buffer("held", c.theta.detach().clone(), persistent=False)
            c.__class__ = ConsensusConv

    @torch.no_grad()
    def epoch_start(self, ep):
        if self.fz_from <= ep <= self.fz_to:
            n = sum(a[0] for a in self.acc)
            frac = (ep - self.fz_from + 1) / (self.fz_to - self.fz_from + 1)
            for i, c in enumerate(self.convs):
                D = sum(a[1][i] for a in self.acc) / n if n else c.vc
                vq = consensus(D, self.tau)
                err = (vq - D).abs().sum(-1).masked_fill(c.fz[..., 0], float("inf")).flatten()
                k = round(frac * err.numel()) - int(c.fz.sum())
                new = torch.zeros_like(err, dtype=torch.bool)
                new[err.topk(max(k, 0), largest=False).indices] = True
                new = new.view_as(c.fz)
                c.vc.copy_(torch.where(new, vq, c.vc))
                c.held.copy_(torch.where(new, c.theta, c.held))
                c.fz.logical_or_(new)
            tot = sum(c.fz.numel() for c in self.convs)
            print(f"consensus freeze, epoch {ep}: {sum(int(c.fz.sum()) for c in self.convs)} / {tot} blocks frozen, "
                  f"duty of {n} steps, kept entries {sum(int((c.vc != 0).sum()) for c in self.convs)}", flush=True)
        if self.fz_from - self.win <= ep < self.fz_to:
            self.acc = self.acc[-(self.win - 1):] if self.win > 1 else []
            self.acc.append([0, [torch.zeros_like(c.vc) for c in self.convs]])
        else:
            self.acc = []

    @torch.no_grad()
    def step(self):
        for i, c in enumerate(self.convs):
            c.theta.copy_(torch.where(c.fz, c.held, c.theta))
            a = row_alpha(c.theta)
            if self.live == "hard":
                new = hard(c.theta, a, True)
            else:
                new = sticky(c.theta, a, c.vc, self.delta)
            c.vc.copy_(torch.where(c.fz, c.vc, new))
            if self.acc:
                self.acc[-1][1][i] += c.vc
        if self.acc:
            self.acc[-1][0] += 1
