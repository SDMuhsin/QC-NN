"""P1: program-order optimisation of the static commit order (no RTL change).

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.order_opt CKPT --cache DIR --lat-d D [--n 100] [--heldout 100]
        [--start baseline|FILE] [--seconds S] [--seed N] [--out FILE]

The sequencer (hw/rtl/qb_seq.sv) commits tiles in the static order of the host-loaded program (compile/static_seq.py:
descriptors, next pointers, pass lists, load-permission table, fetch lists all follow that order), so the order is a
compiler choice.  static_seq derives it from the most frequent free list-schedule order; this module hill-climbs it on
the cycle model (compile/cycles.list_schedule with the `order` hook, supply config C, RTL write-back latency D, as
hw/tb/export_top.py) over val[:n] (the fit set) and reports val[n:n + heldout] (held out, never used by the search).

Move (P1: one tile, P2: a block of <= --maxblock consecutive tiles) jumps up to MAXJ positions, never across a tile of
its own pass (tiles of a pass issue in order).  P2 search options: simulated annealing (--temp) and scoring on a
smaller screen set (--screen N; every new best is confirmed on the fit set).  A
candidate is evaluated only when `validate` accepts it, and accepted only when it lowers the mean by more than EPS and
keeps every program capacity count within tables.LIMIT (the signed-off synthesized sizing).  Every accepted order has been
through list_schedule(check=True): all RAW / WAR / WAW hazard pairs hold on the scheduled times of every fit image.

`validate` (permutation, per-pass order, every hazard predecessor committed earlier) and `gate` (+ tables.capacities)
are the gates the exports use for `--order FILE|search` (hw/tb/export_top2.py, export_top3.py; options: add_order_args).
FILE = one line of space-separated tile indices (prog/order.txt format).  `search` in an exporter climbs on all of its
--n images (the fit set; there is no held-out split inside the exporter, the CLI here reports one).  Deterministic for
a given seed.
"""
import argparse
import math
import random
import sys
import time

from . import cycles as Cy
from . import prm_fetch as PF
from . import static_seq as SS
from . import supply as SU
from . import tables as TB

MAXJ = 14                                                              # largest move length (tile positions)
CHECK_N = 20                                                           # images of the fetch-protocol check in a climb
EPS = 0.004                                                            # least accepted mean gain (cycles / image)


class OrderError(ValueError):
    """the order violates a dependency / pass-order rule or a program capacity."""


def tiles(prog):
    """static tile list of the program, from the cycle model's cache (filled here, as list_schedule does)."""
    key = (id(prog), "tiles")
    if key not in Cy.BASE:
        Cy.BASE[key] = Cy.tiles_of(prog)
    return Cy.BASE[key][0]


def validate(prog, order):
    """raise OrderError unless `order` is a permutation of all tiles in which the tiles of every pass keep their order
    and every hazard predecessor (RAW, WAR, WAW: the `deps` of cycles.tiles_of) is committed earlier."""
    T = tiles(prog)
    if sorted(order) != list(range(len(T))):
        raise OrderError(f"not a permutation of the {len(T)} tiles")
    pos = {t: k for k, t in enumerate(order)}
    last = {}
    for k, t in enumerate(order):
        pi = T[t]["pi"]
        if pi in last and last[pi] > t:
            raise OrderError(f"tile {t} of pass {pi} committed after tile {last[pi]} of the same pass")
        last[pi] = t
        for a, fa, fb in T[t]["deps"]:
            if pos[a] > k:
                raise OrderError(f"tile {t} ({fb}) committed before its hazard predecessor {a} ({fa})")


def evaluate(prog, st, mk, d, order=None, sup=None):
    """per-image cycles, times, supply of the model with the forced static `order` (None: free list schedule)."""
    latf, bubf = SS.hooks(prog, d)
    sup = sup or SU.Supply(prog, mk, **SS.ET.CFG_C)
    try:
        _, per, tim = Cy.list_schedule(prog, st, SU.NL, SU.NWD, ctx=2, sup=sup, check=True, lat=latf, bub=bubf,
                                       order=order)
    except ValueError as e:                          # no free act-supply context for the next pass (> 2 passes in flight)
        raise OrderError(f"order not schedulable with 2 act-supply contexts: {e}") from e
    return per, tim, sup


def add_order_args(ap):
    """the --order options of the exporters (one definition)."""
    ap.add_argument("--order", help="static commit order: a file (prog/order.txt format) or 'search' = climb from the "
                    "baseline order on all --n images (the fit set; no held-out split inside the exporter)")
    ap.add_argument("--order-seconds", type=float, default=600, help="--order search: climb budget")
    ap.add_argument("--order-seed", type=int, default=0, help="--order search: climb seed")


def read_order(path):
    with open(path) as fh:
        return [int(v) for v in fh.read().split()]


def write_order(path, order):
    with open(path, "w") as fh:
        fh.write(" ".join(map(str, order)) + "\n")


def move(order, pi_of, rnd, maxj=MAXJ, maxblock=1):
    """a random neighbour of `order`: a block of 1..maxblock consecutive tiles jumps up to maxj positions, never across
    a tile of a pass it contains (tiles of a pass issue in order).  None when the draw is not applicable."""
    n = len(order)
    L = rnd.randint(1, maxblock)
    i = rnd.randrange(n - L + 1)
    k = rnd.randint(1, maxj) * rnd.choice((-1, 1))
    if i + k < 0 or i + k + L > n:
        return None
    blk = order[i:i + L]
    own = {pi_of[t] for t in blk}
    lo, hi = (i + L, i + L + k) if k > 0 else (i + k, i)
    if any(pi_of[order[x]] in own for x in range(lo, hi)):
        return None
    rest = order[:i] + order[i + L:]
    return rest[:i + k] + blk + rest[i + k:]


class Fit:
    """a program with the images a climb scores on (SU.load results of one checkpoint) and their count."""

    def __init__(self, prog, st, mk, n):
        self.prog, self.st, self.mk, self.n = prog, st, mk, n

    def evaluate(self, d, order):
        return evaluate(self.prog, self.st, self.mk, d, order)

    def capacities(self, d, order, sup):
        return TB.capacities(self.prog, self.st, order, sup, self.n, d)


def climb(fit, d, order, seconds, seed=0, log=None, screen=None, temp=0.0, maxblock=1):
    """search from `order` on the fit set `fit` (a Fit); returns (best order, its fit-set mean).
    Moves: `move` (a block of <= maxblock tiles, <= MAXJ positions).  Acceptance: first improvement (temp = 0) or
    simulated annealing (temp = start temperature in cycles / image, linear to 0 over `seconds`).  With `screen` (a Fit
    on fewer images, same checkpoint) candidates are scored on it (cheaper) and every new screen best is confirmed on
    the fit set (fit mean lower by more than EPS and capacities within TB.LIMIT) before it becomes the result; a
    candidate over capacity on the screen images is never walked to.  The result is always a state that passed the
    fit-set confirmation, every state has been through list_schedule(check=True)."""
    pi_of = [x["pi"] for x in tiles(fit.prog)]
    quick = screen or fit
    best = cur = order
    best_fit = fit.evaluate(d, order)[0].mean()
    best_q = cur_q = best_fit if screen is None else quick.evaluate(d, order)[0].mean()
    rnd = random.Random(seed)
    t0 = time.time()
    it = acc = 0
    while time.time() - t0 < seconds:
        it += 1
        if log and it % 500 == 0:
            log(f"it {it} best {best_fit:.2f} cur(scoring set) {cur_q:.2f} t {time.time() - t0:.0f}s")
        new = move(cur, pi_of, rnd, maxblock=maxblock)
        if new is None:
            continue
        try:
            validate(fit.prog, new)
            pq, tq, sq = quick.evaluate(d, new)
        except (OrderError, AssertionError):
            continue
        dq = pq.mean() - cur_q
        T = temp * max(0.0, 1 - (time.time() - t0) / seconds)
        if not (dq < -EPS or (T > 0 and rnd.random() < math.exp(-dq / T))):
            continue
        if not quick.capacities(d, new, sq)["ok"] or PF.check(quick.prog, new, tq, quick.n, [PF.OFF]):
            continue
        if pq.mean() < best_q - EPS:                      # new best on the scoring set: confirm on the fit set
            pf, tf, sf = fit.evaluate(d, new)
            if (pf.mean() < best_fit - EPS and fit.capacities(d, new, sf)["ok"]
                    and not PF.check(fit.prog, new, tf, min(fit.n, CHECK_N), [PF.OFF])):
                best, best_fit, best_q, acc = new, pf.mean(), pq.mean(), acc + 1
                if log:
                    log(f"it {it} acc {acc} mean {best_fit:.2f} t {time.time() - t0:.0f}s")
            elif T == 0:
                continue
        cur, cur_q = new, pq.mean()
    if log:
        log(f"done iters {it} accepted {acc} mean {best_fit:.2f}")
    return best, best_fit


def resolve(spec, prog, st, mk, d, n, seconds=600, seed=0, log=None):
    """`--order` value -> order list: a file path, or 'search' (climb from the baseline static order)."""
    if spec == "search":
        base = SS.static_order(prog, st, mk, d)[0]
        return climb(Fit(prog, st, mk, n), d, base, seconds, seed, log)[0]
    return read_order(spec)


def gate(prog, st, order, sup, tim, n, d):
    """the export gate: validate + capacities + params-fetch protocol (prm_fetch, all margin offsets, images 0..n-1 of
    the model times of the order), OrderError on a violation."""
    validate(prog, order)
    c = TB.capacities(prog, st, order, sup, n, d)
    if not c["ok"]:
        raise OrderError(f"program capacity exceeded: {c} vs {TB.LIMIT}")
    bad = PF.check(prog, order, tim, n)
    if bad:
        raise OrderError(f"params fetch protocol (qb_prm) violated: {bad[0]}")
    return c


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--cache", required=True)
    ap.add_argument("--lat-d", type=int, required=True)
    ap.add_argument("--n", type=int, default=100, help="fit images val[:n]")
    ap.add_argument("--heldout", type=int, default=100, help="held-out images val[n:n + heldout]")
    ap.add_argument("--start", default="baseline", help="'baseline' (static_seq's order) or an order file")
    ap.add_argument("--seconds", type=float, default=0, help="climb budget (0: evaluate only)")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--screen", type=int, default=0, help="score candidates on val[:screen] only (0: on the fit set)")
    ap.add_argument("--temp", type=float, default=0.0, help="annealing start temperature, cycles / image (0: hill climb)")
    ap.add_argument("--maxblock", type=int, default=1, help="largest block of consecutive tiles one move jumps")
    ap.add_argument("--out", help="write the resulting order file")
    a = ap.parse_args()
    tot = a.n + a.heldout
    fp, _, _, fst, _, fmk = SU.load(a.ckpt, a.n, a.cache)                 # fit set: the only data the climb sees
    prog, _, _, st, _, mk = SU.load(a.ckpt, tot, a.cache)                 # fit + held-out report
    base = SS.static_order(fp, fst, fmk, a.lat_d)[0]
    order = base if a.start == "baseline" else read_order(a.start)
    validate(prog, order)
    if a.seconds:
        screen = None
        if a.screen:
            sp, _, _, sst, _, smk = SU.load(a.ckpt, a.screen, a.cache)
            screen = Fit(sp, sst, smk, a.screen)
        order, _ = climb(Fit(fp, fst, fmk, a.n), a.lat_d, order, a.seconds, a.seed, lambda s: print(s, flush=True),
                         screen, a.temp, a.maxblock)
    pb, _, _ = evaluate(prog, st, mk, a.lat_d, base)
    pn, tn, sup = evaluate(prog, st, mk, a.lat_d, order)
    print(f"baseline order: val[:{a.n}] {pb[:a.n].mean():.2f} val[{a.n}:{tot}] {pb[a.n:].mean():.2f}")
    print(f"order {a.start}: val[:{a.n}] {pn[:a.n].mean():.2f} val[{a.n}:{tot}] {pn[a.n:].mean():.2f}")
    print("capacities", gate(prog, st, order, sup, tn, tot, a.lat_d))
    if a.out:
        write_order(a.out, order)
    return 0


if __name__ == "__main__":
    sys.exit(main())
