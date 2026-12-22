"""P3: lower bound on the model cycles / image of the frozen program for ANY legal static commit order.

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.bound CKPT --cache DIR --lat-d D [--n 100] [--heldout 100] [--order FILE]

Every constraint below is one the cycle model (cycles.list_schedule with supply config C, 2 contexts, RTL write-back latency
D, hw/tb/export_top) enforces for every order, in a weaker form, so the model cycles of every legal order are >= the bound
(checked: check() on the model of an order, every image and tile).  Dropped: the commit order, the 2 activation contexts,
row-buffer slots, the S port, hm bubbles, the pass overhead at pass boundaries, supply stretch beyond the cold-window load,
the params-fetch port (prm_fetch).

Relaxed model, per tile and image (nodes st / ce / ds / de, cycles.FIELDS):
* each hazard pair (tiles_of deps: RAW / WAR / WAW) is an edge  producer field + lat  ->  consumer field  (lat = the RTL
  write-back latency hook of the order exports, on a producer's write-done only); tiles of a pass issue in order (ce -> st);
* array tile: ce >= st + items; ds >= ce, de = ds + drain (pecmp tiles: ds = de = ce);  hm tile: de = ds + drain;
* cold window (supply.py _load_rows): a binary-pass tile first touching virtual rows [vl, vend) of its pass loads them
  through the one map port after its data-ready time: ce >= ready + port cycles + LAT + items;
* resources, on hazard ancestors (always committed earlier) / descendants (later): the array runs one tile at a time, so
  a tile starts after the items of all its ancestors, and all its descendants' items follow its ce; a drained tile
  captures after every earlier drain (shadow, ce >= t_sh) and a drain waits for every earlier drain on its PPU lane unit
  (fused / wide), so the drain cycles of ancestors precede and those of descendants follow.
Longest path (heads) and longest path to the end (tails) over this graph give the critical-path bound.  One-machine
head-tail bounds (Carlier: any job set S needs min head + sum of work + min tail; preemptive-valid) are also taken on the
array (job = items), the shadow, each lane unit and the map port.  Bound = max of all + the final pass overhead (the
model's end = last write + OVH).
"""
import argparse
import sys

import numpy as np

from . import cycles as Cy
from . import order_opt as OO
from . import static_seq as SS
from . import supply as SU



def port_cycles(sup, T):
    """map-port cycles of the virtual rows [vl, vend) each array tile of a binary pass first touches (pass tile order;
    the model loads every row once per pass, through one port), 0 for reused windows and for block 6."""
    cost = np.zeros(len(T), np.int64)
    vl = {}
    for t, d in enumerate(T):
        pi = d["pi"]
        if not d["arr"] or pi not in sup.geo:
            continue
        kind, vend = sup.geo[pi][2], sup.geo[pi][3][d["tp"]][1]
        v0 = vl.get(pi, 0)
        cost[t] = sum(1 if kind[v] == "skip" else -(-SU.ROWL // sup.m) for v in range(v0, vend))
        vl[pi] = max(v0, vend)
    return cost


def machine(r, p, q):
    """Carlier head-tail bound of one machine: max over job sets S = {head >= theta} (with the q-sorted prefixes
    inside) of theta + sum p + min q.  r, p, q: [jobs]."""
    best = 0
    order = np.argsort(-r, kind="stable")
    for k in range(1, len(r) + 1):
        sub = order[:k]
        o = np.argsort(-q[sub], kind="stable")
        best = max(best, int((r[order[k - 1]] + np.cumsum(p[sub][o]) + q[sub][o]).max()))
    return best


def graph(T, latf):
    """edges of the relaxed model, per consumer tile: (producer, producer node, consumer node, extra cycles, hazard edge).  Nodes are the
    cycles.FIELDS names; a hazard pair runs from the producer's field (+ lat on a write-done) to the consumer's st (array
    read) or ds (write / drain read; ce for pecmp tiles, which write at capture); consecutive tiles of a pass issue in
    order on the one array (ce -> next st).  Also the ancestor matrix anc[t, a] (a path a -> t)."""
    E = [[] for _ in T]
    for b, db in enumerate(T):
        for a, fa, fb in db["deps"]:
            tgt = "st" if fb == "ras" else ("ce" if db["u"] == "pecmp" else "ds")
            E[b].append((a, Cy._field(fa, None), tgt, latf(T[a], fb, db) if fa == "wd" else 0, True))
        if b and T[b - 1]["pi"] == db["pi"]:
            E[b].append((b - 1, "ce", "st", 0, False))
    bits = [0] * len(T)
    for b in range(len(T)):
        for a, *_ in E[b]:
            bits[b] |= bits[a] | (1 << a)
    anc = np.array([[(bits[b] >> a) & 1 for a in range(len(T))] for b in range(len(T))], np.int64)
    return E, anc


def bound(prog, st, mk, d):
    """per-image lower bounds {name: [N]} of the model cycles (all legal orders), + the relaxed times for checks."""
    T = OO.tiles(prog)
    n, N = len(T), len(next(iter(st.values())))
    dur, dd = Cy.durations(prog, st, T, SU.NL, SU.NWD)
    sup = SU.Supply(prog, mk, **SS.ET.CFG_C)
    pc = port_cycles(sup, T)
    E, anc = graph(T, SS.hooks(prog, d)[0])
    w_anc, w_desc = anc @ dur.T, anc.T @ dur.T       # array work of all ancestors / descendants of a tile [n, N]
    arr = np.array([x["arr"] for x in T])
    units = np.array([x["u"] for x in T])
    drained = arr & (units != "pecmp")
    same = (units[:, None] == units[None, :]) & (units != "pecmp")[:, None]     # same PPU lane unit
    sh_anc, sh_desc = anc @ (dd * drained), anc.T @ (dd * drained)           # drain cycles of the ancestors / descendants
    ln_anc, ln_desc = (anc * same) @ dd, (anc * same).T @ dd                    # ... on the tile's own lane unit
    top = lambda t, m: V["de"][np.flatnonzero(anc[t] & m)].max(0, initial=0)  # noqa: E731  latest ancestor drain end
    V = {f: np.zeros((n, N), np.int64) for f in Cy.FIELDS}                     # heads (earliest times)
    ready = np.zeros((n, N), np.int64)                                         # data-ready time of a tile (no array order)
    for t, dt in enumerate(T):
        need = {"st": np.zeros(N, np.int64), "ce": np.zeros(N, np.int64), "ds": np.zeros(N, np.int64)}
        for a, f, tgt, x, hazard in E[t]:
            need[tgt] = np.maximum(need[tgt], V[f][a] + x)
            if hazard and tgt == "st":
                ready[t] = np.maximum(ready[t], V[f][a] + x)
        if dt["arr"]:
            ra = np.maximum(need["st"], w_anc[t])         # every ancestor's array interval ends before the tile starts
            ce = ra + dur[:, t]
            if drained[t]:                              # capture after every earlier drain (shadow): ce >= t_sh
                ce = np.maximum(ce, np.maximum(sh_anc[t], top(t, drained)))
            if pc[t]:
                ce = np.maximum(ce, ready[t] + pc[t] + SU.LAT + dur[:, t])
            if dt["u"] == "pecmp":
                ce = np.maximum(ce, need["ce"])
                ds = de = ce
            else:
                ds = np.maximum(np.maximum(ce, need["ds"]), np.maximum(ln_anc[t], top(t, same[t])))   # lane free
                de = ds + dd[t]
            V["st"][t], V["ce"][t], V["ds"][t], V["de"][t] = ra, ce, ds, de
        else:
            rw = np.maximum(np.maximum(need["ds"], w_anc[t]), np.maximum(ln_anc[t], top(t, same[t])))
            V["st"][t] = V["ce"][t] = V["ds"][t] = rw
            V["de"][t] = rw + dd[t]
    succ = [[] for _ in range(n)]
    for b in range(n):
        for a, f, tgt, x, _ in E[b]:
            succ[a].append((b, f, tgt, x))
    Q = {f: np.zeros((n, N), np.int64) for f in Cy.FIELDS}                     # tails (longest path to the end)
    for t in range(n - 1, -1, -1):
        out = {f: np.zeros(N, np.int64) for f in Cy.FIELDS}
        for b, f, tgt, x in succ[t]:
            out[f] = np.maximum(out[f], x + Q[tgt][b])
        if T[t]["arr"] and T[t]["u"] == "pecmp":
            q = np.maximum(np.maximum.reduce(list(out.values())), w_desc[t])
            qst, qce, qds, qde = q + dur[:, t], q, q, q
        else:
            qde = np.maximum(out["de"], np.maximum(sh_desc[t] * drained[t], ln_desc[t]))    # later drains follow
            qds = np.maximum(out["ds"], dd[t] + qde)
            qce = np.maximum(np.maximum(out["ce"], qds), w_desc[t])         # every descendant's array interval follows
            qds = np.maximum(qds, w_desc[t]) if not T[t]["arr"] else qds
            qst = np.maximum(out["st"], dur[:, t] + qce) if T[t]["arr"] else qds
        for f, v in zip(Cy.FIELDS, (qst, qce, qds, qde)):
            Q[f][t] = v
    per = {k: np.zeros(N, np.int64) for k in ("path", "array", "shadow", "lane_fused", "lane_wide", "port")}
    per["path"] = V["de"].max(0) + Cy.OVH
    sets = {"array": arr, "shadow": drained, "lane_fused": units == "fused", "lane_wide": units == "wide",
            "port": pc > 0}
    for img in range(N):
        for k, m in sets.items():
            ix = np.flatnonzero(m)
            if k == "array":
                r, p, q = V["ce"][ix, img] - dur[img, ix], dur[img, ix], Q["ce"][ix, img]
            elif k == "port":
                r, p, q = ready[ix, img], pc[ix], SU.LAT + dur[img, ix] + Q["ce"][ix, img]
            else:
                r, p, q = V["ds"][ix, img], dd[ix], Q["de"][ix, img]
            per[k][img] = machine(r, p, q) + Cy.OVH
    per["bound"] = np.maximum.reduce(list(per.values()))
    per["items"] = dur.sum(1)
    return per, dict(V=V, dur=dur, T=T)


def check(prog, st, mk, d, order, per, aux):
    """the bound and the relaxed times never exceed the model of the order (every image, every tile); returns its per-image
    model cycles."""
    m, tim, _ = OO.evaluate(prog, st, mk, d, order)
    assert (per["bound"] <= m).all(), "bound above the model cycles of the order"
    arr = np.array([x["arr"] for x in aux["T"]])
    for f in Cy.FIELDS:
        ix = arr if f in ("st", "ce") else slice(None)
        assert (aux["V"][f][ix].T <= tim[f][:, ix]).all(), f"relaxed {f} above the model time of the order"
    return m


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--cache", required=True)
    ap.add_argument("--lat-d", type=int, required=True)
    ap.add_argument("--n", type=int, default=100)
    ap.add_argument("--heldout", type=int, default=100)
    ap.add_argument("--order", help="order file: also report its model cycles and check bound <= model on every image")
    a = ap.parse_args()
    tot = a.n + a.heldout
    prog, _, _, st, _, mk = SU.load(a.ckpt, tot, a.cache)
    per, aux = bound(prog, st, mk, a.lat_d)
    for k, v in per.items():
        print(f"{k:11s} val[:{a.n}] {v[:a.n].mean():8.2f}  val[{a.n}:{tot}] {v[a.n:].mean():8.2f}")
    if a.order:
        m = check(prog, st, mk, a.lat_d, OO.read_order(a.order), per, aux)
        print(f"order model val[:{a.n}] {m[:a.n].mean():.2f} val[{a.n}:{tot}] {m[a.n:].mean():.2f}")
        print(f"checks: bound <= model on all {tot} images; relaxed st / ce / ds / de <= model times of the order")
        gap = m[:a.n].mean() - per["bound"][:a.n].mean()
        print(f"gap {gap:.2f} cycles = {100 * gap / m[:a.n].mean():.2f} % of the order's cycles")
    return 0


if __name__ == "__main__":
    sys.exit(main())
