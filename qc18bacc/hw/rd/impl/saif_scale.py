#!/usr/bin/env python3
"""Rescale the time base of a zero-delay bench SAIF to the implementation clock, for Vivado read_saif (impl/saif.sh).

    python3 saif_scale.py IN.saif OUT.saif PERIOD_NS [--clk clk] [--strip tb_chip/dut]

read_saif takes toggle rates as TC / DURATION in absolute time and the clock period from create_clock; the bench clock (tb_chip: 10 time units)
is not the implementation period.  The bench period is DURATION / cycles, cycles = (TC + 1) // 2 of the DUT's clock net (the first net named
--clk; a window opened on a clock edge counts 2 n - 1 toggles), x TIMESCALE; every T0 / T1 / TX / TZ / TB / DURATION is multiplied by
PERIOD_NS / bench period (a unit change: the toggles per cycle stay; TC and IG are counts and stay).  Checks: the window is a whole number of
bench cycles, every net's scaled T0 + T1 + TX + TZ equals DURATION (rounding), no "(null)" names, balanced parentheses.
Also writes OUT.xnets: "# mean_toggle_per_cycle <t>" (mean over the SAIF nets, NLW_* left out), then "<X fraction> <net>" for every net that
is X for more than half the window (hierarchical names below --strip, as Vivado names them; the unconnected NLW_* pins of the functional
netlist left out); the power step (saif_check.tcl) classifies them against the design and bounds their power.
Prints one line RD_SAIF_SCALE ... (exit 0) or RD_SAIF_FAIL ... (exit 1; OUT is not written).
"""
import argparse
import os
import re
import sys

UNIT_NS = {"s": 1e9, "ms": 1e6, "us": 1e3, "ns": 1.0, "ps": 1e-3, "fs": 1e-6}
NUM = r"(\d+(?:\.\d*)?)"                                  # VCS writes DURATION with decimals (268540000000.00)


def fail(msg):
    print(f"RD_SAIF_FAIL {msg}")
    sys.exit(1)


def x_nets(lines, dur, strip):
    """(X fraction, hierarchical name below the strip path) of the nets X for more than half the window, NLW_* left out;
    also the NLW count of those, the TC sum and the net count (NLW_* left out) for the mean activity."""
    out, nlw, stack, depth, name, tcs, nn = [], 0, [], 0, None, 0, 0
    for ln in lines:
        s = ln.strip()
        m = re.match(r"\(INSTANCE\s+(\S+)", s)
        if m:
            stack.append((m.group(1), depth))
        elif re.match(r"\((?!NET$|PORT$|INSTANCE)\S+$", s):
            name = s[1:]
        elif name is not None:
            t = re.search(r"\(TX\s+" + NUM + r"\)", s)
            if t and float(t.group(1)) > dur / 2:
                if name.startswith("NLW_"):
                    nlw += 1
                else:
                    path = [n for n, _ in stack][len(strip):]
                    out.append((float(t.group(1)) / dur, "/".join(path + [name]).replace("\\", "")))
            c = re.search(r"\(TC\s+(\d+)\)", s)
            if c and not name.startswith("NLW_"):
                tcs += int(c.group(1))
                nn += 1
        q = s.replace("\\(", "").replace("\\)", "")
        depth += q.count("(") - q.count(")")
        while stack and stack[-1][1] >= depth:
            stack.pop()
    return out, nlw, tcs, nn


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("inp")
    ap.add_argument("out")
    ap.add_argument("period", type=float)
    ap.add_argument("--clk", default="clk")
    ap.add_argument("--strip", default="tb_chip/dut")
    a = ap.parse_args()
    if os.path.realpath(a.inp) == os.path.realpath(a.out):
        fail("input and output are the same file")
    with open(a.inp) as f:
        s = f.read()
    m = re.search(r"\(TIMESCALE\s+(\d+)\s*(\w+)\)", s)
    d = re.search(r"\(DURATION\s+" + NUM + r"\)", s)
    c = re.search(r"\(" + re.escape(a.clk) + r"\s+((?:\(\w+\s+[\d.]+\)\s*)+)\)", s)
    if not (m and d and c):
        fail("no TIMESCALE / DURATION / clock net " + a.clk)
    ts, unit, dur = int(m.group(1)), m.group(2), float(d.group(1))
    tc = re.search(r"\(TC\s+(\d+)\)", c.group(1))
    if unit not in UNIT_NS or not tc or int(tc.group(1)) < 2:
        fail(f"timescale {ts} {unit} / clock toggle count unusable")
    tc = int(tc.group(1))
    cycles = (tc + 1) // 2
    bench = dur / cycles                                  # bench period in TIMESCALE units: must be whole
    if abs(bench - round(bench)) > 1e-6 * bench:
        fail(f"window {dur} is not a whole number of bench cycles (clock TC {tc} -> {cycles} cycles)")
    bench_ns = round(bench) * ts * UNIT_NS[unit]
    k = a.period / bench_ns
    if s.count("(") - s.count("\\(") != s.count(")") - s.count("\\)"):
        fail("unbalanced parentheses (truncated SAIF?)")
    if re.search(r"\(null\\?\)", s):
        fail("(null)-named entries")
    xn, nlw, tcs, nn = x_nets(s.split("\n"), dur, [p for p in a.strip.split("/") if p])
    mean = tcs / max(nn, 1) / cycles
    s = re.sub(r"\((T0|T1|TX|TZ|TB|DURATION)\s+" + NUM + r"\)", lambda x: f"({x.group(1)} {round(float(x.group(2)) * k)})", s)
    dur2 = round(dur * k)
    bad = nets = 0
    for x in re.finditer(r"\(T0 (\d+)\)\s*\(T1 (\d+)\)\s*\(TX (\d+)\)(?:\s*\(TZ (\d+)\))?", s):
        nets += 1
        if abs(sum(int(v) for v in x.groups() if v) - dur2) > 2:
            bad += 1
    if bad or not nets:
        fail(f"{bad} of {nets} nets with scaled T0 + T1 + TX + TZ != DURATION")
    xtext = f"# mean_toggle_per_cycle {mean:.6f}\n" + "".join(f"{x:.4f} {n}\n" for x, n in xn)
    for path, text in ((a.out + ".xnets", xtext), (a.out, s)):
        with open(path + ".tmp", "w") as f:
            f.write(text)
        os.replace(path + ".tmp", path)
    print(f"RD_SAIF_SCALE bench period {bench_ns:g} ns -> {a.period:g} ns (x {k:.6g}), window {cycles} cycles, {nets} nets, "
          f"X > 50 %: {len(xn)} (whole window {sum(x >= 0.999 for x, _ in xn)}) + {nlw} NLW unconnected, mean toggles per cycle {mean:.4f}, {a.out}")


if __name__ == "__main__":
    main()
