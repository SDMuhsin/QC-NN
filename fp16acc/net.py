"""Golden network: checkpoint -> lane parameters, ternary matrices and FC -> forward(images) -> integer logits.

Network (QC ResNet-18, qc18.model): maps X, A2, R hold binary16 patterns.  The host writes the image into R
(normalised float32 image rounded to binary16 by numpy float16 (RNE), channels 3 -> 8 padded with +0).
    stem:               X = relu(lane(conv(R)))
    identity block:     A2 = relu(lane(c1(X)));  X = relu(lane(c2(A2), r = X))
    downsampling block: R = lane(sc(X)) (signed), A2 = relu(lane(c1(X))), X = relu(lane(c2(A2), r = R))
    head:               psum + FC on X of the last block (arith.head); host class = argmax_k(logit[k] * fsw[k]).
The forward is an interpreter of that pass list (PASSES order = the hardware's pass order).

Lane parameters per output channel, from the eval-mode BatchNorm in float64:
    G = gamma / sqrt(var + eps), Hf = beta - mean * G   (exact G, Hf: the float64 model)
    GS = 17 - e with G = f 2^e, 1/2 <= |f| < 1; Gm = rint(G 2^GS) (if |Gm| rounds to 2^17: Gm / 2, GS - 1);
    H = rint(Hf 2^24).  Asserted: 2^16 <= |Gm| < 2^17, 0 <= GS <= 40, |H| < 2^31.
FC (one scale per class, the 1-bit flow's rule): fsw[k] = max_c |W[k][c]| / 127, W8 = rint(W / fsw) clamped to
[-127, 127], B[k] = rint(b[k] 16 2^24 / fsw[k]) (|B| < 2^47); logit * fsw / (16 2^24) = W mean(x) + b.
rint = round half to even (torch.round / numpy.rint).
"""
from dataclasses import dataclass

import numpy as np
import torch

from qc18b import data
from qc18b.opcount import load

from . import arith, conv

CIN_PAD_IMG = 8


@dataclass
class Lane:
    """Per-channel lane parameters [C, 1, 1] (int64) of the quantised lane."""
    gm: torch.Tensor
    gs: torch.Tensor
    h: torch.Tensor

    def __call__(self, acc, r, relu):
        return arith.lane(acc, self.gm, self.gs, self.h, r, relu)


@dataclass
class Pass:
    name: str          # conv module name in the checkpoint (stem, blocks.i.c1 / c2 / sc)
    src: str           # map read by the conv
    dst: str           # map written
    res: str | None    # residual map (r) or None
    relu: bool
    stride: int
    codes: np.ndarray  # 8-b block codes [cout / 8, 9 * Cin_pad / 8]
    m: torch.Tensor    # expand(decode(codes)) [cout, 9 * Cin_pad] float64


def fold(cb):
    """ConvBN -> exact (G, Hf) per output channel, float64 numpy."""
    bn = cb.bn
    g = bn.weight.double() / torch.sqrt(bn.running_var.double() + bn.eps)
    return g.detach().numpy(), (bn.bias.double() - bn.running_mean.double() * g).detach().numpy()


def quantise(g, hf):
    """Exact (G, Hf) -> Lane (Gm, GS, H)."""
    _, e = np.frexp(g)
    gs = 17 - e.astype(np.int64)
    gm = np.rint(np.ldexp(g, gs)).astype(np.int64)
    top = np.abs(gm) == arith.GM_HI
    gm, gs = np.where(top, gm // 2, gm), np.where(top, gs - 1, gs)
    h = np.rint(np.ldexp(hf, 24)).astype(np.int64)
    assert ((np.abs(gm) >= arith.GM_LO) & (np.abs(gm) < arith.GM_HI)).all()
    assert ((gs >= 0) & (gs <= arith.GS_MAX)).all(), f"GS {gs.min()} .. {gs.max()} outside 0..40"
    assert (np.abs(h) < arith.H_MAX).all(), "H outside 32 b"
    t = lambda a: torch.as_tensor(a, dtype=torch.int64)[:, None, None]
    return Lane(t(gm), t(gs), t(h))


def passes(model):
    """Pass list in hardware order (stem; per block: sc, c1, c2)."""
    mods = dict(model.convbns())
    out = []

    def add(name, src, dst, res, relu):
        cv = mods[name].conv
        cw = conv.codes(cv)
        m = conv.matrix(cw)
        assert torch.equal(m, conv.model_matrix(cv)), f"{name}: expand(decode(encode)) != the conv's matrix"
        out.append(Pass(name, src, dst, res, relu, cv.stride, cw, m))

    add("stem", "R", "X", None, True)
    for i, blk in enumerate(model.blocks):
        p = f"blocks.{i}"
        if blk.sc is not None:
            add(p + ".sc", "X", "R", None, False)
        add(p + ".c1", "X", "A2", None, True)
        add(p + ".c2", "A2", "X", "R" if blk.sc is not None else "X", True)
    return out


def image(x):
    """uint8 NHWC images -> binary16 patterns [N, 8, 32, 32] int64 (host conversion)."""
    f = data.prep(x.cpu(), torch.float32).contiguous().numpy().astype(np.float16).view(np.uint16)
    out = np.zeros((f.shape[0], CIN_PAD_IMG) + f.shape[2:], np.int64)
    out[:, :f.shape[1]] = f
    return torch.from_numpy(out)


class Golden:
    def __init__(self, ckpt):
        _, self.model = load(ckpt)
        self.passes = passes(self.model)
        mods = dict(self.model.convbns())
        self.exact = {p.name: fold(mods[p.name]) for p in self.passes}
        self.lanes = {n: quantise(*gh) for n, gh in self.exact.items()}
        w = self.model.fc.weight.detach().double()
        b = self.model.fc.bias.detach().double()
        self.fsw = w.abs().amax(1) / 127
        self.w8 = torch.round(w / self.fsw[:, None]).clamp(-127, 127).long()
        self.b = torch.round(b * 16 * 2 ** 24 / self.fsw).long()
        assert int(self.b.abs().max()) < 2 ** 47, "B outside 48 b"

    def forward(self, img, trace=None, lanes=None):
        """img [N, 8, 32, 32] binary16 patterns (int64) -> (logit [N, 100] int64, counts).
        counts: saturations (lane outputs clamped to 0x7BFF) and E = 31 patterns in the image and every stored map.
        trace (dict, optional) receives 'img' (uint16), per pass name dict(acc int64, y uint16, res uint16 or None,
        relu), 'psum' and 'logit' (int64); all maps NCHW.  lanes: replaces self.lanes (same call interface)."""
        lanes = lanes or self.lanes
        maps = {"R": img}
        counts = dict(sat=0, e31=int(arith.is_e31(img).sum()))
        if trace is not None:
            trace["img"] = img.numpy().astype(np.uint16)
        for p in self.passes:
            a = conv.acc(maps[p.src], p.m, p.stride)
            r = maps[p.res] if p.res else None
            y, sat = lanes[p.name](a, r, p.relu)
            counts["sat"] += int(sat.sum())
            counts["e31"] += int(arith.is_e31(y).sum())
            maps[p.dst] = y
            if trace is not None:
                trace[p.name] = dict(acc=a.numpy(), y=y.numpy().astype(np.uint16), relu=p.relu,
                                     res=None if r is None else r.numpy().astype(np.uint16))
        psum, logit = arith.head(maps["X"], self.w8, self.b)
        if trace is not None:
            trace["psum"], trace["logit"] = psum.numpy(), logit.numpy()
        return logit, counts

    def classify(self, logit):
        """Host: argmax_k(logit[k] * fsw[k]) in float64."""
        return (logit.double() * self.fsw).argmax(1)
