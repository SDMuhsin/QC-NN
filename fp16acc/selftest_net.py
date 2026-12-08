"""Tests of the golden network on real VAL images (groups c, d, e, f of fp16acc.selftest).

c: every conv accumulator of the golden = an int64 reference (torch unfold in the model's own (c, kh, kw) order and
   stride / padding, int64 matmul with the model's weights) and = the float64 torch conv of the fx values.
d: per layer, against the torch model in float64 from the SAME rounded inputs (the golden's stored maps): the lane
   with EXACT G, Hf (the float64 BatchNorm fold, evaluated with Python ints by the oracle) is within 0.5 ulp of the
   float64 value; the error of the quantised lane (Gm, GS, H) is reported separately (max ulp per layer).
   The float64 reference follows the torch BasicBlock, not the golden's pass list:
       R = sc(x), A2 = relu(c1(x)), X = relu(c2(A2) + (R if sc else x)), x = the block input.
e: seeded structural mutations of the golden (stride-2 row / column phase, tap order, residual source, ReLU
   placement) must each fail the d check.
f: no saturation and no E = 31 pattern in the image and every stored map.
"""
import copy
import dataclasses
from fractions import Fraction

import numpy as np
import torch
import torch.nn.functional as F

from . import arith, conv, oracle

TOL = 1e-9          # float64 evaluation slack of the reference, in ulp


def value16(bits):
    return torch.from_numpy(np.asarray(bits, np.uint16).view(np.float16).astype(np.float64))


def ulp_err(y_bits, v):
    """|y - v| in ulp(binary16) of v's binade (subnormal ulp 2^-24 below 2^-14)."""
    v = v.numpy()
    e = np.frexp(v)[1] - 1
    ulp = np.ldexp(1.0, np.maximum(e, -14) - 10)
    return np.abs(value16(y_bits).numpy() - v) / ulp


def inputs(golden, tr):
    """Pass name -> source map bits, as the golden read them (replayed from the trace)."""
    maps, out = {"R": tr["img"]}, {}
    for p in golden.passes:
        out[p.name] = maps[p.src]
        maps[p.dst] = tr[p.name]["y"]
    return out


@torch.no_grad()
def references(golden, model64, tr):
    """Layer name -> float64 value of the torch model on the trace's rounded inputs (BasicBlock structure)."""
    mods = dict(model64.convbns())
    run = lambda n, x: mods[n](value16(x)[:, :mods[n].conv.cin])
    ref = {"stem": F.relu(run("stem", tr["img"]))}
    x = tr["stem"]["y"]
    for i, blk in enumerate(model64.blocks):
        p = f"blocks.{i}"
        ref[p + ".c1"] = F.relu(run(p + ".c1", x))
        if blk.sc is not None:
            ref[p + ".sc"] = run(p + ".sc", x)
        r = value16(tr[p + ".sc"]["y"]) if blk.sc is not None else value16(x)
        ref[p + ".c2"] = F.relu(run(p + ".c2", tr[p + ".c1"]["y"]) + r)
        x = tr[p + ".c2"]["y"]
    return ref


def exact_lane(acc, res, g, hf, relu):
    """Lane with exact G, Hf per channel (oracle, Python ints): T = acc Gi + Hi + (fx(r) << K), value T 2^-(24 + K)."""
    fr = np.zeros_like(acc) if res is None else arith.fx(torch.from_numpy(res.astype(np.int64))).numpy()
    out = np.zeros(acc.shape, np.uint16)
    for c in range(acc.shape[1]):
        gf, hfr = Fraction(float(g[c])), Fraction(float(hf[c]))
        k = max(gf.denominator.bit_length() - 1, hfr.denominator.bit_length() - 25, 0)
        gi, hi = int(gf * 2 ** k), int(hfr * 2 ** (24 + k))
        a, f = acc[:, c].ravel().tolist(), fr[:, c].ravel().tolist()
        out[:, c] = np.array([oracle.rne16sat(x * gi + hi + (y << k), 24 + k, relu)[0] for x, y in zip(a, f)],
                             np.uint16).reshape(out[:, c].shape)
    return out


def layer_errors(golden, model64, tr, stop=False):
    """Per layer (exact-lane max ulp, quantised-lane max ulp, quantised values differing from the exact lane,
    quantised-lane max absolute error, values)."""
    ref = references(golden, model64, tr)
    out = {}
    for p in golden.passes:
        t = tr[p.name]
        ye = exact_lane(t["acc"], t["res"], *golden.exact[p.name], t["relu"])
        aerr = (value16(t["y"]) - ref[p.name]).abs().max().item()
        out[p.name] = (float(ulp_err(ye, ref[p.name]).max()), float(ulp_err(t["y"], ref[p.name]).max()),
                       int((ye != t["y"]).sum()), aerr, ye.size)
        if stop and out[p.name][0] > 0.5 + TOL:
            break
    return out


class Ctx:
    """Golden, a float64 copy of the model and traced forwards of the first VAL images (computed once)."""

    def __init__(self, golden, img):
        self.golden, self.img = golden, img
        self.model64 = copy.deepcopy(golden.model).double()
        self.traces = {}

    def trace(self, n):
        if n not in self.traces:
            tr = {}
            self.golden.forward(self.img[:n], trace=tr)
            self.traces[n] = tr
        return self.traces[n]


def test_acc(ctx, n):
    tr = ctx.trace(n)
    mods = dict(ctx.golden.model.convbns())
    src = inputs(ctx.golden, tr)
    bad, worst = [], 0
    for p in ctx.golden.passes:
        cv = mods[p.name].conv
        x = arith.fx(torch.from_numpy(src[p.name].astype(np.int64)))[:, :cv.cin]
        w = cv.get_weight().detach().double()
        cols = F.unfold(x.double(), cv.k, padding=cv.padding, stride=cv.stride).long()
        ref = (w.reshape(cv.cout, -1).long() @ cols).reshape(tr[p.name]["acc"].shape)
        t64 = F.conv2d(x.double(), w, stride=cv.stride, padding=cv.padding).long()
        a = torch.from_numpy(tr[p.name]["acc"])
        worst = max(worst, int(a.abs().max()))
        if not (torch.equal(a, ref) and torch.equal(a, t64)):
            bad.append(p.name)
    return not bad, f"{len(ctx.golden.passes)} convs x {n} images, accumulators = int64 unfold matmul = float64 " \
                    f"conv; max |acc| = 2^{np.log2(worst):.2f}" + (f"; differ: {bad}" if bad else "")


def test_layers(ctx, n):
    err = {}
    for i in range(n):
        tr = {}
        ctx.golden.forward(ctx.img[i:i + 1], trace=tr)
        for k, v in layer_errors(ctx.golden, ctx.model64, tr).items():
            e = err.get(k, (0.0, 0.0, 0, 0.0, 0))
            err[k] = (max(e[0], v[0]), max(e[1], v[1]), e[2] + v[2], max(e[3], v[3]), e[4] + v[4])
    for k, (ee, eq, nd, ea, nv) in err.items():
        print(f"  INFO d {k:<14} exact-lane max {ee:.6f} ulp | quantised (Gm, GS, H): max {eq:8.3f} ulp, "
              f"max abs {ea:.2e}, != exact lane {nd} of {nv}")
    worst = max(v[0] for v in err.values())
    return worst <= 0.5 + TOL, f"{n} images, {len(err)} layers: exact G / Hf lane max {worst:.9f} ulp (bound 0.5); " \
                               f"quantised max {max(v[1] for v in err.values()):.4f} ulp"


def mutations():
    """name -> (conv module attributes to set, pass edit)."""
    ident = lambda p: p.res == "X"
    down = lambda p: p.res == "R"
    edit = lambda cond, **kw: (lambda ps: [dataclasses.replace(p, **kw) if cond(p) else p for p in ps])
    return {"stride_row_phase": ({"STRIDE_PHASE": (1, 0)}, None),
            "stride_col_phase": ({"STRIDE_PHASE": (0, 1)}, None),
            "tap_order_transposed": ({"TAPS": tuple((kh, kw) for kw in range(3) for kh in range(3))}, None),
            "residual_identity_from_A2": ({}, edit(ident, res="A2")),
            "residual_down_none": ({}, edit(down, res=None)),
            "relu_missing_c1": ({}, edit(lambda p: p.name.endswith(".c1"), relu=False)),
            "relu_on_shortcut": ({}, edit(lambda p: p.name.endswith(".sc"), relu=True)),
            "relu_missing_c2": ({}, edit(lambda p: p.name.endswith(".c2"), relu=False)),
            "relu_missing_stem": ({}, edit(lambda p: p.name == "stem", relu=False))}


def test_mutation(ctx, attrs, edit):
    g = ctx.golden
    saved_attrs = {k: getattr(conv, k) for k in attrs}
    saved_passes = g.passes
    try:
        for k, v in attrs.items():
            setattr(conv, k, v)
        if edit:
            g.passes = edit(g.passes)
        tr = {}
        g.forward(ctx.img[:1], trace=tr)
        err = layer_errors(g, ctx.model64, tr, stop=True)
    finally:
        for k, v in saved_attrs.items():
            setattr(conv, k, v)
        g.passes = saved_passes
    fail = {k: v[0] for k, v in err.items() if v[0] > 0.5 + TOL}
    first = next(iter(fail), None)
    return bool(fail), f"detected at {first} (exact-lane error {fail[first]:.1f} ulp)" if fail else "NOT detected"


def test_sat(ctx, n, bs=250):
    c = dict(sat=0, e31=0)
    for i in range(0, n, bs):
        _, ci = ctx.golden.forward(ctx.img[i:i + bs])
        c = {k: c[k] + ci[k] for k in c}
    return c["sat"] == 0 and c["e31"] == 0, f"{n} images: {c['sat']} saturations, {c['e31']} E=31 patterns"


def tests(ctx, n_acc, n_layer, n_sat):
    out = [("c_conv_acc_exact", lambda: test_acc(ctx, n_acc)),
           ("d_layers_vs_float64", lambda: test_layers(ctx, n_layer))]
    out += [(f"e_mutation_{k}", lambda a=a, e=e: test_mutation(ctx, a, e))
            for k, (a, e) in mutations().items()]
    out.append(("f_no_saturation_no_e31", lambda: test_sat(ctx, n_sat)))
    return out
