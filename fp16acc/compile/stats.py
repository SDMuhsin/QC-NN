"""Workload statistics of one image (head excluded), from the descriptors, the weight memory and the schedule records.

Per pass: groups, active cycles, chunk cycles, laned pixel writes (counted on the records).
MAC counts (weight-determined, image independent):
  ternary MACs   each active term of each block code x 8 lanes x the output pixels of the pass (Hout * Wout);
  non-padding    the same, only for taps whose input pixel (row (1 + s) i + kh - 1, column (1 + s) j + kw - 1 of the
                 output pixel (i, j)) lies inside the input map;
  real-channel   ternary MACs minus the stem's terms on the image's zero channels 3..7 (a term of a block feeds each of
                 its 8 input channels to one lane): the count qc18b.opcount reports as terms (nonzero weights on real
                 input channels x output positions, = the exec MAC of qc18bacc.workload), printed next to it;
  MAC slots      16 PEs x 144 term slots (9 blocks x 2 terms x 8 lanes) x chunk cycles.
qc18bacc.workload itself is not called: it calibrates the 1-bit IntBin network on CUDA; its exec-MAC definition is
qc18b.opcount's term count (qc18.stats.layer_stats), which is imported here.
"""
from qc18.stats import layer_stats
from qc18bacc.compile.pe_code import STATES

from .layout import NCH, unpack_codes
from .schedule import CYCLE, ROWS

SLOTS = 9 * 2 * NCH


def inside(n_out, n_in, s, k):
    """Output positions whose tap offset k (0..2) reads inside 0 .. n_in-1."""
    return sum(0 <= (1 + s) * i + k - 1 < n_in for i in range(n_out))


def pass_stats(d, wgt):
    ho = d.H >> d.stride2
    terms = [0] * 9
    for a in range(d.wbase, d.wbase + d.R * d.G):
        for j, c in enumerate(unpack_codes(wgt[a])):
            terms[j] += len(STATES[c])
    mac = sum(terms) * NCH * ho * ho
    nopad = sum(t * NCH * inside(ho, d.H, d.stride2, j // 3) * inside(ho, d.H, d.stride2, j % 3)
                for j, t in enumerate(terms))
    return dict(terms=sum(terms), mac=mac, nopad=nopad, hout=ho)


def collect(descs, wgt, cmds, names, model, img_channels):
    rows = [dict(name=n, G=d.G, R=d.R, H=d.H, s=d.stride2, groups=0, cycles=0, chunks=0, writes=0, **pass_stats(d, wgt))
            for n, d in zip(names, descs)]
    for cmd in cmds:
        if cmd.kind == CYCLE:
            r = rows[cmd.pas]
            r["cycles"] += 1
            r["chunks"] += cmd.pe_valid
            r["groups"] += cmd.pe_valid and cmd.pe_first
            r["writes"] += cmd.ln_vld
    for r in rows:
        r["slots"] = ROWS * SLOTS * r["chunks"]
        r["real"] = r["mac"] if r["name"] != "stem" else r["terms"] * img_channels * r["hout"] ** 2
    lrows, _ = layer_stats(model, True)
    opc = {x["layer"]: x["nnz"] * x["hw"] for x in lrows}
    for r in rows:
        r["opcount"] = opc[r["name"]]
    return rows


def report(rows):
    tot = {k: sum(r[k] for r in rows) for k in ("groups", "cycles", "chunks", "writes", "mac", "nopad", "real",
                                                   "opcount", "slots")}
    out = ["workload per image, head excluded (MACs: ternary term x lane x output pixel)",
           f"{'pass':<14}{'G':>4}{'R':>4}{'H':>4}{'s':>2}{'groups':>8}{'cycles':>9}{'chunks':>8}{'writes':>8}"
           f"{'MACs':>12}{'non-pad':>12}{'real-ch':>12}{'opcount':>12}{'MAC slots':>13}"]
    for r in rows + [dict(name="total", G="", R="", H="", s="", **tot)]:
        out.append(f"{r['name']:<14}{r['G']:>4}{r['R']:>4}{r['H']:>4}{r['s']:>2}{r['groups']:>8}{r['cycles']:>9}"
                   f"{r['chunks']:>8}{r['writes']:>8}{r['mac']:>12}{r['nopad']:>12}{r['real']:>12}{r['opcount']:>12}"
                   f"{r['slots']:>13}")
    stage = {}
    for r in rows:
        k = "stem" if r["name"] == "stem" else f"stage{int(r['name'].split('.')[1]) // 2 + 1}"
        stage[k] = stage.get(k, 0) + r["cycles"]
    out += [f"active cycles per image {tot['cycles']} = " + " + ".join(f"{k} {v}" for k, v in stage.items()),
            f"ternary MACs {tot['mac']}  non-padding {tot['nopad']}  real-channel {tot['real']}  "
            f"qc18b.opcount terms {tot['opcount']}  MAC slots clocked {tot['slots']}  "
            f"fill {tot['mac'] / tot['slots']:.4f} (non-padding {tot['nopad'] / tot['slots']:.4f})"]
    return out
