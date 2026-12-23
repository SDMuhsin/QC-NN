"""RD0 rate-matching model of the layer-pipeline architecture B (study, no RTL): per layer PEs, cycles per image, BRAM, LUT, DSP.

    CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.rdpipe CKPT [--t-ref 3628] [--t-lo 3600 --t-hi 4600 --step 20] [--ovh-row 2]
        [--lut-pe 2309] [--int8-factor 0.89] [--size-q 100] [--elastic-k -1] [--order sequence|shuffle] [--lut-lane 220] [--stem-lanes 0]
        [--no-c1-lanes] [--int8-sens 0.89 1.00 1.10] [--split test --images 10000] [--rate-cache FILE]

Deterministic: the image set is split[:images] in file order (the test split by default, fixed; its sha256 and the plane-count hash are printed in the
first line, i8rate.Rate.fingerprint), cuDNN runs in deterministic mode, the only random draw (the iid reference row of the policy table) is seeded.

Shapes (Hout, Wout, cout, cinp, nchunk, inb, nnz, kind, stride) come from the program (program.build_program), never copied.
Sizing of block 6.  The cycles of an int8 layer differ per image (zero-plane skip).  --size-q picks the statistic over the measured images that the
PE count must meet: 100 = the worst image (default, the HEADLINE: every measured image meets the interval in every layer, no buffering needed),
99 = the 99th percentile (the exceedance count is printed), none = the mean.  Mean sizing is only honest with inter-layer buffering that absorbs
the tail; --elastic-k models and costs it (elastic_interval: the layers in series, image-granular, K image buffers after every int8 layer, a
producer blocks when they are full; K = 0: the engines are locked, an image takes the slowest layer's time).  A one-image buffer does not absorb
a sustained run of slow images, so the service times are the measured images in their REAL consecutive order (--order sequence, default,
cycled; the cycle-to-cycle sustained interval is the result); --order shuffle draws them iid (optimistic, seeded, shown as a reference).  A buffer
costs b36(map bits) block RAMs per int8 layer.  The policy table at the end shows both policies, with and without the bc1 requant lanes.
Carry wait: the lockstep cycles of an int8 layer include the lead-out carry wait (i8rate: 0 on real images, modelled exactly otherwise).
Labels: INT8_FACTOR [M] default 0.89 = ~2,060 / 2,309 (Vivado in-context lpe_i8 vs lpe, results/rd2_i8_route.md incl. its checker note: untrimmed PEs 2,053-2,071 LUT; the 1,937.5 mean there has 108 partly trimmed accumulators); the Yosys-to-Yosys ratio 0.94 and 1.00 are printed sensitivities.


Model.  One PE = one pixel x 8 output channels x one chunk per cycle (hw leaf `lpe`: 576 slots).  A layer has U = (cout / 8) x nchunk
work units per pixel; n PEs take ceil(U / n) cycles per pixel (binary passes).  Block-6 int8 passes (lpe_i8: one cycle per code row and
non-zero bit plane, an empty row one cycle, max over the lockstep PEs per pixel) take their cycles from i8rate, measured on real images
(--images); the same module feeds hw/rd/tb/rate_i8.py.  Cycles per image = pixel cycles + OVH_ROW x Hout (row turn-around, [E]).  The pipeline
interval is the maximum over layers.  For a target interval T every layer gets the smallest n meeting T; the sweep prints the
interval actually reached, the PE total, LUT and FOM = f / interval / LUT (f = 142.857 MHz).
PE LUT.  The n PEs of a layer form one chain (lpe_chain: carry_in of PE p = part_sum of PE p + 1).  Measured in a 5-PE chain
(results/rd1_leaf_route.md): mean 2,309 LUT per PE, of which the last PE (no merge adder) is 2,244.  The merge adder is therefore
inside the 2,309 and is counted once: chain(n) = n x core + (n - 1) x merge with core = 2,309 - 4/5 merge (n = 5 gives exactly 5 x 2,309).
Requant lanes.  rq_lane (hw/rd/rtl, measured by hw/rd/tb/syn_rq.sh) serves the stem, the binary sc / c2 passes and b6.hm; the int8
passes b6.c1 / sc / c2 use the wide lane rqw_lane (2 DSP48E2, measured by hw/rd/tb/syn_eng.sh): wide_lanes() = smallest count whose group
slots fit the cycles per pixel.  Stem / hm lanes = ceil(outputs per image / pipeline interval).
Window former and int8 engine (level 0d / 1): win_lut / win_b36 per conv pass (RAM geometry of win, Yosys parts x Y2V) replace the old line-buffer
and 1,000-LUT window estimates; an int8 engine adds the measured eng_i8 control (LUT_ENG_I8_*, B36_ENG_I8: pixel RAM, lane parameters, residual ring).
Labels: [M] measured (file), [E] estimate / assumption, [A] assumption not measured.
"""
import argparse
import math
import sys
from dataclasses import dataclass

import numpy as np
import torch

from . import i8rate as I8
from . import program as PG

F_MHZ = 142.857
CHAIN_PES = 5                # [M] rd1 harness: 5 PEs per lpe_chain
LUT_PE_BIN = 2309            # [M] results/rd1_leaf_route.md: bit-exact binary lpe, mean per PE of 200 PEs in 40 chains of 5 (checker note)
LUT_PE_END = 2244            # [M] rd1: last PE of the chain (MERGE 0, no carry adder), range 2,239-2,249
LUT_MERGE = CHAIN_PES * (LUT_PE_BIN - LUT_PE_END) / (CHAIN_PES - 1)    # [M-derived] 81.25 per merge adder (chain mean = 2,309 exactly)
INT8_FACTOR = 0.89           # [M] int8 PE (lpe_i8, 8 DSP48E2) LUT / binary leaf LUT = ~2,060 / 2,309: Vivado in-context, results/rd2_i8_route.md (full-function PEs 2,053 single, 2,066-2,071 in context; checker note: the 1,937.5 mean is trimmed, not used); Yosys ratio 0.94 (hw/rd/tb/synth_yosys.sh) is a sensitivity
LUT_LANE_RQ = 220            # [E] rq_lane, Yosys xcup -nowidelut (hw/rd/tb/syn_rq.sh): 220 LUT + 1 DSP48E2; Vivado maps the 3-operand add tighter
Y2V = 0.686                  # [M] Vivado / Yosys LUT of the int8 PE: 2,053 / 2,992 (lpe_i8, results/rd2_i8_route.md, hw/rd/tb/synth_yosys.sh); lpe 2,408 / 3,194 = 0.754
LUT_LANE_WIDE = round(349 * Y2V)   # [E] rqw_lane (wide requant lane, 2 DSP48E2, bit-exact bench run_rqw.sh): Yosys 349 LUT / 494 FF (hw/rd/tb/syn_eng.sh rqw_lane) x Y2V
DSP_LANE_WIDE = 2            # [M] DSP48E2 per wide lane (x 20 b x m 31 b: two 17 x 20 products)
# [E] window former win per engine (hw/rd/tb/syn_win.sh, Yosys; x Y2V): LUT = win 25-30 + win_fmt (K 3: 116, K 1: 92) + win_lb (binary 40, int8 K 3: 142, K 1: 78) + win_mk (int8: 28)
LUT_WIN_FMT = {3: 116, 1: 92}
LUT_WIN_LB = {(3, False): 40, (1, False): 40, (3, True): 142, (1, True): 78}
LUT_WIN_BASE, LUT_WIN_MK = 28, 28
# [E] int8 layer engine eng_i8 (hw/rd/tb/syn_eng.sh b6.c2 27, Yosys x Y2V): fixed = eng_pg 964 + eng_lane 143 + eng_out 56 + eng_res 39 + fifos 8 + top 2; per PE = eng_col 5,788 / 27 (pixel RAM, 2-entry sum buffers, arbiter)
LUT_ENG_I8_FIXED = round((964 + 143 + 56 + 39 + 8 + 2) * Y2V)
LUT_ENG_I8_PER_PE = 5788 / 27 * Y2V
B36_ENG_I8 = {"wc1": 6, "wsc": 6, "wc2": 11}   # [E] eng_i8 RAMs besides code and window: pixel RAM 2.5, lane parameters 3.5, residual ring (wc2) 4.5 B36 (Yosys: 19 RAMB18 + 1 RAMB36 in b6.c2)
LUT_STEM_PER_NZ = 16         # [E] hardwired int8 stem: 8 bit-adds per nonzero term x 2 for the accumulation tree
LUT_SEQ_LAYER = 750          # [E] per binary layer engine: sequencer + code / param address (the window former is counted by win_lut; int8 engines: LUT_ENG_I8_*)
LUT_PER_B36 = 30             # [E] address / enable logic per BRAM36 of FIFO and skip stores (the window and engine RAMs are in win_lut / LUT_ENG_I8_*)
LUT_HEAD, LUT_GLUE = 11000, 6000   # [M m0 head 11,004] / [E] glue
CODE_BITS = 360              # 36 bytes x 10-b decoded code per PE-cycle (leaf)
B36_W, B36_D, B36_BITS = 72, 512, 36864
FF_LB_MAX = 16384            # [E] line buffers up to this many bits stay in FF / SRL
CAP = dict(B36=2112, URAM=352, DSP=1320, CLB=128700)   # [M] rd0 m48 rpt/route_util.rpt (xcvu23p)
SKIP_ROWS = 5                # [E] rows of the residual stream held between block input and c2 output
SIZE_Q = 100                 # block-6 headline policy: every int8 layer sized to the worst measured image (no buffering needed)
SPLIT, IMAGES = "test", 10000  # measured image set: the first IMAGES of the CIFAR-100 test split, file order (default = the whole 10,000-image split)
SEED = 0                     # iid reference draw of elastic_interval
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


def win_lut(p):
    """LUT of the window former of pass p (rd tree level 0d): measured Yosys parts x Y2V."""
    i8 = p.inb > 1
    return round((LUT_WIN_BASE + LUT_WIN_FMT[p.k] + LUT_WIN_LB[(p.k, i8)] + (LUT_WIN_MK if i8 else 0)) * Y2V)


def win_b36(p, n):
    """block RAMs (B36 equivalents) of the window former for n PEs, from the RAM geometry of win (checked against syn_win.sh on 5 geometries incl. b6.c1 / sc / c2):
    input ring = NCOPY (3 for 3 x 3, else 1) x IW (2 int8, 1 binary) RAMs of 32 b x 4 W NB NJ words (B18 = half a B36 up to 512 deep); per PE a patch buffer of 4 B36
    (288-b read) per 512 words of 2 WO NC NP (two banks x WO pixels x NC chunks x NP planes)."""
    nb, iw = p.cinp // 32, 2 if p.inb > 1 else 1
    depth = 4 * p.Win * nb * (p.inb // iw)
    ring = (3 if p.k == 3 else 1) * iw * math.ceil(2 * depth / 1024) / 2
    wo = p.Win // p.stride
    pbuf = 4 * math.ceil(2 * wo * (nb if p.k == 3 else 1) * p.inb / B36_D)
    return math.ceil(ring) + n * pbuf


def wide_lanes(p, cyc_px):
    """wide requant lanes of an int8 pass: the output groups of a pixel (8 channels each) are issued in slots of the lanes, a group needs ceil(8 / NL) slots
    (eng_lane schedule), so the smallest NL with groups x ceil(8 / NL) <= cycles per pixel."""
    ng = p.cout // 8
    return next(nl for nl in range(1, 9) if ng * math.ceil(8 / nl) <= cyc_px)


def b36(width, depth):
    return math.ceil(width / B36_W) * math.ceil(depth / B36_D)


class Layer:
    def __init__(self, p, rate=None, q=None):
        """rate: i8rate.Rate of the int8 passes (required for them); q: sizing statistic of their per-image cycles (None mean, 100 worst image)."""
        self.p = p
        self.name = p.name
        self.units = I8.units_of(p)
        self.i8 = p.inb > 1
        assert rate is not None or not self.i8, f"{p.name}: int8 pass needs the measured i8rate"
        self.rate = rate
        self.q = q
        self.planes = rate.planes(p) if self.i8 else 1.0           # mean non-zero planes per (pixel, chunk), display only
        self.npix = p.Hout * p.Wout

    def cycles(self, n, ovh):
        pix = self.rate.cycles(self.p, n, self.q) if self.i8 else self.npix * math.ceil(self.units / n)
        return pix + ovh * self.p.Hout

    def work(self):
        """PE-cycles per image (one PE, no row turn-around)."""
        return self.cycles(1, 0)

    def n_for(self, T, ovh):
        for n in range(1, self.units + 1):
            if self.cycles(n, ovh) <= T:
                return n
        return None


def conv_layers(prog, rate, q=None):
    return [Layer(p, rate, q) for p in prog.passes if p.k and p.kind != "stem"]


def service_times(layers, ns, ovh):
    """per layer the cycles per measured image [N] (int8 layers: per image incl. row turn-around; others: constant)."""
    N = next(len(L.rate.cnt[L.name]) for L in layers if L.i8)
    out = []
    for L, n in zip(layers, ns):
        if L.i8:
            out.append(L.rate.per_image(L.p, n)[0].double().numpy() + ovh * L.p.Hout)
        else:
            out.append(np.full(N, L.cycles(n, ovh), np.float64))
    return out


def elastic_interval(layers, ns, ovh, k, order="sequence", images=4000, seed=SEED):
    """sustained cycles per image of the layers in series with k image buffers after every int8 layer (k = 0: none, the engines are locked and an
    image takes the slowest layer's time: mean over images of the max over layers) and one image buffer elsewhere; blocking after service.
    order: "sequence" = the measured images in their real consecutive order, cycled (a run of slow images is a run in the pipeline);
    "shuffle" = iid draws of them (optimistic: breaks the runs).  The interval is taken over the second half of the simulated images.
    S = start, F = finish (output deposited into the buffer) of image j in layer l, a buffer of k images:
        S[l][j] = max(F[l-1][j], F[l][j-1]);   F[l][j] = max(S[l][j] + service, S[l+1][j - k])."""
    svc = service_times(layers, ns, ovh)
    if k <= 0:
        return float(np.max(svc, axis=0).mean())
    N = len(svc[0])
    idx = np.tile(np.arange(N), images // N + 1)[:images]
    if order == "shuffle":
        idx = np.random.default_rng(seed).permutation(idx)
    nl = len(layers)
    bufs = [(k if L.i8 else 1) for L in layers]
    S = np.zeros((nl + 1, images))
    F = np.zeros((nl, images))
    for j in range(images):
        for l in range(nl):
            S[l][j] = max(F[l - 1][j] if l else 0.0, F[l][j - 1] if j else 0.0)
            f = S[l][j] + svc[l][idx[j]]
            if l + 1 < nl and j - bufs[l] >= 0:
                f = max(f, S[l + 1][j - bufs[l]])
            F[l][j] = f
    h = images // 2
    return (F[-1][-1] - F[-1][h - 1]) / (images - h)


def slot_b36(p):
    """block RAMs of one image buffer of the output map of pass p (int8 bits of block 6, stored deep: capacity-bound)."""
    return math.ceil(p.Hout * p.Wout * p.cout * 8 / B36_BITS)


def skip_b36(p, cyc_px):
    """residual stream held SKIP_ROWS rows (17 b, 19 b block 6) between block input and c2 output; bandwidth: cout x bits per pixel
    over the cycles per pixel of the layer."""
    bits = 19 if p.block == 6 else 17
    cap = math.ceil(SKIP_ROWS * p.Wout * p.cout * bits / B36_BITS)
    bw = math.ceil(p.cout * bits / max(cyc_px, 1) / B36_W)
    return max(cap, bw)


def plan(prog, layers, T, ovh, cost, k=None, order="sequence"):
    """per-layer rate matching for the interval target T; returns None when a layer cannot reach T, else a dict with the layer rows,
    the totals, the reached interval `ivl` and the lane / stem breakdown.  k: image buffers after every int8 layer (elastic model; 0 = locked): the interval is then the
    sustained one of the buffered pipeline (elastic_interval, image order `order`) and the buffers are added to B36 / LUT."""
    rows, tot = [], dict(pe=0, lut=0.0, b36=0, lanes=0, dsp=0, lut_pe=0.0, lut_lane=0.0, merge_in_pe=0.0)
    ivl = 0.0
    for L in layers:
        p = L.p
        n = L.n_for(T, ovh)
        if n is None:
            return None
        cyc = L.cycles(n, ovh)
        ivl = max(ivl, cyc)
        i8 = p.inb > 1
        lut_pe = cost.chain(n, i8)
        outs = L.npix * p.cout
        lanes = wide_lanes(p, cyc / L.npix) if i8 else (0 if (p.ppu == "pecmp" and not cost.c1_lanes) else math.ceil(outs / cyc))
        lut_l = lanes * (cost.lut_lane_wide if i8 else cost.lut_lane)
        depth_rows = math.ceil(L.units / n)                       # code rows per PE
        b_code = n * (CODE_BITS // B36_W) * math.ceil(depth_rows / B36_D)
        b_lb = win_b36(p, n)                                       # window former: input ring + patch buffers (replaces the line-buffer estimate)
        b_fifo = b36(p.cout, p.Wout) if p.Wout * p.cout > FF_LB_MAX else 0   # one output row between engines: FF / SRL or BRAM
        b_skip = skip_b36(p, cyc / L.npix) if p.kind == "bc2" else 0
        b_eng = B36_ENG_I8[p.kind] if i8 else 0
        lut_ctl = LUT_ENG_I8_FIXED + LUT_ENG_I8_PER_PE * n if i8 else LUT_SEQ_LAYER
        lut = lut_pe + lut_l + lut_ctl + win_lut(p) + LUT_PER_B36 * (b_fifo + b_skip)
        rows.append((p.name, L.units, L.planes, n, cyc, L.work() / n, lut, b_code, b_lb, b_fifo, b_skip, lanes, b_eng))
        tot["pe"] += n
        tot["lut"] += lut
        tot["b36"] += b_code + b_lb + b_fifo + b_skip + b_eng
        tot["lanes"] += lanes
        tot["lut_pe"] += lut_pe
        tot["lut_lane"] += lut_l
        tot["dsp"] += lanes * (DSP_LANE_WIDE if i8 else 1) + (8 * n if i8 else 0)    # + the 8 DSP48E2 of every int8 PE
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
    if k is not None:
        bufs = k * sum(slot_b36(L.p) for L in layers if L.i8)
        tot["b36"] += bufs
        tot["lut"] += LUT_PER_B36 * bufs
        ivl = elastic_interval(layers, [row[3] for row in rows], ovh, k, order)
    return dict(rows=rows, tot=tot, ivl=ivl, ovh=ovh, lut_stem=lut_stem, lanes_stem=lanes_stem, lanes_hm=lanes_hm)


def fom(r, stall):
    """img/s per kLUT of a plan with the stall margin on the interval."""
    return F_MHZ * 1e6 / (r["ivl"] * (1 + stall)) / (r["tot"]["lut"] / 1e3)


def bottleneck(r):
    return max(r["rows"], key=lambda x: x[4])[0]


def sweep(prog, layers, cost, ovh, stall, t_lo, t_hi, step, k=None, order="sequence"):
    """[(T, plan)] of the feasible targets and the FOM-optimal T (None when the sweep is empty or nothing is feasible)."""
    pts = [(T, plan(prog, layers, T, ovh, cost, k, order)) for T in range(t_lo, t_hi + 1, step)]
    pts = [(T, r) for T, r in pts if r is not None]
    best = max(pts, key=lambda x: fom(x[1], stall))[0] if pts else None
    return pts, best


def report(prog, T, r, stall, cost):
    tot, ivl = r["tot"], r["ivl"] * (1 + stall)
    over = " OVER THE DEVICE" if tot["dsp"] > CAP["DSP"] else ""
    print(f"\nT target {T}: bottleneck {bottleneck(r)} at {r['ivl']:.0f} cycles; with stall margin {stall:.0%}: interval {ivl:.0f}")
    print(f"  = {F_MHZ * 1e6 / ivl:,.0f} img/s; PEs {tot['pe']}; LUT {tot['lut']:,.0f} "
          f"(stem {r['lut_stem']:,}); B36 {tot['b36']} of {CAP['B36']}; DSP {tot['dsp']} of {CAP['DSP']}{over} "
          f"(8 per int8 PE {tot['dsp'] - tot['lanes']}, requant lanes {tot['lanes']}: stem {r['lanes_stem']}, hm {r['lanes_hm']})")
    print("layer  units planes n  cycles/img  util  LUT    B36code win fifo skip eng lanes   (util = PE-cycles / (n x interval); win = window former RAMs)")
    for name, u, pl, n, cyc, busy, lut, bc, bl, bf, bs, ln, be in r["rows"]:
        print(f"{name:<6} {u:5d} {pl:6.2f} {n:2d} {cyc:10.0f} {busy / ivl:5.2f} {lut:7.0f} {bc:5d} {bl:4d} {bf:3d} {bs:4d} {be:3d} {ln:4d}")
    seq = tot["lut"] - tot["lut_pe"] - tot["lut_lane"] - r["lut_stem"] - LUT_HEAD - LUT_GLUE
    print(f"LUT split: PE {tot['lut_pe']:,.0f} (incl. {tot['merge_in_pe']:,.0f} merge adders, counted once), requant lanes "
          f"{tot['lut_lane']:,.0f}, sequencer + window + BRAM ctl {seq:,.0f}, stem {r['lut_stem']:,}, head {LUT_HEAD:,}, glue {LUT_GLUE:,}")
    print(f"FOM {fom(r, 0.0):.1f} img/s/kLUT raw, {fom(r, stall):.1f} with the {stall:.0%} stall margin")


def image_cycles(L, n, ovh):
    """cycles per measured image [N] of the int8 layer L on n PEs (lockstep + carry wait + start bubble + row turn-around)."""
    return L.rate.per_image(L.p, n)[0].double().numpy() + ovh * L.p.Hout


def exceed(layers, r, T):
    """(max over the int8 layers of the number of measured images whose cycles exceed T, N)."""
    ns = {row[0]: row[3] for row in r["rows"]}
    xs = [image_cycles(L, ns[L.name], r["ovh"]) for L in layers if L.i8]
    return max(int((x > T + 1e-9).sum()) for x in xs), len(xs[0])


def min_slack(L, n):
    """smallest carry slack (cycles) over the images, pixels and PE boundaries of the int8 layer L on n PEs; '-' when no boundary cuts a group."""
    m = int(L.rate.carry_slack(L.p, n).min())
    return "-" if m >= I8.NO_CARRY else str(m)


def dist_report(layers, r):
    """per-image cycles of the int8 layers of plan r: mean / p50 / p95 / p99 / max, images over the plan interval."""
    ns = {row[0]: row[3] for row in r["rows"]}
    print("int8 layers, cycles per image over the measured images (PE count of this plan):")
    print("layer  n   mean    p50    p95    p99    max   images > plan interval %.0f   carry wait (cycles, all images) / min slack" % r["ivl"])
    for L in layers:
        if L.i8:
            n = ns[L.name]
            ovh = r["ovh"] * L.p.Hout
            x = image_cycles(L, n, r["ovh"])
            d = L.rate.dist(L.p, n)
            print(f"{L.name:<6}{n:3d}" + "".join(f"{v + ovh:7.0f}" for v in d) + f"   {int((x > r['ivl'] + 1e-9).sum())} of {len(x)}"
                  + f"{int(L.rate.carry_wait(L.p, n).sum()):26d} / {min_slack(L, n)}")


@dataclass
class Policy:
    """block-6 sizing policy: q = statistic of the per-image cycles the PE count must meet (None the mean), k = image buffers after every int8 layer
    (None: none, the interval is the maximum layer cycles), order = image order of the elastic simulation."""
    label: str
    q: float = None
    k: int = None
    order: str = "sequence"


POLICIES = [Policy("worst image (headline)", 100), Policy("p99 image", 99),
            Policy("mean + 1-image buffer, real sequence", None, 1), Policy("mean + 1-image buffer, iid (optimistic)", None, 1, "shuffle"),
            Policy("mean, locked (K=0)", None, 0)]


def policy_table(prog, rate, a, cost):
    """both sizing policies (and references) side by side at the reference target and at each policy's own FOM optimum, with and without
    requant lanes for the bc1 passes: PEs, LUT, B36, DSP, interval, FOM raw / with the stall margin, bottleneck, worst exceedance."""
    print("\nblock-6 sizing policies (interval = max layer cycles, or the sustained interval of the buffered pipeline; FOM raw / +%.0f%% stall margin;"
          " over = most int8-layer images above T):" % (100 * a.stall))
    print("policy                                    c1 lanes | T      PE   LUT(k)  B36   DSP interval  FOM raw/+stall  bottleneck  over |")
    for pol in POLICIES:
        layers = conv_layers(prog, rate, pol.q)
        for c1 in (True, False):
            c = Cost(**{**cost.__dict__, "c1_lanes": c1})
            _, best = sweep(prog, layers, c, a.ovh_row, a.stall, a.t_lo, a.t_hi, a.step, pol.k, pol.order)
            cells = []
            for T in (a.t_ref, best):
                r = plan(prog, layers, T, a.ovh_row, c, pol.k, pol.order) if T is not None else None
                if r is None:
                    cells.append("infeasible")
                    continue
                e, N = exceed(layers, r, T)
                cells.append(f"{T:5d} {r['tot']['pe']:4d} {r['tot']['lut'] / 1e3:7.1f} {r['tot']['b36']:4d} {r['tot']['dsp']:5d} {r['ivl']:7.0f}  "
                             f"{fom(r, 0):6.1f}/{fom(r, a.stall):6.1f}  {bottleneck(r):<8} {e:3d}/{N}")
            print(f"{pol.label:<42}{'yes' if c1 else 'no':>3}    | " + " | ".join(cells))
    print("(each policy row: first the reference target, then its own FOM optimum)")


def sensitivity(prog, layers, cost, pol, a):
    """int8-factor sensitivity [E] of the headline policy (sweep re-optimised per factor)."""
    print("\nint8-factor sensitivity [E] (sweep re-optimised per factor):")
    print("factor | T=%d: PE LUT(k) FOM raw/+stall bottleneck | FOM optimum: T PE LUT(k) FOM raw/+stall bottleneck" % a.t_ref)
    for f in a.int8_sens:
        c = Cost(**{**cost.__dict__, "int8_factor": f})
        r0 = plan(prog, layers, a.t_ref, a.ovh_row, c, pol.k, pol.order)
        _, b = sweep(prog, layers, c, a.ovh_row, a.stall, a.t_lo, a.t_hi, a.step, pol.k, pol.order)
        r1 = plan(prog, layers, b, a.ovh_row, c, pol.k, pol.order) if b is not None else None
        fmt = lambda T, r: ("infeasible" if r is None else
                            f"{T} {r['tot']['pe']} {r['tot']['lut'] / 1e3:.1f} {fom(r, 0):.1f}/{fom(r, a.stall):.1f} {bottleneck(r)}")
        print(f"{f:.2f} | {fmt(a.t_ref, r0)} | {fmt(b, r1)}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--t-ref", type=int, default=T_REF, help="reference interval target (cycles / image); default = the current chip")
    ap.add_argument("--t-lo", type=int, default=3600)
    ap.add_argument("--t-hi", type=int, default=4600)
    ap.add_argument("--step", type=int, default=20)
    ap.add_argument("--ovh-row", type=float, default=2.0)
    ap.add_argument("--stall", type=float, default=0.05, help="[E] pipeline stall / rate-jitter margin on the interval (FIFO imbalance)")
    ap.add_argument("--lut-pe", type=float, default=LUT_PE_BIN, help="[M] binary PE LUT, mean in a 5-PE chain (rd1)")
    ap.add_argument("--int8-factor", type=float, default=INT8_FACTOR, help="[M] int8 PE LUT / binary PE LUT (rd2 in-context Vivado)")
    ap.add_argument("--lut-lane", type=float, default=LUT_LANE_RQ, help="[E] rq_lane LUT (1 DSP each)")
    ap.add_argument("--stem-lanes", type=int, default=0, help="stem requant lanes (0: rate matched to the interval; 64: one per channel)")
    ap.add_argument("--no-c1-lanes", action="store_true", help="no requant lane for the bc1 passes (their compare is in the PE)")
    ap.add_argument("--size-q", type=float, default=SIZE_Q, help="headline sizing statistic over the measured images: 100 = worst image, 99 = p99, 0 = mean")
    ap.add_argument("--elastic-k", type=int, default=-1, help="headline image buffers after every int8 layer (0 = locked; -1 = none: interval = max layer cycles)")
    ap.add_argument("--order", default="sequence", choices=("sequence", "shuffle"), help="image order of the elastic simulation")
    ap.add_argument("--split", default=SPLIT, choices=PG.SPLITS, help="image set: the test set in file order (default) or the val split")
    ap.add_argument("--images", type=int, default=IMAGES, help="[M] images the block-6 plane counts are measured on (the first of the split)")
    ap.add_argument("--rate-cache", help="file of the measured plane counts (i8rate.measure cache): used if it matches the image set, written otherwise")
    ap.add_argument("--int8-sens", type=float, nargs="*", default=[0.89, 1.00, 1.10], help="int8-factor sensitivity values")
    a = ap.parse_args()
    torch.backends.cudnn.deterministic, torch.backends.cudnn.benchmark = True, False
    pol = Policy("headline", a.size_q or None, a.elastic_k if a.elastic_k >= 0 else None, a.order)
    cost = Cost(lut_pe=a.lut_pe, int8_factor=a.int8_factor, lut_lane=a.lut_lane, stem_lanes=a.stem_lanes, c1_lanes=not a.no_c1_lanes)
    prog, _, val = PG.build_program(a.ckpt, split=a.split)
    rate = I8.measure(prog, val, a.images, cache=a.rate_cache)
    print(f"{a.split} split, {rate.fingerprint()}; int8 factor {cost.int8_factor} [M]; headline sizing q={pol.q or 'mean'}, buffers K={pol.k}, order {pol.order}")
    layers = conv_layers(prog, rate, pol.q)
    work = sum(L.work() for L in layers)
    print(f"conv PE-cycles / image {work:,.0f} (sized statistic, stem hardwired excluded): ideal PEs at T={a.t_ref}: {work / a.t_ref:.1f}")
    pts, best = sweep(prog, layers, cost, a.ovh_row, a.stall, a.t_lo, a.t_hi, a.step, pol.k, pol.order)
    if best is None:
        print(f"no feasible target in the sweep [{a.t_lo}, {a.t_hi}] step {a.step}")
    else:
        print("T_target interval  PEs   LUT(k)  B36   FOM   (interval = max layer cycles, stall margin included)")
        for T, r in pts:
            print(f"{T:6d} {r['ivl'] * (1 + a.stall):9.0f} {r['tot']['pe']:5d} {r['tot']['lut'] / 1e3:8.1f} {r['tot']['b36']:5d} {fom(r, a.stall):6.1f}")
    shown = []
    for T in [a.t_ref] + ([best] if best is not None else []):
        r = plan(prog, layers, T, a.ovh_row, cost, pol.k, pol.order)
        if r is None:
            print(f"\nT={T}: infeasible")
            continue
        report(prog, T, r, a.stall, cost)
        dist_report(layers, r)
        shown.append(T)
    if a.int8_sens:
        sensitivity(prog, layers, cost, pol, a)
    policy_table(prog, rate, a, cost)
    return 0 if shown else 1


if __name__ == "__main__":
    sys.exit(main())
