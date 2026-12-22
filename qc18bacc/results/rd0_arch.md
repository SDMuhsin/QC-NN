# RD0 rev 2: clean-sheet architecture study of the qc18bacc accelerator (phase 0: high level + critical-leaf microbench, no repo RTL)

Part xcvu23p-vsva1365-2-e, Vivado 2024.2, 7 ns. Tags: [M] measured (source named), [E] estimate (arithmetic shown), [A] assumption (not measured, labelled).
Reference [M, p3_final / fpga_7ns / m0_census / a2_arch]: 39,376 img/s (3,627.98 cycles, 142.857 MHz), LUT 608,561, CLB 86.93 %, DSP 332, B36 286.5, FOM0 = 64.7 img/s/kLUT.
Device capacity [M, tau09 `rd0/m48/rpt/route_util.rpt`]: LUT 1,029,600, CLB 128,700, RAMB36 2,112, URAM 352, DSP 1,320.
Network [M, results/workload_E6_s0.txt; shapes read from the program by `qc18bacc/compile/rdpipe.py`]: 20 convs, 119.87 M nonzero ternary MAC/img (105.76 M 1-bit act, 14.11 M int8 act: stem 0.41 M, block 6 13.70 M),
2.553 M nonzero weights (47 uses each per image), 614,400 conv outputs/img, 1.395 Mb of 8-b codes. int8 layers run bit-plane serial: stem 7.87, b6 hq 4.34 / z 4.55 planes per word [M workload sec. 3].

## 1. Answer
1. Bounds [E]: **pure logic 158 kLUT (FOM 249)**; **practical 290 kLUT (FOM 136)** = measured leaf + requant + windows / control, ideal balance, no stall (section 2).
2. Architecture **B** (rate-matched layer pipeline, weights local in BRAM, 1-bit maps between engines), per-layer rate matching by the repo module (section 3):
   - target T = 3,628: **106 PE, bottleneck b6.c1 at 3,615 cycles (3,795 with a 5 % stall margin [A]), 319 kLUT, FOM 118** (123.9 without the margin);
   - FOM-optimal point: 83 PE, bottleneck b0.c1 4,160 (4,368 with margin), 263.6 kLUT, **FOM 124** (130.3 without the margin), 32.7 k img/s.
   Versus 64.7: 1.8-1.9x. The checker's balanced estimate (T >= ~3,900, FOM ~107) is bracketed by my two points; the gap is my smaller non-PE budget and lane / skip costs, all [E] (section 3 table).
3. BRAM: 659 B36 of 2,112 (31 %) at T = 3,628, 544 at the optimal point; URAM 0 of 352; DSP 187 of 1,320 (section 4).
4. Leaf [M]: 2,029 LUT per 8-lane binary PE (3.52 LUT/slot vs 4.62 as-built), routed at 7 ns at CLB 31.7 % and 56.4 % without 35-447 (section 5). The 85 % fill run was killed (cause unknown): routing at the current 87 % fill is not shown; B is projected at ~48 % fill.
5. Recommendation: build B bottom-up with the gates of section 6.

## 2. Bounds [E]
Per cycle at T = 3,628: 46.9 k plane-MAC, 54.8 k plane-slot (8x8 block fill 0.86), 878 accumulate-adds, 169 requant outputs (arithmetic from the workload table).
| | LUT | basis |
|---|---|---|
| select 1.50 LUT/slot x 54.8 k | 82 k | [M a1 `mb_sel` 864 / 576] |
| popcount 0.89 LUT/slot x 54.8 k | 49 k | [M a1 16 LUT per 18-input tree]; compressors remove <= 1 bit per LUT |
| accumulate 878 x ~11 LUT (11-b binary accumulators, [M workload sec. 2]) | 10 k | [E] |
| requant 169 x ~100 LUT (DSP multiplier) | 17 k | [E] (today 199 LUT per fused lane [M m0]) |
| **pure logic bound** | **158 k** | FOM = 39,376 / 158 = **249** |
| practical: 60.4 binary PE x 2,029 [M leaf] + 31.6 int8 PE x 2,435 [A: leaf x 1.20] (PE-cycles 219 k binary + 114.5 k int8 per image / 3,628) | 199.5 k | no granularity, no stall |
| + requant lanes (model) 30 k + sequencer / window former / BRAM control 37 k + hardwired stem 6.3 k + head 11 k + glue 6 k [E] | 90 k | rdpipe constants |
| **practical bound** | **~290 k** | FOM = 39,376 / 290 = **136** |
The first bound uses 2.39 LUT/slot, the measured leaf is 3.52 (back end 650 LUT of the 2,029: lane sum, accumulate, compare, threshold ROM), so the practical bound is the one to plan with.
Hardwired weights (rejected, [E]): a constant-folded layer needs a tap per nonzero weight at >= 1 px/cycle: stage-1 conv 8,040 x 0.89 + accumulators = 8.4 k LUT busy 1,024 of 3,628 cycles vs a 4-6 PE engine 8.1-12 k (tie); b5c2 130,264 nonzeros = 116 k LUT at 1.8 % duty. Only the stem (396 nonzeros) is hardwired.
DSP48E2 dot-product packing (rejected, [E]): <= 36 dense ANDs per DSP = <= 9 nonzero MAC at 25 % block density; 46.9 k needed -> 5.2 k DSP > 1,320.

## 3. Rate matching, layer by layer (repo module, reproducible)
Command: `cd /workspace/qc-nn && CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.rdpipe /workspace/archive/tmp_root/qc18b/exc200/E6_s0/best.pt` (imports `program.build_program`; shapes, chunks, nnz from the program, planes [M workload] as constants).
Model [E/A]: PE = pixel x 8 couts x one chunk per cycle; layer units U = cout/8 x nchunk; n PEs take ceil(U/n) cycles per pixel x planes; + 2 cycles per output row [A]; interval = max layer; stem hardwired (1 px/cycle, 6.3 k LUT [A: 16 LUT per nonzero]).
Output (excerpt, T target 3,628; `util` = PE-cycles / (n x raw interval 3,615)): conv PE-cycles 333,651 per image = 92.0 ideal PE; granularity (integer n, ceil(U/n)) costs 14 PE:
```
layer  U   planes n  cycles/img util  | layer  U   planes n  cycles/img util
b0.c1  16  1.00   6  3136  0.72       | b4.c1  128 1.00   3  2768  0.72
b0.c2  16  1.00   6  3136  0.72       | b4.sc  32  1.00   1  2064  0.54
b1.c1/c2 16 1.00  6  3136  0.72       | b4.c2,b5.c1,b5.c2 256 1.00 5 3344 0.86
b2.c1  32  1.00   3  2848  0.72       | b6.c1  512 4.33  10  3615  0.94   <- bottleneck
b2.sc  16  1.00   2  2080  0.54       | b6.sc  64  4.33   2  2228  0.58
b2.c2,b3.c1,b3.c2 64 1.00 5 3360 0.86 | b6.c2  1024 4.55 21  3576  0.94
                                      | b7.c1,b7.c2 1024 1.00 5 3288 0.86
```
| T target | bottleneck (raw / +5 % [A]) | PE | LUT split (kLUT): PE / lanes / seq+window+BRAM ctl / stem / head / glue | total | img/s (+5 %) | FOM raw / +5 % |
|---|---|---|---|---|---|---|
| 3,628 | b6.c1 3,615 / 3,795 | 106 (73 bin + 33 int8) | 228.5 / 30.1 / 37.1 / 6.3 / 11 / 6 | 319.0 k | 39.5 k (37.6 k) | 123.9 / 118.0 |
| 4,160 (FOM optimum of the sweep 3,600-4,600) | b0.c1 4,160 / 4,368 | 83 | 180.2 / 23.0 / 37.1 / 6.3 / 11 / 6 | 263.6 k | 34.3 k (32.7 k) | 130.3 / 124.1 |
Stalls and fill [A]: row turn-around is in the model; the 5 % margin stands for FIFO imbalance and zero-plane variance in block 6 (not measured); per-image start-up fill is hidden by layer overlap. Sensitivity [E]: int8 factor +0.1 = +6.7 k LUT (2 %); per-layer sequencer/window 1,750 LUT [A] = 33 k (10 %).
Block 6 = 33 of 106 PE (31 %) and 35 % of the PE LUT [A factor 1.20]; rev 1 said 24 % of B with 102 PE.

## 4. Storage (BRAM per layer from the real code sizes and shapes; `rdpipe` columns B36code / lb / fifo / skip)
- Codes: leaf row = 36 B x 10 b decoded = 360 b = 5 B36 wide (72 b each); rows per PE = ceil(U / n) <= 256 (b4.c2 / b5 / b7: 52-205) < 512, so every PE is **5 B36**: 530 B36 of codes at 106 PE, though the whole network is only 1.74 Mb (48 B36 by capacity): the cost is read width, not bits. Alternative: store 8-b codes (4 B36 / PE) + 36 decoders (~1 k LUT / PE) - rejected, LUT is the scarce resource.
- Line buffers: input map (k-1) rows + k px x cin x inb bits; <= 16 kbit stays in FF/SRL [A], only block 6 (8-b maps: 512 x 8 b wide) needs BRAM: b6.c1 29, b6.c2 57 B36. One-row inter-layer FIFOs are all <= 16 kbit: 0 B36 (FF/SRL).
- Skip stream: 5 rows [A] x Wout x cout x 17 b (19 b in block 6) held across c2, sized by max(capacity, bandwidth): 5 B36 for blocks 0-5 and 7, 6 for block 6 = 41 B36. Image buffer 2.
- Total **659 B36 of 2,112 (31 %)**, 0 of 352 URAM, 187 requant lanes = 187 DSP of 1,320. At the 4,160 point: 544 B36.
- Not costed: the one-time program load path, the head's FC weights (head 11 k LUT [M m0] carried as is, uses its 2 URAM).

## 5. Critical-leaf microbench
Leaf `lpe`: 8 lanes, 36 code bytes x 10 b from own BRAM (512 x 360 b), a_q copy (288 FF), select (x = t0 & (a[(lane + k) mod 8] ^ t1), 576 slots), popcount groups of 18, 11-b accumulator, compare with per-lane threshold ROM. `leng` = LFSR window shared by 4 PEs; `rd0_top` = M engines + XOR collection tree.
Not bit-exact. **Limits of the leaf [stated]:** the N_neg offset (negative-term count, folded into the threshold / bias) is not costed (<= +1 % [E]); the code counter CH is fixed at 16, only addresses 0..15 are read, so BRAM per layer comes from the module above, not from the leaf; plane shift / sign plane of the int8 PE is not built (the 1.20 factor is [A]).
Sources `tau:/tmp/ckp908/qc18bacc/rd0/{m1,m26,m48}/{lpe.sv,flow.tcl,clk.xdc}`; flow = OOC synth `-keep_equivalent_registers`, `opt_design -hier_fanout_limit 512`, `place_design`, `phys_opt AggressiveFanoutOpt`, `route_design`, `phys_opt_design`, 7.000 ns.
| run [M, `rpt/*util*.rpt`, `viv.log`] | PE | LUT placed | FF | B36 | CARRY8 | CLB fill | LUT/PE | route | WNS all paths / WHS | leaf reg-reg worst slack |
|---|---|---|---|---|---|---|---|---|---|---|
| m1 empty device (not transferable) | 4 | 8,476 synth | 5,451 | 20 | 192 | <0.1 % | 2,117 | ok | +3.354 / - | - |
| **m26** | 104 | 211,148 (synth 220,404) | 141,679 | 520 | 4,992 | 31.69 % | **2,029** | 0 errors, 5 min | +3.102 / +0.010 | +4.256 ns |
| **m48** | 192 | 389,808 | 261,559 | 960 | 9,216 | 56.36 % | **2,029** | 0 errors | +3.002 / +0.010 | +4.002 ns |
WNS includes the IO paths (3.5 ns budget) and my XOR collection tree (artifact: slack +3.1 / +3.0). **WHS +0.010 is the tool's hold floor, not margin.** Leaf paths (196 of 200 worst, reg-reg, nworst 1): m48 data path mean 2.16 ns = logic 0.41 + route 1.75 (81 % route), 2.6 LUT levels, 69 touch a BRAM pin; families: `xr_reg -> ps_reg` (select -> popcount), `fl_reg -> ob_reg` (control -> compare), `fl_reg -> acc_reg`, BRAM `c_r_reg -> xr_reg`; none critical.
Congestion, as printed [M, `viv.log`]: placer "Post-Placement Estimated Congestion" (region sizes, no numeric level): m26 Global 1x1, Long 1x1, Short N 4x4 / S 2x2 / E 4x4 / W 4x4; m48 the same with Short W 8x8. Router "Number of Nodes with overlaps": m26 85,919 -> 8,493 -> 49 -> 2 -> 0; m48 164,666 -> 16,228 -> 113 -> 2 -> 0; Global V / H routing utilisation m26 3.2 / 4.1 %, m48 7.8 % (H); 35-443 info; **35-447 count 0** in both. (The baseline chip's router level 5, N/S Long 28.0 / 29.6 % [M a2] is a different report; no router-initial Long table was printed for these runs.)
**m70** (280 PE, ~85 % fill, tau17): the Vivado process disappeared during technology mapping (SIGKILL per the coordinator, no OOM message): **killed, cause unknown**. Not shown: routing at 85 % fill. Engines in the bench are unconnected to each other: inter-engine / inter-layer wires are not covered.
Leaf LUT per PE is flat from 31.7 % to 56.4 % fill and leaf slack drops 0.25 ns [M].

## 6. Recommendation: B, component tree and gates (R17, bottom-up)
| level | component | gate before the next level (OOC 7 ns, in context = replicated to >= projected fill) |
|---|---|---|
| 0a | `lpe` binary PE incl. N_neg offset and real code depth | bit-exact bench on 2 real layers (exported 8-b codes -> decoded); in-context route: LUT <= 2,100, no 35-447, reg-reg WNS >= +1 ns (prototype: 2,029, +4.0 ns) |
| 0b | `lpe_i8` (20-b acc, plane shift, sign plane, zero-plane skip) | LUT <= 2,500 in context (replaces the [A] 1.20); bench on block-6 planes |
| 0c | requant lane (DSP, bit-exact `qb_lane_s8` incl. residual add) | <= 150 LUT + 1 DSP; bench vs golden `requant` on all lane-export rows |
| 0d | window former + line buffer per geometry (W 32/16/8/4, s1/s2), code BRAM + address | LUT <= 1.0 k per engine (the [A]); B36 per `rdpipe` |
| 1 | layer engine (n PE + window + lanes + sequencer), one per layer type | whole-layer bit-exact vs golden tensor; route at >= 45 % fill: N/S Long <= 34 % [a2 threshold], WNS >= +0.1, LUT within +10 % of the `rdpipe` row |
| 2 | stage (4-5 chained engines + FIFOs + skip delay) | stage tensor exact; route >= 45 % fill; measured interval within 3 % of the `rdpipe` model |
| 3 | chip (stem, 4 stages, head/FC, code load) | GLS-grade bench >= 100 images, logits exact; 7 ns route; FOM >= 100 |
Order inside level 1: b6.c2 / b6.c1 (31 % of PE, bottleneck) first, then the 5-PE 256-512 channel layers, then stage 1.

## 7. What would make me abandon B
- Bit-exact leaf > 2,500 LUT, or int8 PE > 3,000 LUT (FOM would fall below ~100).
- An engine / stage route at <= 50 % fill with 35-447 or Long congestion >= 40 %: the local-wire premise is wrong.
- Block 6 > 110 kLUT after exact design, or measured interval > 4,400 cycles at the 106-PE point (FOM < 100). Fallback for block 6: event-driven scatter on the 33 % non-zero hq (not evaluated, needs a blind review).
- Candidate A (current array improved) stays at 69-72 [E a2]; candidate C (B + KB 72 + DSP accumulate) is -10 % LUT [E, guess from a1 -8 % / a2 KB 72 -6.8 %], not costed here.


Checker note (PI, corrections take precedence over the text above): re-check reproduced rdpipe byte-identically and hand-verified the per-layer work (b0.c1, b4.c2, b6.c1, b6.c2), the PE sum (106, every layer within T 3,628), the 72-slot row fit, the bounds consistency and the BRAM total (659 of 2,112). Two omissions remain and are carried as design items, not ignored: (1) requant lanes for the fused stem (64 ch) and block-6 hm are not costed (+~4.5k to 11.4k LUT, +23 to 69 DSP [E]); (2) cross-PE partial-sum merge is neither specified nor costed (b6.c2: 1,024 units on 21 PEs do not divide into whole cout groups). Corrected [E]: B at T 3,628 ~333-340k LUT, FOM ~116-119 raw / ~110-113 with the 5 % stall margin, i.e. ~1.7-1.8x the measured 64.7 (estimate vs measurement). Minor: plane-MAC/cycle 46.1k without stem; projected CLB fill ~46 %; rdpipe main() crashes on an empty sweep and T=3628 is a literal. The partial-sum merge must be specified in the leaf (phase 1) and costed at the engine level (phase 2).
