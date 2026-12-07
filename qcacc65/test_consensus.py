"""Unit tests of qcacc65.consensus (CPU):  CUDA_VISIBLE_DEVICES= python3 -m qcacc65.test_consensus
(a) consensus(): legal QC blocks (<= 2 nonzeros, value sign(D)), threshold tau, ties to the lowest shift;
(b) sticky(): equals hard() for delta 0 and for an empty incumbent, hysteresis / sign / threshold on a hand-made block;
(c) live="hard" Controller + ConsensusConv == plain QCConv2d: bit-identical forward output, theta gradient and stored v
    over 3 simulated optimiser steps (tiny 3-conv stand-in network);
(d) progressive freezing: exact scheduled fractions, consensus of the duty window, frozen blocks unchanged and without
    theta gradient, v of the checkpoint = vc;
(e) bind() leaves the state_dict key set unchanged and every stored v a legal signed QC structure."""
import copy

import torch
import torch.nn as nn
import torch.nn.functional as F

from qc18.qcconv import QCConv2d, hard, row_alpha

from .consensus import Controller, ConsensusConv, consensus, sticky


class Tiny(nn.Module):
    """Stand-in for qc18.model.QCResNet18: three signed b=8 QC convs, conv -> BN -> ReLU."""

    def __init__(self):
        super().__init__()
        self.c1, self.c2, self.c3 = (QCConv2d(8, 16, 3, 1, 1, mode="signed", b=8), QCConv2d(16, 16, 3, 1, 1, mode="signed", b=8),
                                     QCConv2d(16, 16, 1, 1, 0, mode="signed", b=8))
        self.bn1, self.bn2, self.bn3 = nn.BatchNorm2d(16), nn.BatchNorm2d(16), nn.BatchNorm2d(16)
        self.fc = nn.Linear(16, 5)

    def forward(self, x):
        x = F.relu(self.bn1(self.c1(x)))
        x = F.relu(self.bn2(self.c2(x)))
        x = F.relu(self.bn3(self.c3(x)))
        return self.fc(x.mean((2, 3)))

    def qconvs(self):
        return [self.c1, self.c2, self.c3]

    def refresh(self):
        for c in self.qconvs():
            c.refresh()


def make(seed=0):
    torch.manual_seed(seed)
    return Tiny()


def legal(v):
    return bool(((v.abs() <= 1).all() and ((v != 0).sum(-1) <= 2).all() and (v == v.round()).all()))


def test_consensus_legal():
    g = torch.Generator().manual_seed(1)
    D = torch.rand(40, 50, 8, generator=g) * 2 - 1
    for tau in (0.2, 0.5, 1.0):
        v = consensus(D, tau)
        assert legal(v)
        kept = v != 0
        assert (torch.sign(D) * kept == v).all()                          # value sign(D)
        assert (D.abs()[kept] >= tau).all()                               # every kept entry reaches tau
        top = D.abs().sort(-1, descending=True).values
        want = (top[..., :2] >= tau).sum(-1)                              # = number of entries that qualify among the top 2
        assert (kept.sum(-1) == want).all()
    v = consensus(torch.tensor([[[0.6, 0.6, 0.6, -0.6, 0.0, 0.0, 0.0, 0.0]]]), 0.5)   # ties: lowest shifts
    assert v.tolist() == [[[1, 1, 0, 0, 0, 0, 0, 0]]]
    assert consensus(torch.tensor([[[0.5, -0.5, 0.49, 0, 0, 0, 0, 0.]]]), 0.5).tolist() == [[[1, -1, 0, 0, 0, 0, 0, 0]]]  # >= tau
    assert consensus(torch.zeros(1, 1, 8), 0.5).abs().sum() == 0
    print("PASS consensus legality / threshold / ties")


def test_sticky_equals_hard():
    g = torch.Generator().manual_seed(2)
    theta = torch.randn(16, 12, 8, generator=g)
    a = row_alpha(theta)
    h = hard(theta, a, True)
    assert torch.equal(sticky(theta, a, torch.zeros_like(theta), 0.3), h)       # empty incumbents
    for vc in (h, hard(torch.randn(16, 12, 8, generator=g), a, True)):           # delta 0: incumbents irrelevant
        assert torch.equal(sticky(theta, a, vc, 0.0), h)
    assert torch.equal(sticky(theta, a, h, 0.3), h)                              # the incumbent is hard(theta) itself
    print("PASS sticky == hard (delta 0, empty incumbents, self incumbent)")


def test_sticky_hysteresis():
    a = torch.ones(1, 1, 1)
    z = lambda *x: torch.tensor([[list(x) + [0.0] * (4 - len(x))]])
    # incumbent shift 2 vs challenger shift 1: hard picks (0, 1); the bonus keeps shift 2 in
    th, vc = z(1.0, 0.9, 0.85), z(0, 0, 1)
    assert hard(th, a, True).tolist() == [[[1, 1, 0, 0]]]
    assert sticky(th, a, vc, 0.2).tolist() == [[[1, 0, 1, 0]]]                   # 0.85 + 0.2 = 1.05 > 0.9
    assert sticky(th, a, vc, 0.02).tolist() == [[[1, 1, 0, 0]]]                  # margin too small: replaced
    # keep threshold: |theta| in (alpha/2 - delta alpha, alpha/2] stays only as incumbent
    th = z(0.4)
    assert sticky(th, a, z(1), 0.2).tolist() == [[[1, 0, 0, 0]]]                 # 0.4 + 0.2 > 0.5
    assert sticky(th, a, z(1), 0.05).tolist() == [[[0, 0, 0, 0]]]                # 0.45 <= 0.5: dropped
    assert sticky(th, a, z(0), 0.2).tolist() == [[[0, 0, 0, 0]]]                 # no incumbent: no bonus
    # sign: an incumbent of the opposite sign gets no bonus, and the new value has the sign of theta
    assert sticky(th, a, z(-1), 0.2).tolist() == [[[0, 0, 0, 0]]]
    assert sticky(z(0.9), a, z(-1), 0.2).tolist() == [[[1, 0, 0, 0]]]
    assert sticky(z(-0.4), a, z(-1), 0.2).tolist() == [[[-1, 0, 0, 0]]]
    # exact tie after the bonus: the lowest shift wins (stable sort)
    assert sticky(z(0.9, 0.7, 0.7), a, z(0, 0, 1), 0.0).tolist() == [[[1, 1, 0, 0]]]
    assert legal(sticky(torch.randn(8, 8, 8), row_alpha(torch.randn(8, 8, 8)), torch.randn(8, 8, 8).sign(), 0.5))
    print("PASS sticky hysteresis / keep threshold / sign / ties")


def run_steps(model, ctl, xs, G, n, lr=0.3):
    """n simulated training steps (AdamW on theta, SGD on the rest); returns [(out, {theta grads}, {v})] per step."""
    th = [c.theta for c in model.qconvs()]
    rest = [p for p in model.parameters() if all(p is not t for t in th)]
    o1, o2 = torch.optim.AdamW(th, lr=lr, weight_decay=0.0), torch.optim.SGD(rest, lr=0.05)
    rec = []
    model.train()
    for i in range(n):
        out = model(xs[i % len(xs)])
        (out * G).sum().backward()
        rec.append((out.detach().clone(), [c.theta.grad.clone() for c in model.qconvs()]))
        o1.step(), o2.step()
        o1.zero_grad(set_to_none=True), o2.zero_grad(set_to_none=True)
        if ctl is not None:
            ctl.step()
    return rec


def test_hard_live_is_identity():
    ref, new = make(3), make(3)
    ctl = Controller("hard")
    ctl.bind(new)
    assert all(type(c) is ConsensusConv for c in new.qconvs()) and all(type(c) is QCConv2d for c in ref.qconvs())
    g = torch.Generator().manual_seed(4)
    xs = [torch.randn(2, 8, 6, 6, generator=g) for _ in range(3)]
    G = torch.randn(2, 5, generator=g)
    ctl.epoch_start(0)
    ra, rb = run_steps(ref, None, xs, G, 3), run_steps(new, ctl, xs, G, 3)
    flips = 0
    for (oa, ga), (ob, gb) in zip(ra, rb):
        assert torch.equal(oa, ob), "forward differs"
        assert all(torch.equal(p, q) for p, q in zip(ga, gb)), "theta grad differs"
    for ca, cb in zip(ref.qconvs(), new.qconvs()):
        assert torch.equal(ca.theta, cb.theta)
        flips += int((hard(ca.theta, row_alpha(ca.theta), True) != ca.v).any(-1).sum())
        ca.refresh(), cb.refresh()
        assert torch.equal(ca.v, cb.v) and torch.equal(cb.v, cb.vc)             # stored v identical
    assert flips > 0, "lr too small: the test never flipped a block"
    ref.eval(), new.eval()
    assert torch.equal(ref(xs[0]), new(xs[0]))                                    # eval uses v
    print(f"PASS hard live: forward / theta grad / stored v bit-identical over 3 steps ({flips} blocks flipped)")


def test_v_not_hard_theta_at_bind():
    """Documents the init hazard: vc starts from the stored v, so a checkpoint with v != hard(theta) (e.g. a frozen
    or consensus checkpoint passed to --init) makes the first forward differ from the unmodified trainer."""
    m = make(5)
    m.c1.v.copy_(hard(torch.randn_like(m.c1.theta), row_alpha(m.c1.theta), True))
    Controller("hard").bind(m)
    assert not torch.equal(m.c1.vc, hard(m.c1.theta, row_alpha(m.c1.theta), True))
    print("PASS (documents) vc = stored v at bind(), not hard(theta)")


def test_progressive_freezing():
    m = make(6)
    ctl = Controller("hard", tau=0.5, fz_from=1, fz_to=3, win=1)
    ctl.bind(m)
    g = torch.Generator().manual_seed(7)
    xs = [torch.randn(2, 8, 6, 6, generator=g) for _ in range(4)]
    G = torch.randn(2, 5, generator=g)
    sizes = [c.fz.numel() for c in m.qconvs()]
    spe, frozen_at = 4, {}
    duty = None
    for ep in range(5):
        ctl.epoch_start(ep)
        if ep in (1, 2, 3):
            frac = (ep - 1 + 1) / 3
            for c, n in zip(m.qconvs(), sizes):
                assert int(c.fz.sum()) == round(frac * n), (ep, int(c.fz.sum()), n)
        if ep >= 2:                                                              # earlier-frozen blocks stay frozen
            assert all((p[0] & ~c.fz).sum() == 0 for p, c in zip(frozen_at[ep - 1], m.qconvs()))
        frozen_at[ep] = [(c.fz.clone(), c.vc.clone(), c.theta.detach().clone()) for c in m.qconvs()]
        recs = []
        m.train()
        th = [c.theta for c in m.qconvs()]
        o1 = torch.optim.AdamW(th, lr=0.3, weight_decay=0.1)                      # wd on theta of frozen blocks too
        for i in range(spe):
            out = m(xs[i])
            (out * G).sum().backward()
            for j, c in enumerate(m.qconvs()):
                assert (c.theta.grad.view(*c.fz.shape[:2], -1)[c.fz[..., 0]] == 0).all(), "frozen block got a gradient"
            o1.step(), o1.zero_grad(set_to_none=True)
            ctl.step()
            recs.append([c.vc.clone() for c in m.qconvs()])
            for j, c in enumerate(m.qconvs()):
                fz0, vc0, th0 = frozen_at[ep][j]
                assert torch.equal(c.vc[fz0[..., 0]], vc0[fz0[..., 0]]), "frozen vc changed"
                assert torch.equal(c.theta.detach()[fz0[..., 0]], th0[fz0[..., 0]]), "frozen theta not held"
        m.refresh()
        for c in m.qconvs():
            assert torch.equal(c.v, c.vc) and legal(c.v)
        if ep == 0:
            duty = [sum(r[j] for r in recs) / spe for j in range(3)]
        if ep == 1:                                                              # first freeze used D of epoch 0
            for j, c in enumerate(m.qconvs()):
                vq = consensus(duty[j], 0.5)
                fz = frozen_at[1][j][0][..., 0]
                err = (vq - duty[j]).abs().sum(-1)
                assert torch.equal(frozen_at[1][j][1][fz], vq[fz]), "frozen block != consensus(D)"
                assert err[fz].max() <= err[~fz].min() + 1e-6, "not the smallest rounding errors"
    for c in m.qconvs():
        assert c.fz.all()                                                         # epochs >= fz_to: everything frozen
    last = [c.vc.clone() for c in m.qconvs()]
    assert all(torch.equal(a, b[1]) for a, b in zip(last, frozen_at[3])), "structure changed after the last freeze"
    print("PASS progressive freezing: scheduled fractions, D window, frozen vc/theta unchanged, zero theta grad")


def test_freeze_from_zero():
    m = make(8)
    ctl = Controller("hard", fz_from=0, fz_to=0)
    ctl.bind(m)
    v0 = [c.vc.clone() for c in m.qconvs()]
    ctl.epoch_start(0)
    assert all(c.fz.all() for c in m.qconvs())
    assert all(torch.equal(a, c.vc) for a, c in zip(v0, m.qconvs()))             # the initial structure itself
    ctl.epoch_start(1)
    ctl2 = Controller("hard", fz_from=0, fz_to=3)
    m2 = make(8)
    ctl2.bind(m2)
    ctl2.epoch_start(0)
    assert [int(c.fz.sum()) for c in m2.qconvs()] == [round(c.fz.numel() / 4) for c in m2.qconvs()]
    print("PASS fz_from = 0 (initial structure frozen, k = 0 later is a no-op)")


def test_state_dict_keys():
    m, m0 = make(9), make(9)
    k0 = list(m0.state_dict().keys())
    ctl = Controller("hard", fz_from=1, fz_to=2)
    ctl.bind(m)
    assert list(m.state_dict().keys()) == k0
    assert [n for n, _ in m.named_buffers() if n.endswith((".vc", ".fz", ".held"))]       # they exist ...
    sd = m.state_dict()
    assert not any(k.endswith((".vc", ".fz", ".held")) for k in sd)                   # ... but are not saved
    m0.load_state_dict(sd)                                                                   # loads into a plain model
    for c in m.qconvs():
        assert legal(c.v)
    print("PASS bind() keeps the state_dict key set (vc, fz, held non-persistent)")


def test_sticky_run():
    m = make(10)
    ctl = Controller("sticky", delta=0.2, tau=0.5)
    ctl.bind(m)
    g = torch.Generator().manual_seed(11)
    xs = [torch.randn(2, 8, 6, 6, generator=g)]
    run_steps(m, ctl, xs, torch.randn(2, 5, generator=g), 4)
    assert all(legal(c.vc) for c in m.qconvs())
    print("PASS sticky controller keeps vc a legal QC structure")


if __name__ == "__main__":
    for name, f in list(globals().items()):
        if name.startswith("test_"):
            f()
