# chip7: opt-hard4 9cf4e1d (timing round 4 on chip-v5), explore, launch.sh of 9cf4e1d (worktree h4_wt), chip_ooc.xdc + -p; rd_cfg.sv regenerated at 9cf4e1d md5 2ca14ab7: ALL PASS
| run (host) | period / clock | verdict | WNS | WHS | unrouted | route err | 35-447 | CLB | LUT | FF | B36 | DSP | hb_warn | P_vectorless |
| chip7_p38 (tau13) | 3.800 / 263.2 MHz | PASS | +0.385 | +0.004 | 0 | 0 | 0 | 57.29 % | 322,734 | 470,569 | 1441 | 563 | 0 | 36.5 W |
| chip7_p36 (tau16) | 3.600 / 277.8 MHz | PASS | +0.238 | +0.004 | 0 | 0 | 0 | 56.82 % | 322,737 | 470,576 | 1441 | 563 | 0 | 38.4 W |
| chip7_p35 (tau11) | 3.500 / 285.7 MHz | PASS | +0.266 | +0.005 | 0 | 0 | 0 | 57.30 % | 322,696 | 470,580 | 1441 | 563 | 0 | 39.6 W |
vs chip6 (3dbde39): LUT +7.3k, FF +70.6k (matches the +7k / +70k estimate), CLB 53.6 -> 57.3 %, B36/DSP equal.  Runtime: synth 13, place 26-27, route 44-47 min.
DONT_TOUCH replicas survive (chip7_p38 synth.dcp vs place.dcp, identical counts): win w_we 452, w_addr 3,550, win_fmt wen 62, stem e2g 8 / ce 24 / ye 24,
int8 go/mk 630, u_rst 398, eng_bcast tree r 63,831 (int8 cap_p/o glob pattern miss, 672 in chip5).  Equivalent Driver Rewiring (place phys_opt): Dont Touch
468-484 (chip5 141-143), added 17-18 / removed 69-83 of other registers.
Worst 200 (fam.py): wire-only reg->reg hops inside broadcast trees + DSP cascades; no logic-dominated family left.
p38: mean route 2.52 / logic 0.42 ns (86 % route), 1.70 LUTs, fanout med 6 (max 197), 82 hard-block paths.
  b6 102 (+0.385, b6.c2 win u_bc_p tree stage 0 -> stage 1 r_reg, route 2.99 / logic 0.09, 0.1 LUT, fo 6, D);
  b0 lane->lane 81 (+0.464, DSP P -> fabric, route 1.96 / logic 0.89, 4.0 LUTs, fo 4); u_rst -> stem/pgd 7 (fo 197).
p36: mean route 2.88 / logic 0.14 (95 % route), 0.23 LUTs, fo med 6 (max 165), 20 hard-block paths.
  b6 151 (+0.238, b6.c2 u_bc_bus tree stage 0 -> 1, route 3.01 / logic 0.08, 0 LUTs, fo 6); b0 30 (+0.346, bcast -> lane BRAM WE 8, win 5); b1 DSP out 11 (+0.518, 3.6 LUTs).
p35: mean route 2.58 / logic 0.20 (93 % route), 0.51 LUTs, fo med 6 (max 283), 28 hard-block paths.
  b6 135 (+0.266, win_fmt u_bc_e tree -> pbuf w_addr_reg, 0 LUTs, fo 6); b1 DSP out 21 (+0.450, 3.4 LUTs); cls->lo_data 10; rc FIFO 10; b0 5.
WNS ~ +0.24..0.39 from 3.8 to 3.5 ns: the limit is below 3.5 ns.  Remaining worst = one ~3 ns wire hop between broadcast-tree stages in b6.c2 (fanout 6,
0 LUTs): next lever = more tree stages (shorter hops) or placement-aware tree (stage per clock region) in b6.c2; then DSP P -> fabric (3.4-4 LUTs) in b0/b1 lanes.
Each run dir here = full fetch: postroute.dcp + rpt/ + status, VERSION, logs.  Probe (diagnostic only): tau13 chip7_p38/repl/.

## Independent check notes (2026-12-30)
- RTL (9cf4e1d): fresh whole-network bench 64/64 classes and logits exact, 67/67 taps, 3,345.2 cycles/image steady state (images 32..63); +bp=30 and +bp=70 exact; code fault fails; bin_suite, win_suite, b6 engine and lpe_i8 benches exact with mutants failing; registered ready / full flags, FIFO bypass, admission margins, classifier start gate, OPMODE hold, 3-stage reset tree and URAM read latency re-derived. Test gaps (not bugs): the b6.sc merge_drop mutant is not detected (1x1 layer), the lpe_i8 nowait mutant only by the directed test.
- Routes: shipped package identical to git archive 9cf4e1d (126 files); rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; constraint file identical to chip-v5 apart from the period; TNS / THS 0 over 1,104,250 endpoints, pulse width met; 0 unconstrained endpoints, 0 critical warnings; RAMB36 1,441, RAMB18 76, URAM 81, DSP 563 identical to chip-v5 (no trimming); LUT-as-memory 31,393 (chip-v5 32,620); routed dcp md5 equal on server and local copy.
- Out-of-context caveats (as before): no clock buffer network (OOC clock), stream I/O not pin-validated (59 partial input delays), one net with explicit gaps. Power figure in the table is vectorless only.
- chip-v6 = chip7_p35: 3.500 ns, 285.7 MHz, 285.7e6 / 3,345.2 = 85.4k img/s; 85.4k / 322.7k LUT = 265 img/s per kLUT (P3: 64.7).
