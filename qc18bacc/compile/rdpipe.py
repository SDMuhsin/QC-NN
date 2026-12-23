"""RD0 rate-matching model of the layer-pipeline architecture B (study, no RTL): per layer PEs, cycles per image, BRAM, LUT.

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.rdpipe CKPT [--t-ref 3628] [--t-lo 3600 --t-hi 4600 --step 20] [--ovh-row 2]
        [--lut-pe 2309] [--int8-factor 1.2] [--lut-lane 220] [--stem-lanes 0] [--no-c1-lanes] [--int8-sens 1.2 1.3 1.5]

Shapes (Hout, Wout, cout, cinp, nchunk, inb, nnz, kind, stride) come from the program (program.build_program), never copied.
Model.  One PE = one pixel x 8 output channels x one chunk per cycle (hw leaf `lpe`: 576 slots).  A layer has U = (cout / 8) x nchunk
work units per pixel; n PEs take ceil(U / n) cycles per pixel, x the bit-plane count of int8 inputs (data dependent, measured
means below).  Cycles per image = Hout x Wout x ceil(U / n) x planes + OVH_ROW x Hout (row turn-around, [E]).  The pipeline
interval is the maximum over layers.  For a target interval T every layer gets the smallest n meeting T; the sweep prints the
interval actually reached, the PE total, LUT and FOM = f / interval / LUT (f = 142.857 MHz).
PE LUT.  The n PEs of a layer form one chain (lpe_chain: carry_in of PE p = part_sum of PE p + 1).  Measured in a 5-PE chain
(results/rd1_leaf_route.md): mean 2,309 LUT per PE, of which the last PE (no merge adder) is 2,244.  The merge adder is therefore
inside the 2,309 and is counted once: chain(n) = n x core + (n - 1) x merge with core = 2,309 - 4/5 merge (n = 5 gives exactly 5 x 2,309).
Requant lanes.  rq_lane (hw/rd/rtl, measured by hw/rd/tb/syn_rq.sh) serves the stem, the binary sc / c2 passes and b6.hm; the
int8 passes b6.c1 / sc / c2 stay on the wide lane (not rebuilt).  Stem / hm lanes = ceil(outputs per image / pipeline interval).
Labels: [M] measured (file), [E] estimate / assumption, [A] assumption not measured.
"""
import argparse
import math
import sys
from dataclasses import dataclass

from . import program as PG

F_MHZ = 142.857
PLANES = dict(stem=7.866, wc1=4.335, wsc=4.335, wc2=4.551)      # [M] results/workload_E6_s0.txt sec. 3 (planes / word, zero-plane skip)
CHAIN_PES = 5                # [M] rd1 harness: 5 PEs per lpe_chain
LUT_PE_BIN = 2309            # [M] results/rd1_leaf_route.md: bit-exact binary lpe, mean per PE of 200 PEs in 40 chains of 5 (checker note)
LUT_PE_END = 2244            # [M] rd1: last PE of the chain (MERGE 0, no carry adder), range 2,239-2,249
LUT_MERGE = CHAIN_PES * (LUT_PE_BIN - LUT_PE_END) / (CHAIN_PES - 1)    # [M-derived] 81.25 per merge adder (chain mean = 2,309 exactly)
INT8_FACTOR = 1.20           # [A] int8 PE (20-b accumulator, plane shift, sign plane) vs the binary leaf; level 0b has not measured it
LUT_LANE_RQ = 220            # [E] rq_lane, Yosys xcup -nowidelut (hw/rd/tb/syn_rq.sh): 220 LUT + 1 DSP48E2; Vivado maps the 3-operand add tighter
LUT_LANE_WIDE = 359          # [M, derived] m0: qbcw_lane 11,496 LUT / 32 lanes (b6.c1 / sc / c2, not rq_lane)
LUT_STEM_PER_NZ = 16         # [E] hardwired int8 stem: 8 bit-adds per nonzero term x 2 for the accumulation tree
LUT_SEQ_LAYER = 1750         # [E] per layer engine: sequencer + code / param address 750, window former (padding gate, stride phase) 1,000
LUT_PER_B36 = 30             # [E] address / enable logic per BRAM36 of FIFO, line buffer and skip stores
LUT_HEAD, LUT_GLUE = 11000, 6000   # [M m0 head 11,004] / [E] glue
CODE_BITS = 360              # 36 bytes x 10-b decoded code per PE-cycle (leaf)
B36_W, B36_D, B36_BITS = 72, 512, 36864
FF_LB_MAX = 16384            # [E] line buffers up to this many bits stay in FF / SRL
CAP = dict(B36=2112, URAM=352, DSP=1320, CLB=128700)   # [M] rd0 m48 rpt/route_util.rpt (xcvu23p)
SKIP_ROWS = 5                # [E] rows of the residual stream held between block input and c2 output
T_REF = 3628                 # the baseline interval (cycles per image of the current chip, 39,376 img/s at 142.857 MHz)


@dataclass
class Cost:
    """LUT model parameters (defaults = the measured / labelled constants above)."""
    lut_pe: float = LUT_PE_BIN
    lut_merge: float = LUT_MERGE
    int8_factor: float = INT8_FACTOR
    lut_lane: float = LUT_LANE_RQ
    lut_lane_wide: float = LUT_LANE_WIDE
    stem_lanes: int = 0              # 0: rate matched, ceil(stem outputs / interval)
    c1_lanes: bool = True            # rd0 counted a lane per bc1 layer too (their compare is in the PE: --no-c1-lanes drops them)

    def chain(self, n, i8):
        """LUT of an n-PE chain (merge adder counted once: n x core + (n - 1) x merge, core = lut_pe - (CHAIN - 1) / CHAIN merge)."""
        core = self.lut_pe - (CHAIN_PES - 1) / CHAIN_PES * self.lut_merge
        return (n * core + (n - 1) * self.lut_merge) * (self.int8_factor if i8 else 1.0)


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


def plan(prog, T, ovh, cost):
    """per-layer rate matching for the interval target T; returns None when a layer cannot reach T, else a dict with the layer rows,
    the totals, the reached interval `ivl` and the lane / stem breakdown."""
    rows, tot = [], dict(pe=0, lut=0.0, b36=0, lanes=0, dsp=0, lut_pe=0.0, lut_lane=0.0, merge_in_pe=0.0)
    ivl = 0.0
    for L in conv_layers(prog):
        p = L.p
        n = L.n_for(T, ovh)
        if n is None:
            return None
        cyc = L.cycles(n, ovh)
        ivl = max(ivl, cyc)
        i8 = p.inb > 1
        lut_pe = cost.chain(n, i8)
        outs = L.npix * p.cout
        lanes = 0 if (p.ppu == "pecmp" and not cost.c1_lanes) else math.ceil(outs / cyc)
        lut_l = lanes * (cost.lut_lane_wide if i8 else cost.lut_lane)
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
        tot["lut_pe"] += lut_pe
        tot["lut_lane"] += lut_l
        tot["dsp"] += lanes
        tot["merge_in_pe"] += (n - 1) * cost.lut_merge * (cost.int8_factor if i8 else 1.0)
    stem = [p for p in prog.passes if p.kind == "stem"][0]
    hm = [p for p in prog.passes if p.kind == "hm"]
    lanes_stem = cost.stem_lanes or math.ceil(stem.Hout * stem.Wout * stem.cout / ivl)
    lanes_hm = sum(math.ceil(p.Hout * p.Wout * p.cout / ivl) for p in hm)
    lut_stem = stem.nnz * LUT_STEM_PER_NZ
    lut_lane_extra = (lanes_stem + lanes_hm) * cost.lut_lane
    tot["lut"] += lut_stem + lut_lane_extra + LUT_HEAD + LUT_GLUE
    tot["lut_lane"] += lut_lane_extra
    tot["lanes"] += lanes_stem + lanes_hm
    tot["dsp"] += lanes_stem + lanes_hm
    tot["b36"] += 2                                              # image buffer (3 x 32 x 32 x 8 b)
    return dict(rows=rows, tot=tot, ivl=ivl, lut_stem=lut_stem, lanes_stem=lanes_stem, lanes_hm=lanes_hm)


def fom(r, stall):
    """img/s per kLUT of a plan with the stall margin on the interval."""
    return F_MHZ * 1e6 / (r["ivl"] * (1 + stall)) / (r["tot"]["lut"] / 1e3)


def bottleneck(r):
    return max(r["rows"], key=lambda x: x[4])[0]


def sweep(prog, cost, ovh, stall, t_lo, t_hi, step):
    """[(T, plan)] of the feasible targets and the FOM-optimal T (None when the sweep is empty or nothing is feasible)."""
    pts = [(T, plan(prog, T, ovh, cost)) for T in range(t_lo, t_hi + 1, step)]
    pts = [(T, r) for T, r in pts if r is not None]
    best = max(pts, key=lambda x: fom(x[1], stall))[0] if pts else None
    return pts, best


def report(prog, T, r, stall, cost):
    tot, ivl = r["tot"], r["ivl"] * (1 + stall)
    print(f"\nT target {T}: bottleneck {bottleneck(r)} at {r['ivl']:.0f} cycles; with stall margin {stall:.0%}: interval {ivl:.0f}")
    print(f"  = {F_MHZ * 1e6 / ivl:,.0f} img/s; PEs {tot['pe']}; LUT {tot['lut']:,.0f} "
          f"(stem {r['lut_stem']:,}); B36 {tot['b36']} of {CAP['B36']}; lanes/DSP {tot['dsp']} of {CAP['DSP']} "
          f"(stem {r['lanes_stem']}, hm {r['lanes_hm']})")
    print("layer  units planes n  cycles/img  util  LUT    B36code lb fifo skip lanes   (util = PE-cycles / (n x interval))")
    for name, u, pl, n, cyc, busy, lut, bc, bl, bf, bs, ln in r["rows"]:
        print(f"{name:<6} {u:5d} {pl:6.2f} {n:2d} {cyc:10.0f} {busy / ivl:5.2f} {lut:7.0f} {bc:5d} {bl:4d} {bf:3d} {bs:4d} {ln:4d}")
    seq = tot["lut"] - tot["lut_pe"] - tot["lut_lane"] - r["lut_stem"] - LUT_HEAD - LUT_GLUE
    print(f"LUT split: PE {tot['lut_pe']:,.0f} (incl. {tot['merge_in_pe']:,.0f} merge adders, counted once), requant lanes "
          f"{tot['lut_lane']:,.0f}, sequencer + window + BRAM ctl {seq:,.0f}, stem {r['lut_stem']:,}, head {LUT_HEAD:,}, glue {LUT_GLUE:,}")
    print(f"FOM {fom(r, 0.0):.1f} img/s/kLUT raw, {fom(r, stall):.1f} with the {stall:.0%} stall margin")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--t-ref", type=int, default=T_REF, help="reference interval target (cycles / image); default = the current chip")
    ap.add_argument("--t-lo", type=int, default=3600)
    ap.add_argument("--t-hi", type=int, default=4600)
    ap.add_argument("--step", type=int, default=20)
    ap.add_argument("--ovh-row", type=float, default=2.0)
    ap.add_argument("--stall", type=float, default=0.05, help="[E] pipeline stall / rate-jitter margin on the interval (FIFO imbalance, zero-plane variance of block 6)")
    ap.add_argument("--lut-pe", type=float, default=LUT_PE_BIN, help="[M] binary PE LUT, mean in a 5-PE chain (rd1)")
    ap.add_argument("--int8-factor", type=float, default=INT8_FACTOR, help="[A] int8 PE LUT / binary PE LUT (until level 0b measures it)")
    ap.add_argument("--lut-lane", type=float, default=LUT_LANE_RQ, help="[E] rq_lane LUT (1 DSP each)")
    ap.add_argument("--stem-lanes", type=int, default=0, help="stem requant lanes (0: rate matched to the interval; 64: one per channel)")
    ap.add_argument("--no-c1-lanes", action="store_true", help="no requant lane for the bc1 passes (their compare is in the PE)")
    ap.add_argument("--int8-sens", type=float, nargs="*", default=[1.2, 1.3, 1.5], help="int8-factor sensitivity values")
    a = ap.parse_args()
    cost = Cost(lut_pe=a.lut_pe, int8_factor=a.int8_factor, lut_lane=a.lut_lane, stem_lanes=a.stem_lanes, c1_lanes=not a.no_c1_lanes)
    prog, _, _ = PG.build_program(a.ckpt)
    layers = conv_layers(prog)
    work = sum(L.npix * L.units * L.planes for L in layers)
    print(f"conv PE-cycles / image {work:,.0f} (planes included, stem hardwired excluded): ideal PEs at T={a.t_ref}: {work / a.t_ref:.1f}")
    pts, best = sweep(prog, cost, a.ovh_row, a.stall, a.t_lo, a.t_hi, a.step)
    if best is None:
        print(f"no feasible target in the sweep [{a.t_lo}, {a.t_hi}] step {a.step}")
    else:
        print("T_target interval  PEs   LUT(k)  B36   FOM   (interval = max layer cycles, stall margin included)")
        for T, r in pts:
            print(f"{T:6d} {r['ivl'] * (1 + a.stall):9.0f} {r['tot']['pe']:5d} {r['tot']['lut'] / 1e3:8.1f} {r['tot']['b36']:5d} {fom(r, a.stall):6.1f}")
    shown = []
    for T in [a.t_ref] + ([best] if best is not None else []):
        r = plan(prog, T, a.ovh_row, cost)
        if r is None:
            print(f"\nT={T}: infeasible")
            continue
        report(prog, T, r, a.stall, cost)
        shown.append(T)
    if a.int8_sens:
        print("\nint8-factor sensitivity [A] (sweep re-optimised per factor):")
        print("factor | T=%d: PE LUT(k) FOM raw/+stall bottleneck | FOM optimum: T PE LUT(k) FOM raw/+stall bottleneck" % a.t_ref)
        for f in a.int8_sens:
            c = Cost(**{**cost.__dict__, "int8_factor": f})
            r0 = plan(prog, a.t_ref, a.ovh_row, c)
            _, b = sweep(prog, c, a.ovh_row, a.stall, a.t_lo, a.t_hi, a.step)
            r1 = plan(prog, b, a.ovh_row, c) if b is not None else None
            fmt = lambda T, r: ("infeasible" if r is None else
                                f"{T} {r['tot']['pe']} {r['tot']['lut'] / 1e3:.1f} {fom(r, 0):.1f}/{fom(r, a.stall):.1f} {bottleneck(r)}")
            print(f"{f:.2f} | {fmt(a.t_ref, r0)} | {fmt(b, r1)}")
    return 0 if shown else 1


if __name__ == "__main__":
    sys.exit(main())
