#!/usr/bin/env python3
"""Worst-path family binning of a Vivado `report_timing` text report (impl/lib.tcl writes rpt/paths200.rpt and rpt/focus200.rpt).

    python3 qc18bacc/hw/rd/impl/fam.py rpt/paths200.rpt [--depth N] [--top 25]

Per path: slack, data path route / logic ns, LUT levels (LUT cells on the path), the largest net fanout on the data path, hard blocks on the path
(RAMB / URAM / DSP, from the cell column) and the destination pin.  A path's family = source family -> destination family, where a cell's
family is its block inside a layer engine (`u_eng/<block>`: win, pe, pg, bcast, bits, tl, bl, lane, col, res, out, ...) or a harness / shell
part (link, obs, stim, rst, top); `--depth N` uses the first N levels of the hierarchical name instead (indices dropped).  Tables: by
block family pair, by instance pair (first hierarchy level), with count, worst slack, mean route / logic ns, mean LUT levels, median of the
per-path max fanout, hard-block paths and the most common destination pin.  Python 3.6 (the build hosts).
"""
import argparse
import collections
import re
import statistics

# (regex on the name below u_eng/, family); first match wins
BLOCK = [(r"^u_win/", "win"), (r"^u_chain/", "pe"), (r"^u_pg/", "pg"), (r"^u_bc_", "bcast"), (r"u_bits/", "bits"), (r"u_tl/", "tl"), (r"u_lq/", "lane"),
         (r"u_lane/|u_rq|u_ln", "lane"), (r"u_bl/", "bl"), (r"u_col/", "col"), (r"u_res/", "res"), (r"u_out/", "out"), (r"u_hm|u_lanes", "lane")]
SHELL = [(r"(^|/)u_(lk|lr|fk)_", "link"), (r"(^|/)u_obs/|(^|/)u_o_", "obs"), (r"(^|/)u_stim/|(^|/)u_st_", "stim"), (r"(^|/)rs(_reg)?(\[|_rep|$)|rst_n", "rst")]
HARD = re.compile(r"\b(RAMB36E2|RAMB18E2|URAM288|DSP48E2|DSP_[A-Z_]+)\b")


def norm(n):
    return re.sub(r"\[\d+\]", "[]", n)


def family(cell, depth):
    if depth:
        return "/".join(norm(cell).split("/")[:depth])
    i = cell.find("/u_eng/")
    if i >= 0:
        sub = cell[i + 7:]
        for rx, f in BLOCK:
            if re.search(rx, sub):
                return f
        return "eng_top"
    for rx, f in SHELL:
        if re.search(rx, cell):
            return f
    return "top"


def inst(cell):
    return norm(cell.split("/")[0]) if "/" in cell else "top"


def parse(txt):
    out = []
    for p in re.split(r"\nSlack \(", txt)[1:]:
        s = re.match(r"(MET|VIOLATED)\)\s*:\s*(-?[\d.]+)ns", p)
        src = re.search(r"Source:\s+(\S+)", p)
        dst = re.search(r"Destination:\s+(\S+)", p)
        dd = re.search(r"Data Path Delay:\s+([\d.]+)ns\s+\(logic ([\d.]+)ns \([\d.]+%\)\s+route ([\d.]+)ns", p)
        lv = re.search(r"Logic Levels:\s+(\d+)\s*(\(([^)]*)\))?", p)
        if not (s and src and dst and dd and lv):
            continue
        luts = sum(int(x) for x in re.findall(r"LUT\d=(\d+)", lv.group(3) or ""))
        sec = re.split(r"\n\s+-{20,}", p)                               # 0 header, 1 source clock, 2 data path, 3 destination clock / setup
        data = sec[2] if len(sec) > 3 else p
        fo = [int(x) for x in re.findall(r"\(fo=(\d+), routed", data)]
        hard = sorted(set(m.group(1) for m in HARD.finditer(data + (sec[3] if len(sec) > 3 else ""))))
        pin = re.sub(r"\[\d+\]", "", dst.group(1).split("/")[-1])
        out.append(dict(slack=float(s.group(2)), logic=float(dd.group(2)), route=float(dd.group(3)), levels=int(lv.group(1)), luts=luts,
                        fo=max(fo) if fo else 0, hard=hard, src=src.group(1), dst=dst.group(1), pin=pin))
    return out


def table(title, rows, key, top):
    g = collections.OrderedDict()
    for r in sorted(rows, key=lambda r: r["slack"]):
        g.setdefault(key(r), []).append(r)
    print("\n%s" % title)
    print("%-34s %4s %8s %7s %7s %5s %6s %5s  %s" % ("family (src -> dst)", "n", "worst", "route", "logic", "LUTs", "fo_med", "hard", "dst pin (top) / hard types"))
    for k, v in sorted(g.items(), key=lambda kv: (-len(kv[1]), kv[1][0]["slack"]))[:top]:
        hard = [r for r in v if r["hard"]]
        types = sorted(set(t for r in hard for t in r["hard"]))
        pin = collections.Counter(r["pin"] for r in v).most_common(1)[0]
        print("%-34s %4d %8.3f %7.2f %7.2f %5.2f %6d %5d  %s %d%s" % (k[:34], len(v), v[0]["slack"], statistics.mean(r["route"] for r in v),
              statistics.mean(r["logic"] for r in v), statistics.mean(r["luts"] for r in v), statistics.median(r["fo"] for r in v), len(hard),
              pin[0], pin[1], (" / " + ",".join(types)) if types else ""))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("rpt")
    ap.add_argument("--depth", type=int, default=0)
    ap.add_argument("--top", type=int, default=25)
    a = ap.parse_args()
    rows = parse(open(a.rpt).read())
    if not rows:
        print("no paths in %s" % a.rpt)
        return
    n = len(rows)
    d = sum(r["route"] + r["logic"] for r in rows)
    print("%s: %d paths, worst %.3f, median %.3f; mean route %.2f / logic %.2f ns (route %.1f %%), mean LUTs %.2f, max fanout median %d max %d, "
          "%d paths with a hard block" % (a.rpt, n, min(r["slack"] for r in rows), statistics.median(r["slack"] for r in rows),
                                          statistics.mean(r["route"] for r in rows), statistics.mean(r["logic"] for r in rows),
                                          100.0 * sum(r["route"] for r in rows) / d, statistics.mean(r["luts"] for r in rows),
                                          statistics.median(r["fo"] for r in rows), max(r["fo"] for r in rows), sum(1 for r in rows if r["hard"])))
    table("by block family", rows, lambda r: "%s -> %s" % (family(r["src"], a.depth), family(r["dst"], a.depth)), a.top)
    table("by instance (first hierarchy level)", rows, lambda r: "%s -> %s" % (inst(r["src"]), inst(r["dst"])), a.top)
    w = min(rows, key=lambda r: r["slack"])
    print("\nworst path: %.3f  %s -> %s" % (w["slack"], w["src"], w["dst"]))


main()
