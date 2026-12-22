"""Host-loaded sequencer tables of the static program (hw/rtl/qb_seq.sv): load-permission entries and params fetch
lists of a commit order, and their capacity counts.  Single producer: hw/tb/export_top2.py writes them, compile/order_opt.py
gates an order on their sizes (LIMIT = the signed-off synthesized sizing, qb_seq.sv header)."""
from . import static_seq as SS

ET = SS.ET                                     # export_top (pack), as static_seq
NR = dict(f=4, w=4, t=1)                       # params bank rows per channel tile of the fused / wide / T2 consumer
PRM_LAT = 3                                    # qb_prm (hw/rtl/qb_seq.sv): row request in x -> staging register valid in x + 3
LIMIT = dict(tiles=616, lt=286, f=156, w=24, t=106, pl0=10, pl1=10)


def consumer(p):
    if p.kind == "bc1":
        return "t"
    return "w" if p.kind in ("wc1", "wsc", "wc2") else "f"


def load_perm(prog, desc, sup, n):
    """per pass entries in commit order; binary positions checked image independent on val[:n]."""
    kof = {e["t"]: e["k"] for e in desc}
    pos = {}
    for img in range(n):
        for le in sup.final[img].log:
            p = prog.passes[le["pi"]]
            if p.inb == 8 and p.kind != "stem":
                continue
            assert pos.setdefault(le["t"], le["pos"]) == le["pos"], "binary load position differs between images"
    lt, lbase, lcnt = [], {}, {}
    for pi, p in enumerate(prog.passes):
        ent = [e for e in desc if e["arr"] and e["pi"] == pi]
        if not ent:
            continue
        i8 = p.inb == 8 and p.kind != "stem"
        dd = []
        for e in ent:
            ps = 0 if i8 else pos[e["t"]]
            if i8 or not dd or ps != dd[-1][0]:
                dd.append((ps, e))
        if not i8:
            assert all(a[0] < b[0] for a, b in zip(dd, dd[1:]))
        lbase[pi], lcnt[pi] = len(lt), len(dd)
        for ps, e in dd:
            r = e["ras"]
            lt.append(ET.pack([(ps, 10), (int(r is not None), 1), (r[0] if r else 0, 10), (r[1] if r else 0, 5),
                               (kof[e["t"]], 16)]))
    return lt, lbase, lcnt


def fetch_lists(prog, desc, rbase):
    fl = dict(f=[], w=[], t=[])
    for e in desc:
        p = prog.passes[e["pi"]]
        c = consumer(p)
        ct = 0 if p.kind == "hm" else e["ct"]
        tag = (ct << 5) | e["pi"]
        base = rbase[e["pi"]] + ct * NR[c]
        L = fl[c]
        if L and L[-1][2] == tag:
            L[-1][0] += 1
        else:
            L.append([1, base, tag])
    out = {}
    for c, L in fl.items():
        assert all(x[0] <= 255 for x in L) and len(L) <= 255, (c, len(L), max(x[0] for x in L))
        out[c] = [ET.pack([(tag, 9), (base, 8), (nu, 8)]) for nu, base, tag in L]
    return out


def capacities(prog, st, order, sup, n, d):
    """program capacity counts of a static order (tiles, load-permission entries, fetch-list sets, per-context pass
    lists) and ok = all within LIMIT."""
    desc, pl = SS.program(prog, st, order, sup, d)
    lt = load_perm(prog, desc, sup, n)[0]
    fl = fetch_lists(prog, desc, {pi: 0 for pi in range(len(prog.passes))})
    c = dict(tiles=len(desc), lt=len(lt), f=len(fl["f"]), w=len(fl["w"]), t=len(fl["t"]), pl0=len(pl[0]), pl1=len(pl[1]))
    c["ok"] = all(c[k] <= v for k, v in LIMIT.items())
    return c
