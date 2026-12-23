"""QC18B-ACC compiler tests (exit 1 on any failure):

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.test_compile [CKPT ...] [--n 500] [--golden p2 | intbin]

CKPT ...: the checkpoints (E6_s0 / E6_s1 best.pt); none given -> $QC18B_CKPTS (os.pathsep separated), else an error.

--golden p2 (default): every program / dataflow is built from qc18bacc.golden_p2.IntBin2 and compared with IntBin2's
logits; --golden intbin: qc18b.int_bin.IntBin (the v1 / v1.1 results).  "IntBin" below = the selected golden.

1. block-code table: 129 legal states, distinct 10-b PE codes, encode / decode round trip of every state, illegal codes
   rejected.
2. per checkpoint: program.build_program (its asserts: codes -> qc18b M and -> IntBin W8, ACC_W 20
   bound, r <= 17 b (block 6: 19 b), qb_lane_s8 exact on every domain value, lane / threshold widths, buffer sizes);
   dataflow logits == IntBin logits (torch.equal) on val[:n].
3. sensitivity (first checkpoint, val[:100]): the dataflow must NOT match IntBin for a wrong lane shift select (b0.c2
   sel + 1), a wrong 8-b block code (b3.c1, one block) and a missing two's-complement sign plane (stem plane 7 positive).
4. v1.1 (--v 11 programs): program build (fused-lane fit asserts, exhaustive pre-clamp exactness) and dataflow logits ==
   IntBin on val[:n] per checkpoint; v1.1 schedule (NL 256, val[:n]) hazard check + tile replay of val[:4] in the
   scheduled order == IntBin; sensitivity: packed-stem group / plane order swapped, hm pre-clamp lo raised, scheduler
   without the WAR hazards (hazard check and replay must fail), without the drain-read RAW hazards (same).
5. p2 only: idm shift mutants must be detected: one identity block's j flipped (0 <-> -1), and the round-half-up of
   the j = -1 shift replaced by a floor shift.
6. --order-cache DIR: order_opt (P1 / P2) on the first checkpoint, val[:100]: baseline order reproduced; hazard / pass-order /
   permutation / capacity / params-fetch (prm_fetch) violations refused; the committed orders (p2, p3) pass the gate; a
   short hill climb and a screened annealing (block moves) stay within the gates and never worsen the mean.
   prm_fetch: the committed p2 / p3 orders are clean at every offset, results/p2_prm_fail.txt (starves qb_prm) is flagged
   "set not valid at its first use".
7. --order-cache DIR: compile.bound (P3) on the first checkpoint: the lower bound and every relaxed tile time stay below the
   model of the baseline and of the P2 order.
8. per checkpoint (v1.1 program): threshold form of the compare-only passes (binthr): every bc1 channel over every raw sum of the 11-b domain equals the golden compare;
   sensitivity: every threshold one too high and every gain direction flipped must be detected.
"""
import argparse
import copy
import os
import random
import sys
import traceback

import numpy as np
import torch

from . import cycles as Cy
from . import dataflow as D
from . import binthr as TH
from . import bound as BD
from . import order_opt as OO
from . import prm_fetch as PF
from . import program as P
from . import static_seq as SS
from . import tables as TB
from . import supply as SU

CKPTS_ENV = "QC18B_CKPTS"


def order_file(name):
    return os.path.join(P.RESULTS, name)


def gated(prog, st, mk, n, d, order):
    """the export gate on an order, evaluated on its model times (OrderError on a violation); returns the capacities."""
    _, tim, sup = OO.evaluate(prog, st, mk, d, order)
    return OO.gate(prog, st, order, sup, tim, n, d)


def test_codes():
    assert len(P.STATES) == 129 and len(set(P.DEC[:129].tolist())) == 129 and (P.DEC[129:] == -1).all()
    C = np.zeros((129, P.B), np.int64)
    for i, st in enumerate(P.STATES):
        for s, t in st:
            C[i, s] = t
    codes = P.encode(C[None])[0]
    assert np.array_equal(codes, np.arange(129)) and np.array_equal(P.decode(codes), C)
    for bad in (129, 255):
        try:
            P.decode(np.array([bad]))
        except AssertionError:
            continue
        raise AssertionError("illegal code accepted")
    return "codes: 129 states, encode/decode round trip, illegal codes rejected: PASS"


def mismatch(prog, net, val, n=100):
    xv, _ = val
    try:
        lg, _ = D.run(prog, xv[:n])
    except AssertionError:
        return True
    return not torch.equal(lg, net(xv[:n]))


def test_sensitivity(prog, net, val):
    out = []
    m = copy.deepcopy(prog)
    p = next(q for q in m.passes if q.name == "b0.c2")
    p.p["sel"] = (p.p["sel"] + 1).clamp(max=P.NSEL - 1)
    out.append(("b0.c2 sel + 1", mismatch(m, net, val)))
    m = copy.deepcopy(prog)
    p = next(q for q in m.passes if q.name == "b3.c1")
    r, c = np.argwhere(p.codes != 0)[0]
    p.codes[r, c] = 1 if p.codes[r, c] != 1 else 2
    out.append(("b3.c1 one block code", mismatch(m, net, val)))
    orig = D.pe_array

    def nosign(p_, planes, skip, W):
        return orig(p_, [(a, False) for a, _ in planes], skip, W)
    D.pe_array = nosign
    try:
        out.append(("stem plane 7 positive", mismatch(prog, net, val)))
    finally:
        D.pe_array = orig
    bad = [k for k, v in out if not v]
    assert not bad, f"mutants not detected: {bad}"
    return "sensitivity: " + ", ".join(f"{k} detected" for k, _ in out) + ": PASS"


def test_v11_sensitivity(prog, net, val):
    out = []
    g0 = D.GROUP_PLANE
    D.GROUP_PLANE = lambda h, g: 4 * h + (g ^ 1)
    try:
        out.append(("packed stem groups 0/1 swapped", mismatch(prog, net, val)))
    finally:
        D.GROUP_PLANE = g0
    m = copy.deepcopy(prog)
    p = next(q for q in m.passes if q.name == "b6.hm")
    assert p.ppu == "fused"
    p.p["f"]["lo"] = p.p["f"]["lo"] + 64
    out.append(("b6.hm pre-clamp lo + 64", mismatch(m, net, val)))
    bad = [k for k, v in out if not v]
    assert not bad, f"mutants not detected: {bad}"
    return "v1.1 sensitivity: " + ", ".join(f"{k} detected" for k, _ in out) + ": PASS"


def test_p2_sensitivity(prog, net, val):
    out = []
    for p in prog.passes:
        if p.kind == "bc2" and "idm_j" in p.p:
            m = copy.deepcopy(prog)
            q = next(x for x in m.passes if x.name == p.name)
            q.p["idm_j"] = -1 - q.p["idm_j"]
            out.append((f"{p.name} idm j {p.p['idm_j']} -> {q.p['idm_j']}", mismatch(m, net, val)))
    assert any("-> 0" in k for k, _ in out) and any("-> -1" in k for k, _ in out), "need both j values"
    sh0 = P.idm_shift
    P.idm_shift = lambda x, j: x if j == 0 else x >> 1
    try:
        out.append(("idm j = -1 floor instead of round half up", mismatch(prog, net, val)))
    finally:
        P.idm_shift = sh0
    bad = [k for k, v in out if not v]
    assert not bad, f"mutants not detected: {bad}"
    return "p2 sensitivity: " + ", ".join(f"{k} detected" for k, _ in out) + ": PASS"


def test_threshold_lane(prog):
    cases = 0
    for p in (q for q in prog.passes if q.kind == "bc1"):
        c, n, mism = TH.prove(p)
        assert mism == 0, f"{p.name}: {mism} mismatches"
        thr, inv = TH.rows(p)
        x = torch.arange(TH.LO, TH.HI + 1).long()[None, :]
        g = TH.golden(x, torch.as_tensor(p.sgn).long()[:, None], torch.as_tensor(p.p["T"]).long().expand(p.cout)[:, None])
        assert (TH.lane(x, (thr + 1)[:, None], inv[:, None]) != g).any(), f"{p.name}: thresholds + 1 not detected"
        assert (TH.lane(x, thr[:, None], 1 - inv[:, None]) != g).any(), f"{p.name}: flipped direction not detected"
        cases += c * n
    return f"threshold lane (binthr): every bc1 channel x every raw sum of the 11-b domain = golden compare ({cases} cases), + 1 / flipped-direction mutants detected: PASS"


def test_v11_schedule(prog, net, val, st, nrep=4):
    rows, per, tim = Cy.list_schedule(prog, st, 256, check=True)
    Cy.replay_check(prog, net, val, st, 256, nrep)
    T, pairs = Cy.tile_list(prog)
    base = Cy._bufbase(prog)
    xv, _ = val
    res = []
    for drop in ("WAR", "RAW"):
        T2 = [dict(d) for d in T]
        for d in T2:
            d["deps"] = [(a, fa, fb) for a, fa, fb in d["deps"]
                         if not ((drop == "WAR" and fb == "ws" and fa in ("rad", "rdd")) or (drop == "RAW" and fb == "rds"))]
        Cy.BASE[(id(prog), "tiles")] = (T2, pairs)
        v0 = Cy.verify
        try:
            try:
                Cy.list_schedule(prog, {k: v[:1] for k, v in st.items()}, 256, check=True)
                chk = False
            except AssertionError:
                chk = True
            Cy.verify = lambda *a: 0
            _, _, tm = Cy.list_schedule(prog, {k: v[:1] for k, v in st.items()}, 256, check=True)
        finally:
            Cy.verify = v0
            Cy.BASE[(id(prog), "tiles")] = (T, pairs)
        try:
            rep = not torch.equal(D.replay(prog, xv[:1], T2, base, {f: v[0] for f, v in tm.items()}), net(xv[:1]))
        except AssertionError:
            rep = True
        res.append((drop, chk, rep))
    bad = [r for r in res if not (r[1] and r[2])]
    assert not bad, f"hazard mutants not detected: {bad}"
    return (f"{prog.run} v1.1 schedule NL 256: {len(pairs)} hazard pairs hold on val[:{len(per)}], tile replay of "
            f"val[:{nrep}] == golden; scheduler without WAR / drain RAW hazards detected by both: PASS "
            f"({per.mean():.1f} cycles / image)")


def test_order_opt(ck, cache, d=6, n=100):
    """P1 / P2 order_opt: the baseline static order is reproduced and accepted; a hazard-violating, pass-order-violating,
    non-permutation order and an over-capacity program are refused; a short climb never worsens the mean."""
    prog, _, _, st, _, mk = SU.load(ck, n, cache)
    base, per, per2, tim, sup, _ = SS.static_order(prog, st, mk, d)
    OO.validate(prog, base)
    pb, _, _ = OO.evaluate(prog, st, mk, d, base)
    assert np.array_equal(pb, per2), "baseline order not reproduced"
    assert TB.capacities(prog, st, base, sup, n, d)["ok"]
    T = OO.tiles(prog)
    pos = {t: k for k, t in enumerate(base)}
    t = next(t for t in base if any(T[a]["pi"] != T[t]["pi"] for a, _, _ in T[t]["deps"]))
    a = next(a for a, _, _ in T[t]["deps"] if T[a]["pi"] != T[t]["pi"])
    bad = [x for x in base if x != t]
    bad.insert(pos[a], t)                                   # consumer committed before its hazard predecessor
    swap = list(base)
    p0 = next(k for k in range(len(base) - 1) if T[base[k]]["pi"] == T[base[k + 1]]["pi"])
    swap[p0], swap[p0 + 1] = swap[p0 + 1], swap[p0]       # two tiles of one pass out of order
    for name, o in (("hazard", bad), ("pass order", swap), ("permutation", base[:-1])):
        try:
            OO.validate(prog, o)
        except OO.OrderError:
            continue
        raise AssertionError(f"{name}-violating order accepted")
    try:
        OO.evaluate(prog, st, mk, d, bad)
    except (AssertionError, OO.OrderError):                 # the scheduler's own dependency assert / context check
        pass
    else:
        raise AssertionError("model accepted a hazard-violating order")
    lim = dict(TB.LIMIT)
    try:
        TB.LIMIT["tiles"] = len(base) - 1
        OO.gate(prog, st, base, sup, tim, n, d)
        raise AssertionError("over-capacity program accepted")
    except OO.OrderError:
        pass
    finally:
        TB.LIMIT.update(lim)
    fit = OO.Fit(prog, st, mk, n)
    o2, m2 = OO.climb(fit, d, base, 20, seed=1)

    assert m2 <= per2.mean() and gated(prog, st, mk, n, d, o2)["ok"]
    rnd = random.Random(3)                                   # moves: a valid permutation, blocks keep their order
    pi_of = [x["pi"] for x in T]
    mv = [m for m in (OO.move(base, pi_of, rnd, maxblock=4) for _ in range(300)) if m is not None]
    assert mv and all(sorted(m) == sorted(base) for m in mv)
    p8, _, _, st8, _, mk8 = SU.load(ck, 8, cache)
    s2 = OO.Fit(p8, st8, mk8, 8)
    o3, m3 = OO.climb(fit, d, o2, 20, seed=2, screen=s2, temp=1.0, maxblock=3)         # annealing on a screen set
    assert m3 <= m2 and gated(prog, st, mk, n, d, o3)["ok"]
    for name in ("p2_order.txt", "p3_order.txt"):          # the committed orders pass the order gate (hazards, capacities, fetch)
        assert gated(prog, st, mk, n, d, OO.read_order(order_file(name)))["ok"], name
    try:                                                     # P2 bench finding: err 1 (qb_prm starved), logits exact
        gated(prog, st, mk, n, d, OO.read_order(order_file("p2_prm_fail.txt")))
        raise AssertionError("order that starves the params fetch accepted")
    except OO.OrderError:
        pass
    return (f"order_opt: baseline order reproduced ({per2.mean():.2f}); hazard / pass-order / permutation / capacity / params-fetch "
            f"violations refused; 20 s climb {per2.mean():.2f} -> {m2:.2f} within capacity, annealed 20 s -> {m3:.2f}: PASS")


def test_stats_cache(ck, cache, n=8):
    """the dataflow-stats cache keeps splits apart: val[:n] and test[:n] are two entries (a hit on the other split's entry
    would return the wrong images' stats); a repeat of either is served from its own entry, equal to the first run."""
    runs = {}
    for split in P.SPLITS * 2:
        _, _, val, st, correct = Cy.load_stats(ck, 11, n, cache, "p2", split)
        if split in runs:
            assert runs[split][1] == correct and all(np.array_equal(runs[split][0][k], v) for k, v in st.items()), split
        runs[split] = (st, correct, val[0][:n])
    (a, ca, xa), (b, cb, xb) = runs["val"], runs["test"]
    assert not torch.equal(xa, xb), "split ignored: val and test images identical"
    assert any(not np.array_equal(a[k], b[k]) for k in a), "val and test stats identical: one cache entry for both splits"
    return f"stats cache: val[:{n}] and test[:{n}] are separate entries ({ca} / {cb} correct), repeats equal: PASS"


def test_prm_fetch(ck, cache, d=6, n=100):
    """params-fetch emulation (prm_fetch.check, every margin offset, images 0..n-1): clean on the committed p2 / p3 orders,
    flags results/p2_prm_fail.txt (the order whose bench run ended `err 1`); every violation is a tuple of one size."""
    prog, _, _, st, _, mk = SU.load(ck, n, cache)

    def check(name):
        order = OO.read_order(order_file(name))
        return PF.check(prog, order, OO.evaluate(prog, st, mk, d, order)[1], n)

    for name in ("p2_order.txt", "p3_order.txt"):
        assert check(name) == [], name
    bad = check("p2_prm_fail.txt")
    assert bad and bad[0][5] == "set not valid at its first use", bad
    assert all(len(v) == len(bad[0]) for v in bad), bad
    return f"prm_fetch: p2 / p3 orders clean, p2_prm_fail flagged ({bad[0][2]} set {bad[0][3]}: {bad[0][5]}): PASS"


def test_bound(ck, cache, d=6, n=100, k=20):
    """P3 bound: below the model cycles of the baseline and the P2 order on every one of the first k images, relaxed
    tile times below the model times, bound within 25 % of the P2 order (a vacuous bound would pass the first checks)."""
    prog, _, _, st, _, mk = SU.load(ck, n, cache)
    st, mk = {a: v[:k] for a, v in st.items()}, {a: v[:k] for a, v in mk.items()}
    per, aux = BD.bound(prog, st, mk, d)
    base = SS.static_order(prog, st, mk, d)[0]
    m0 = BD.check(prog, st, mk, d, base, per, aux)
    m2 = BD.check(prog, st, mk, d, OO.read_order(order_file("p2_order.txt")), per, aux)
    assert per["bound"].mean() > 0.75 * m2.mean(), "bound vacuous"
    return f"bound: {per['bound'].mean():.1f} <= baseline {m0.mean():.1f}, P2 {m2.mean():.1f} (val[:{k}], every image and tile): PASS"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--order-cache", help="supply cache dir: also run the P1 order_opt test (first checkpoint)")
    ap.add_argument("ckpts", nargs="*", help=f"checkpoints; default ${CKPTS_ENV} (os.pathsep separated)")
    ap.add_argument("--n", type=int, default=500)
    ap.add_argument("--golden", default="p2", choices=P.GOLDENS)
    a = ap.parse_args()
    a.ckpts = a.ckpts or [c for c in os.environ.get(CKPTS_ENV, "").split(os.pathsep) if c]
    if not a.ckpts:
        ap.error(f"no checkpoints: give CKPT arguments or set ${CKPTS_ENV}")
    missing = [c for c in a.ckpts if not os.path.isfile(c)]
    if missing:
        ap.error(f"checkpoint not found: {', '.join(missing)}")
    print(f"golden: {a.golden}", flush=True)
    fails = 0

    def run(name, f, *args):
        nonlocal fails
        try:
            print(f(*args), flush=True)
        except Exception:
            fails += 1
            print(f"FAIL {name}", flush=True)
            traceback.print_exc()

    run("codes", test_codes)
    first = None
    for ck in a.ckpts:
        try:
            prog, net, val = P.build_program(ck, v=1, golden=a.golden)
            print(f"{prog.run}: program build (all bound / exactness / buffer asserts): PASS", flush=True)
            D.run_val(prog, net, val, a.n)
            first = first or (prog, net, val)
        except Exception:
            fails += 1
            print(f"FAIL {ck}", flush=True)
            traceback.print_exc()
    if first:
        run("sensitivity", test_sensitivity, *first)
        if a.golden == "p2":
            run("p2 sensitivity", test_p2_sensitivity, *first)
    first11 = None
    for ck in a.ckpts:
        try:
            prog, net, val = P.build_program(ck, v=11, golden=a.golden)
            print(f"{prog.run}: v1.1 program build (fused-lane fit / exactness asserts): PASS", flush=True)
            st, _ = D.run_val(prog, net, val, a.n)
            run("v11 schedule", test_v11_schedule, prog, net, val, st)
            run("threshold lane", test_threshold_lane, prog)
            first11 = first11 or (prog, net, val)
        except Exception:
            fails += 1
            print(f"FAIL v1.1 {ck}", flush=True)
            traceback.print_exc()
    if first11:
        run("v11 sensitivity", test_v11_sensitivity, *first11)
    if a.order_cache:
        run("order_opt", test_order_opt, a.ckpts[0], a.order_cache)
        run("prm_fetch", test_prm_fetch, a.ckpts[0], a.order_cache)
        run("stats cache", test_stats_cache, a.ckpts[0], a.order_cache)
        run("bound", test_bound, a.ckpts[0], a.order_cache)
    print("ALL PASS" if not fails else f"{fails} FAILED")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
