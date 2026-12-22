"""RD0 rate-matching model of the layer-pipeline architecture B (study, no RTL): per layer PEs, cycles per image, BRAM, LUT.

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.rdpipe CKPT [--t-lo 3600 --t-hi 4600 --step 20] [--ovh-row 2]

Shapes (Hout, Wout, cout, cinp, nchunk, inb, nnz, kind, stride) come from the program (program.build_program), never copied.
Model.  One PE = one pixel x 8 output channels x one chunk per cycle (hw leaf `lpe`: 576 slots).  A layer has U = (cout / 8) x nchunk
work units per pixel; n PEs take ceil(U / n) cycles per pixel, x the bit-plane count of int8 inputs (data dependent, measured
means below).  Cycles per image = Hout x Wout x ceil(U / n) x planes + OVH_ROW x Hout (row turn-around, [E]).  The pipeline
interval is the maximum over layers.  For a target interval T every layer gets the smallest n meeting T; the sweep prints the
interval actually reached, the PE total, LUT and FOM = f / interval / LUT (f = 142.857 MHz).
Labels: [M] measured (file), [E] estimate / assumption.
"""
import argparse
import math
import sys

from . import program as PG

F_MHZ = 142.857
PLANES = dict(stem=7.866, wc1=4.335, wsc=4.335, wc2=4.551)      # [M] results/workload_E6_s0.txt sec. 3 (planes / word, zero-plane skip)
LUT_PE_BIN = 2029            # [M] rd0 m26 / m48: lpe (KB 36, 11-b accumulator) per PE in a routed 104 / 192 PE context
INT8_FACTOR = 1.20           # [E, assumption] int8 PE (20-b accumulator, plane shift, sign plane) vs the binary leaf; not measured
LUT_LANE_BIN = 150           # [E] binary requant lane (m0: fused lane 199 LUT incl. residual; DSP multiplier)
LUT_LANE_WIDE = 359          # [M, derived] m0: qbcw_lane 11,496 LUT / 32 lanes
LUT_STEM_PER_NZ = 16         # [E] hardwired int8 stem: 8 bit-adds per nonzero term x 2 for the accumulation tree
LUT_SEQ_LAYER = 1750         # [E] per layer engine: sequencer + code / param address 750, window former (padding gate, stride phase) 1,000
LUT_PER_B36 = 30             # [E] address / enable logic per BRAM36 of FIFO, line buffer and skip stores
LUT_HEAD, LUT_GLUE = 11000, 6000   # [M m0 head 11,004] / [E] glue
CODE_BITS = 360              # 36 bytes x 10-b decoded code per PE-cycle (leaf)
B36_W, B36_D, B36_BITS = 72, 512, 36864
FF_LB_MAX = 16384            # [E] line buffers up to this many bits stay in FF / SRL
CAP = dict(B36=2112, URAM=352, DSP=1320, CLB=128700)   # [M] rd0 m48 rpt/route_util.rpt (xcvu23p)
SKIP_ROWS = 5                # [E] rows of the residual stream held between block input and c2 output


def b36(width, depth):
    return math.ceil(width / B36_W) * math.ceil(depth / B36_D)


class Layer:
    def __init__(self, p):
        self.p = p
        self.name = p.name
        self.units = (p.cout // 8) * p.nchunk
        self.planes = PLANES.get(p.kind, 1.0) if p.inb > 1 else 1.0
        self.npix = p.Hout * p.Wout

    def cycles(self, n, ovh):
        return self.npix * math.ceil(self.units / n) * self.planes + ovh * self.p.Hout

    def n_for(self, T, ovh):
        for n in range(1, self.units + 1):
            if self.cycles(n, ovh) <= T:
                return n
        return None


def conv_layers(prog):
    return [Layer(p) for p in prog.passes if p.k and p.kind != "stem"]


def lb_b36(p):
    """line buffer of the input map of a conv pass: (k - 1) rows + k px of cin x inb bits; BRAM when larger than FF_LB_MAX bits."""
    width = p.cinp * p.inb
    depth = (p.k - 1) * p.Win + p.k
    return 0 if width * depth <= FF_LB_MAX else b36(width, depth)


def skip_b36(p, cyc_px):
    """residual stream held SKIP_ROWS rows (17 b, 19 b block 6) between block input and c2 output; bandwidth: cout x bits per pixel
    over the cycles per pixel of the layer."""
    bits = 19 if p.block == 6 else 17
    cap = math.ceil(SKIP_ROWS * p.Wout * p.cout * bits / B36_BITS)
    bw = math.ceil(p.cout * bits / max(cyc_px, 1) / B36_W)
    return max(cap, bw)


def plan(prog, T, ovh):
    rows, tot = [], dict(pe=0, lut=0.0, b36=0, ff_lb=0, lanes=0, dsp=0)
    ivl = 0.0
    for L in conv_layers(prog):
        p = L.p
        n = L.n_for(T, ovh)
        if n is None:
            return None
        cyc = L.cycles(n, ovh)
        ivl = max(ivl, cyc)
        i8 = p.inb > 1
        lut_pe = n * LUT_PE_BIN * (INT8_FACTOR if i8 else 1.0)
        outs = L.npix * p.cout
        lanes = math.ceil(outs / cyc)
        lut_l = lanes * (LUT_LANE_WIDE if i8 else LUT_LANE_BIN)
        depth_rows = math.ceil(L.units / n)                       # code rows per PE
        b_code = n * (CODE_BITS // B36_W) * math.ceil(depth_rows / B36_D)
        b_lb = lb_b36(p)
        b_fifo = b36(p.cout, p.Wout) if p.Wout * p.cout > FF_LB_MAX else 0   # one output row between engines: FF / SRL or BRAM
        b_skip = skip_b36(p, cyc / L.npix) if p.kind in ("bc2", "wc2") else 0
        lut = lut_pe + lut_l + LUT_SEQ_LAYER + LUT_PER_B36 * (b_lb + b_fifo + b_skip)
        rows.append((p.name, L.units, L.planes, n, cyc, L.npix * L.units * L.planes / n, lut, b_code, b_lb, b_fifo, b_skip, lanes))
        tot["pe"] += n
        tot["lut"] += lut
        tot["b36"] += b_code + b_lb + b_fifo + b_skip
        tot["lanes"] += lanes
        tot["lut_pe"] = tot.get("lut_pe", 0) + lut_pe
        tot["lut_lane"] = tot.get("lut_lane", 0) + lut_l
        tot["dsp"] += lanes
    stem = [p for p in prog.passes if p.kind == "stem"][0]
    lut_stem = stem.nnz * LUT_STEM_PER_NZ
    tot["lut"] += lut_stem + LUT_HEAD + LUT_GLUE
    tot["b36"] += 2                                              # image buffer (3 x 32 x 32 x 8 b)
    return rows, tot, ivl, lut_stem


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--t-lo", type=int, default=3600)
    ap.add_argument("--t-hi", type=int, default=4600)
    ap.add_argument("--step", type=int, default=20)
    ap.add_argument("--ovh-row", type=float, default=2.0)
    ap.add_argument("--stall", type=float, default=0.05, help="[E] pipeline stall / rate-jitter margin on the interval (FIFO imbalance, zero-plane variance of block 6)")
    a = ap.parse_args()
    prog, _, _ = PG.build_program(a.ckpt)
    layers = conv_layers(prog)
    work = sum(L.npix * L.units * L.planes for L in layers)
    print(f"conv PE-cycles / image {work:,.0f} (planes included, stem hardwired excluded): ideal PEs at T=3628: {work / 3628:.1f}")
    print("T_target interval  PEs   LUT(k)  B36   FOM   (interval = max layer cycles)")
    best = None
    for T in range(a.t_lo, a.t_hi + 1, a.step):
        r = plan(prog, T, a.ovh_row)
        if r is None:
            continue
        rows, tot, ivl, _ = r
        ivl = ivl * (1 + a.stall)
        fom = F_MHZ * 1e6 / ivl / (tot["lut"] / 1e3)
        print(f"{T:6d} {ivl:9.0f} {tot['pe']:5d} {tot['lut'] / 1e3:8.1f} {tot['b36']:5d} {fom:6.1f}")
        if best is None or fom > best[0]:
            best = (fom, T)
    for T in (3628, best[1]):
        r = plan(prog, T, a.ovh_row)
        if r is None:
            print(f"T={T}: infeasible")
            continue
        rows, tot, ivl, lut_stem = r
        print(f"\nT target {T}: bottleneck {max(rows, key=lambda x: x[4])[0]} at {ivl:.0f} cycles; with stall margin {a.stall:.0%}: "
              f"interval {ivl * (1 + a.stall):.0f}")
        ivl = ivl * (1 + a.stall)
        print(f"  = {F_MHZ * 1e6 / ivl:,.0f} img/s; PEs {tot['pe']}; LUT {tot['lut']:,.0f} "
              f"(stem {lut_stem:,}); B36 {tot['b36']} of {CAP['B36']}; lanes/DSP {tot['dsp']} of {CAP['DSP']}")
        print("layer  units planes n  cycles/img  util  LUT    B36code lb fifo skip lanes   (util = PE-cycles / (n x interval))")
        for name, u, pl, n, cyc, busy, lut, bc, bl, bf, bs, ln in rows:
            print(f"{name:<6} {u:5d} {pl:6.2f} {n:2d} {cyc:10.0f} {busy / ivl:5.2f} {lut:7.0f} {bc:5d} {bl:4d} {bf:3d} {bs:4d} {ln:4d}")
        print(f"LUT split: PE {tot['lut_pe']:,.0f}, requant lanes {tot['lut_lane']:,.0f}, sequencer + window + BRAM ctl {tot['lut'] - tot['lut_pe'] - tot['lut_lane'] - lut_stem - LUT_HEAD - LUT_GLUE:,.0f}, stem {lut_stem:,}, head {LUT_HEAD:,}, glue {LUT_GLUE:,}")
        print(f"FOM {F_MHZ * 1e6 / ivl / (tot['lut'] / 1e3):.1f} img/s/kLUT")
    return 0


if __name__ == "__main__":
    sys.exit(main())
