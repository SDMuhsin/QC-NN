"""P1: program-order optimisation of the static commit order (no RTL change).

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.order_opt CKPT --cache DIR --lat-d D [--n 100] [--heldout 100]
        [--start baseline|FILE] [--seconds S] [--seed N] [--out FILE]

The sequencer (hw/rtl/qb_seq.sv) commits tiles in the static order of the host-loaded program (compile/static_seq.py:
descriptors, next pointers, pass lists, load-permission table, fetch lists all follow that order), so the order is a
compiler choice.  static_seq derives it from the most frequent free list-schedule order; this module hill-climbs it on
the cycle model (compile/cycles.list_schedule with the `order` hook, supply config C, RTL write-back latency D, as
hw/tb/export_top.py) over val[:n] (the fit set) and reports val[n:n + heldout] (held out, never used by the search).

Move: one tile jumps up to MAXJ positions, never across a tile of its own pass (tiles of a pass issue in order).  A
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
import random
import sys
import time

from . import cycles as Cy
from . import static_seq as SS
from . import supply as SU
from . import tables as TB

MAXJ = 14                                                              # largest move length (tile positions)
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


def climb(prog, st, mk, d, order, n, seconds, seed=0, log=None):
    """first-improvement hill climb from `order` on the fit set (images of st; n = their count); returns (order, mean)."""
    T = tiles(prog)
    pi_of = [x["pi"] for x in T]
    per, _, _ = evaluate(prog, st, mk, d, order)
    best = per.mean()
    rnd = random.Random(seed)
    t0 = time.time()
    it = acc = 0
    while time.time() - t0 < seconds:
        it += 1
        i = rnd.randrange(len(order))
        k = rnd.randint(1, MAXJ) * rnd.choice((-1, 1))
        j = i + k
        if j < 0 or j >= len(order):
            continue
        t = order[i]
        lo, hi = (i + 1, j) if k > 0 else (j, i - 1)
        if any(pi_of[order[x]] == pi_of[t] for x in range(lo, hi + 1)):
            continue
        new = list(order)
        new.pop(i)
        new.insert(j, t)
        try:
            validate(prog, new)
            p2, _, sp2 = evaluate(prog, st, mk, d, new)
        except (OrderError, AssertionError):
            continue
        if p2.mean() < best - EPS and TB.capacities(prog, st, new, sp2, n, d)["ok"]:
            order, best, acc = new, p2.mean(), acc + 1
            if log:
                log(f"it {it} acc {acc} mean {best:.2f} t {time.time() - t0:.0f}s")
    if log:
        log(f"done iters {it} accepted {acc} mean {best:.2f}")
    return order, best


def resolve(spec, prog, st, mk, d, n, seconds=600, seed=0, log=None):
    """`--order` value -> order list: a file path, or 'search' (climb from the baseline static order)."""
    if spec == "search":
        base = SS.static_order(prog, st, mk, d)[0]
        return climb(prog, st, mk, d, base, n, seconds, seed, log)[0]
    return read_order(spec)


def gate(prog, st, order, sup, n, d):
    """the export gate: validate + capacities, OrderError on a violation."""
    validate(prog, order)
    c = TB.capacities(prog, st, order, sup, n, d)
    if not c["ok"]:
        raise OrderError(f"program capacity exceeded: {c} vs {TB.LIMIT}")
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
    ap.add_argument("--out", help="write the resulting order file")
    a = ap.parse_args()
    tot = a.n + a.heldout
    fp, _, _, fst, _, fmk = SU.load(a.ckpt, a.n, a.cache)                 # fit set: the only data the climb sees
    prog, _, _, st, _, mk = SU.load(a.ckpt, tot, a.cache)                 # fit + held-out report
    base = SS.static_order(fp, fst, fmk, a.lat_d)[0]
    order = base if a.start == "baseline" else read_order(a.start)
    validate(prog, order)
    if a.seconds:
        order, _ = climb(fp, fst, fmk, a.lat_d, order, a.n, a.seconds, a.seed, lambda s: print(s, flush=True))
    pb, _, _ = evaluate(prog, st, mk, a.lat_d, base)
    pn, _, sup = evaluate(prog, st, mk, a.lat_d, order)
    print(f"baseline order: val[:{a.n}] {pb[:a.n].mean():.2f} val[{a.n}:{tot}] {pb[a.n:].mean():.2f}")
    print(f"order {a.start}: val[:{a.n}] {pn[:a.n].mean():.2f} val[{a.n}:{tot}] {pn[a.n:].mean():.2f}")
    print("capacities", gate(prog, st, order, sup, tot, a.lat_d))
    if a.out:
        write_order(a.out, order)
    return 0


if __name__ == "__main__":
    sys.exit(main())
