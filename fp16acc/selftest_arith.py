"""Tests of the arithmetic primitives (groups a, b of fp16acc.selftest).

a: fast primitives (arith, conv) against the slow references (oracle): every pattern of fx, random lanes over the
   full input formats, and the directed cases (ties on the normal / subnormal grid, the 65520 saturation edge, the
   subnormal / normal boundary, -0, rounding to zero from below, a 1152-term accumulator above 2^50, all 129 legal
   block codes, E = 31 inputs).
b: fx and the lane rounding against numpy float16 wherever IEEE applies.
Each test returns (ok, message).
"""
import numpy as np
import torch

from qc18bacc.compile.program import DEC, decode, encode

from . import arith, conv, oracle

FINITE = [h for h in range(1 << 16) if (h >> 10) & 31 != 31]
UNIT = dict(gm=1 << 16, gs=16, h=0)        # value = acc * 2^-24
T = lambda a: torch.as_tensor(np.asarray(a, dtype=np.int64))


def fast_lane(acc, gm, gs, h, r, relu):
    """Element-wise arith.lane on Python / numpy sequences (r None or patterns)."""
    y, s = arith.lane(T(acc), T(gm), T(gs), T(h), None if r is None else T(r), relu)
    return y.tolist(), s.tolist()


def check_cases(cases, relu=False):
    """cases [(acc, extra, expected bits, expected sat)]: value = acc 2^-(24 + extra) through the fast lane (Gm 2^16,
    GS 16 + extra, H 0) and the oracle; all three must agree."""
    acc = [c[0] for c in cases]
    gs = [16 + c[1] for c in cases]
    y, s = fast_lane(acc, 1 << 16, gs, 0, None, relu)
    bad = []
    for (a, e, want, wsat), yi, si, g in zip(cases, y, s, gs):
        ref = oracle.lane(a, 1 << 16, g, 0, 0, relu)
        if not (yi == want == ref[0] and si == wsat == ref[1]):
            bad.append(f"acc {a} 2^-{24 + e}: fast {yi:#06x}/{si} oracle {ref[0]:#06x}/{ref[1]} "
                       f"want {want:#06x}/{wsat}")
    return not bad, "; ".join(bad[:3]) or f"{len(cases)} cases agree (fast = oracle = expected)"


def both_signs(cases):
    """Signed lane: (acc, e, bits, sat) and its negation (sign bit set, +0 stays +0)."""
    return cases + [(-a, e, b | 0x8000 if b else 0, s) for a, e, b, s in cases]


def test_fx_all():
    h = list(range(1 << 16))
    fast = arith.fx(T(h)).tolist()
    bad = [x for x, f in zip(h, fast) if f != oracle.fx(x)]
    return not bad, f"{len(h)} patterns, {len(bad)} differ" + (f" (first {bad[0]:#06x})" if bad else "")


def random_lanes(n, seed=1):
    rng = np.random.default_rng(seed)
    logu = lambda bits: np.floor(np.exp2(rng.random(n) * bits)).astype(np.int64) - 1
    sgn = lambda: rng.choice([-1, 1], n)
    acc = sgn() * np.minimum(logu(51), (1 << 51) - 1)
    acc[rng.random(n) < 0.02] = (1 << 51) - 1
    acc[rng.random(n) < 0.02] = 0
    gm = sgn() * rng.integers(1 << 16, 1 << 17, n)
    gs = rng.integers(0, 41, n)
    h = sgn() * np.minimum(logu(31), (1 << 31) - 1)
    r = rng.integers(0, 1 << 16, n)
    r[rng.random(n) < 0.1] = 0
    relu = rng.random(n) < 0.5
    return acc, gm, gs, h, r, relu


def test_lane_random(n):
    acc, gm, gs, h, r, relu = random_lanes(n)
    y, s = np.zeros(n, np.int64), np.zeros(n, bool)
    for m, rl in ((relu, True), (~relu, False)):
        yy, ss = arith.lane(T(acc[m]), T(gm[m]), T(gs[m]), T(h[m]), T(r[m]), rl)
        y[m], s[m] = yy.numpy(), ss.numpy()
    bad = 0
    for i in range(n):
        ref = oracle.lane(int(acc[i]), int(gm[i]), int(gs[i]), int(h[i]), int(r[i]), bool(relu[i]))
        bad += ref != (int(y[i]), bool(s[i]))
    e = (y >> 10) & 31
    cov = dict(zero=int((y & 0x7FFF == 0).sum()), subnormal=int(((e == 0) & (y & 0x3FF != 0)).sum()),
               normal=int(((e > 0) & ~s).sum()), saturated=int(s.sum()), E31_r=int((((r >> 10) & 31) == 31).sum()))
    return bad == 0, f"{n} random lanes, {bad} differ from the oracle; outputs {cov}"


def test_tie_normal():
    return check_cases(both_signs([(2 ** 24 + 2 ** 13, 0, 0x3C00, False), (2 ** 24 + 3 * 2 ** 13, 0, 0x3C02, False),
                                   (2 ** 34 + 2 ** 23, 0, 0x6400, False)]))


def test_tie_subnormal():
    return check_cases(both_signs([(5, 1, 0x0002, False), (7, 1, 0x0004, False), (3, 1, 0x0002, False),
                                   (1, 1, 0x0000, False), (2047, 2, 0x0200, False)]))


def test_below_65520():
    return check_cases(both_signs([(65520 * 2 ** 24 - 1, 0, 0x7BFF, False), (65520 * 2 ** 25 - 1, 1, 0x7BFF, False)]))


def test_eq_65520():
    return check_cases(both_signs([(65520 * 2 ** 24, 0, 0x7BFF, True), (65520 * 2 ** 25, 1, 0x7BFF, True)]))


def test_65536():
    return check_cases(both_signs([(65536 * 2 ** 24, 0, 0x7BFF, True), ((1 << 51) - 1, 0, 0x7BFF, True)]))


def test_subnormal_normal_boundary():
    return check_cases(both_signs([(2047, 1, 0x0400, False), (4093, 2, 0x03FF, False), (4095, 2, 0x0400, False),
                                   (1023, 0, 0x03FF, False), (1024, 0, 0x0400, False)]))


def test_neg_zero_input():
    ok = arith.fx(T([0x8000])).item() == 0 == oracle.fx(0x8000)
    for relu in (False, True):
        for a in (0, 1000, -1000):
            y0, _ = fast_lane([a], 1 << 16, 16, 0, [0x8000], relu)
            y1, _ = fast_lane([a], 1 << 16, 16, 0, [0x0000], relu)
            ok &= y0 == y1 == [oracle.lane(a, 1 << 16, 16, 0, 0x8000, relu)[0]]
    y, _ = fast_lane([0], 1 << 16, 16, 0, [0x8000], False)
    return ok and y == [0], "fx(-0) = 0; r = -0 equals r = +0 (acc 0, +/-1000, both modes); 0 + (-0) -> +0"


def test_round_to_zero_from_below():
    ok, msg = check_cases([(-1, 2, 0x0000, False), (-1, 1, 0x0000, False), (-3, 2, 0x8001, False),
                           (-1, 3, 0x0000, False)])
    okr, _ = check_cases([(-1, 2, 0, False), (-3, 2, 0, False), (-(2 ** 30), 0, 0, False)], relu=True)
    y, _ = fast_lane([-5], 1 << 16, 16, 5, None, False)               # exact cancellation acc Gm = -(H << GS)
    yr, _ = fast_lane([-5], 1 << 16, 16, 5, None, True)
    return ok and okr and y == yr == [0], msg + "; relu negatives -> +0; exact cancellation -> +0"


def pe_reference(x, cw):
    """Python-int conv accumulator (zero border, stride 1) via oracle.pe_lane on the 10-b codes: x [C, H, W] ints."""
    c, hh, ww = len(x), len(x[0]), len(x[0][0])
    cb = c // 8
    out = [[[0] * ww for _ in range(hh)] for _ in range(8 * cw.shape[0])]
    for rr in range(cw.shape[0]):
        for tap, (kh, kw) in enumerate(conv.TAPS):
            for g in range(cb):
                pe = int(DEC[cw[rr, tap * cb + g]])
                for i in range(hh):
                    for j in range(ww):
                        yi, xj = i - 1 + kh, j - 1 + kw
                        if 0 <= yi < hh and 0 <= xj < ww:
                            a = [x[8 * g + n][yi][xj] for n in range(8)]
                            for n, v in enumerate(oracle.pe_lane(pe, a)):
                                out[8 * rr + n][i][j] += v
    return out


def test_acc_1152_terms():
    plus2 = int(encode(np.array([1, 1, 0, 0, 0, 0, 0, 0]))[()])
    cw = np.full((1, 9 * 64), plus2, np.uint8)
    rng = np.random.default_rng(2)
    legal = np.flatnonzero(DEC >= 0)
    two = [c for c in legal if sum(1 for t in ((DEC[c] >> 5) & 3, DEC[c] & 3) if t) == 2]
    cases = [(np.full((1, 512, 3, 3), 0x7BFF), cw), (np.full((1, 512, 3, 3), 0xFFFF), cw),
             (rng.choice([0x7BFF, 0xFBFF, 0x7FFF, 0xFFFF], (1, 512, 3, 3)), rng.choice(two, (1, 576)).astype(np.uint8))]
    msgs, ok = [], True
    for x, c in cases:
        a = conv.acc(T(x), conv.matrix(c), 1)[0]
        ref = pe_reference(arith.fx(T(x[0])).tolist(), c)
        ok &= a.tolist() == ref
        msgs.append(f"centre {a[0, 1, 1].item()}")
    big = abs(int(conv.acc(T(cases[0][0]), conv.matrix(cw), 1)[0, 0, 1, 1]))
    ok &= big == 1152 * (2 ** 40 - 2 ** 29) and big > 2 ** 50
    y, s = fast_lane([big, -big], 1 << 16, 0, 0, None, False)
    ok &= y == [0x7BFF, 0xFBFF] and s == [True, True]
    return ok, f"1152 x (2^40 - 2^29) = {big} > 2^50; conv = Python-int PE reference ({', '.join(msgs)}); " \
               f"lane saturates"


def test_codes_129():
    legal = np.flatnonzero(DEC >= 0)
    rng = np.random.default_rng(3)
    ok = len(legal) == 129
    for c in legal:
        coef = decode(np.array([c]))
        ok &= int(encode(coef)[0]) == c and (coef != 0).sum() <= 2
        a = [int(v) for v in rng.integers(-(2 ** 40) + 2 ** 29, 2 ** 40 - 2 ** 29, 8)]
        m = conv.matrix(np.array([[c]], np.uint8)).long()
        ok &= (m @ torch.tensor(a)).tolist() == oracle.pe_lane(int(DEC[c]), a)
    return ok, f"{len(legal)} legal codes of 256; encode(decode) round trip and expand(decode) = PE term semantics"


def test_e31_inputs():
    pats = [s | (31 << 10) | f for s in (0, 0x8000) for f in range(1024)]
    same = arith.fx(T(pats)).tolist() == arith.fx(T([p ^ (1 << 10) for p in pats])).tolist()
    orc = arith.fx(T(pats)).tolist() == [oracle.fx(p) for p in pats]
    rng = np.random.default_rng(4)
    n = 20000
    acc = rng.integers(-(2 ** 40), 2 ** 40, n)
    gs = rng.integers(0, 41, n)
    r = rng.choice(pats, n)
    y, s = fast_lane(acc, 1 << 16, gs, 0, r, False)
    bad = sum((yi, si) != oracle.lane(int(a), 1 << 16, int(g), 0, int(ri), False)
              for a, g, ri, yi, si in zip(acc, gs, r, y, s))
    return same and orc and bad == 0, f"fx(E=31) = fx(E=30) and = oracle for {len(pats)} patterns; {n} lanes with " \
                                      f"E=31 r, {bad} differ"


def test_fx_numpy():
    h = np.array(FINITE, np.uint16)
    want = h.view(np.float16).astype(np.float64)
    got = np.ldexp(arith.fx(T(h.astype(np.int64))).numpy().astype(np.float64), -24)
    bad = int((got != want).sum())
    return bad == 0, f"{len(h)} finite patterns, fx 2^-24 != numpy float16 for {bad}"


def test_roundtrip():
    h = np.array(FINITE, np.int64)
    y, s = arith.lane(arith.fx(T(h)), T(1 << 16), T(16), T(0), None, False)
    want = np.where(h == 0x8000, 0, h)
    bad = int((y.numpy() != want).sum()) + int(s.sum())
    return bad == 0, f"{len(h)} finite patterns: lane(acc = fx(h), Gm 2^16, GS 16, H 0) = h (-0 -> +0); {bad} differ"


def test_rne_numpy(n):
    rng = np.random.default_rng(5)
    acc = rng.choice([-1, 1], n) * (np.floor(np.exp2(rng.random(n) * 51)).astype(np.int64) - 1)
    extra = rng.integers(0, 25, n)
    v = np.ldexp(acc.astype(np.float64), -(24 + extra))                 # exact: |acc| < 2^53
    with np.errstate(over="ignore"):
        ref = v.astype(np.float16).view(np.uint16).astype(np.int64)     # numpy: one RNE rounding
    ref = np.where(ref & 0x7FFF == 0x7C00, ref - 1, ref)                 # overflow: inf -> 0x7BFF / 0xFBFF
    ref = np.where(ref == 0x8000, 0, ref)                                # -0 -> +0
    y, _ = arith.lane(T(acc), T(1 << 16), T(16 + extra), T(0), None, False)
    bad = int((y.numpy() != ref).sum())
    return bad == 0, f"{n} random values acc 2^-(24+e) vs numpy float64 -> float16, {bad} differ " \
                     f"({int((np.abs(v) >= 65520).sum())} overflow, {int((np.abs(v) < 2 ** -14).sum())} subnormal)"


def tests(n_random):
    return [("a_fx_all_patterns", test_fx_all),
            ("a_lane_random", lambda: test_lane_random(n_random)),
            ("a_tie_normal", test_tie_normal),
            ("a_tie_subnormal", test_tie_subnormal),
            ("a_below_65520", test_below_65520),
            ("a_eq_65520_saturates", test_eq_65520),
            ("a_65536_saturates", test_65536),
            ("a_subnormal_normal_boundary", test_subnormal_normal_boundary),
            ("a_neg_zero_input", test_neg_zero_input),
            ("a_round_to_zero_from_below", test_round_to_zero_from_below),
            ("a_acc_1152_terms", test_acc_1152_terms),
            ("a_codes_129", test_codes_129),
            ("a_e31_inputs", test_e31_inputs),
            ("b_fx_numpy", test_fx_numpy),
            ("b_roundtrip_all_finite", test_roundtrip),
            ("b_rne_numpy", lambda: test_rne_numpy(n_random))]
