# chip10: opt-hard6 a2cafc6 (timing round 6 on chip-v7: program-loader trees 4 stages with lower fanout; new rtl/rd_rs.sv), explore, launch.sh of a2cafc6 from a clean clone (its own impl scripts), chip_ooc.xdc + -p; gen/rd_cfg.sv md5 2ca14ab7 (same file as chip7-9). Source list = chip_src.sh at a2cafc6 (58 files = chip9 list + rd_rs.sv after rd_fifo.sv); shipped package 128 files under src/ incl. src/qc18bacc/hw/rd/rtl/rd_rs.sv: ALL PASS
| run (host) | period / clock | verdict | WNS | WHS | TNS | THS | unrouted | route err | 35-447 | DRC err | CLB | LUT | FF | SRL | B36 | B18 | URAM | DSP | hb_warn | P_vectorless |
| chip10_p29 (tau11) | 2.900 / 344.8 MHz | PASS | +0.258 | +0.007 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 62.93 % | 325,800 | 573,942 | 5,613 | 1441 | 76 | 81 | 563 | 0 | 49.2 W |
| chip10_p28 (tau14) | 2.800 / 357.1 MHz | PASS | +0.239 | +0.003 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 63.13 % | 325,736 | 574,170 | 5,613 | 1441 | 76 | 81 | 563 | 0 | 50.9 W |
| ref chip9_p31 (tau14, 221026d) | 3.100 / 322.6 MHz | PASS | +0.223 | +0.009 | 0 | 0 | 0 | 0 | 0 | 0 | 58.49 % | 323,429 | 496,810 | 6,349 | 1441 | 76 | 81 | 563 | 2 | 45.0 W |
dcp md5: chip10_p29 abede369a35ded561ad73d2f402da5ae (277,430,533 B), chip10_p28 2c699f33eb3d45f2e6f7203a89ce4d36 (279,223,244 B).
Runtime: synth 14, place 30-31, physopt 1-3, route 55-56 min.  Pre-route estimate: WNS +0.51 / +0.32, WHS -0.24 / -0.21 (fixed by router).
vs chip9 (221026d): synth FF 573,887 vs 496,888 = +77.0k (matches the ~+77k estimate); routed LUT +2.4k, CLB 58.0-58.5 -> 62.9-63.1 %; B36/B18/URAM/DSP equal.
hb_warn 0 on both (all DSP / BRAM / URAM stages registered).
Flip-flop checks (route_util_hier sums): eng_bcast 197 instances, SRL 0, FF 121,910 (chip9 177 / 0 / 84,421); rd_rst SRL 0, FF 363-368; rd_rs 22 instances,
SRL 0, FF 1,749-1,754; whole chip SRL synth 7,945, routed 5,613.  Synth -> routed FF 573,887 -> 573,942 / 574,170 (replicas kept); place phys_opt
Equivalent Driver Rewiring blocked by Dont Touch on 416 / 406 drivers.

Worst 200 (fam.py) vs chip9_p31 (3.1 ns: worst +0.223, median +0.444, route 2.10 / logic 0.28 = 88.1 % route, 1.08 LUTs, fo med 5, 62 hard-block paths;
families b6 u_bc_bus tree hops 44 + 19 (route 2.35-2.55, 0 LUTs, fo 5), b1 lane DSP -> fabric 29 (4 LUTs), b6 u_bc_p -> pbuf BRAM 16, u_bc_we -> BRAM WE 16):
p29: worst +0.258, median +0.419; mean route 2.06 / logic 0.21 (90.9 % route), 0.61 LUTs, fanout med 74 (max 373), 23 hard-block paths.
  b0 u_r (rc FIFO) rv_ -> LUTRAM WE 4 x 16 = 64 (+0.316, route 2.1-2.2, 0 LUTs, fo 164); b7 bl -> out LUTRAM WADR3 16 (+0.443, fo 164);
  b6.c1 u_bc_p tree 16 (+0.319, route 2.33, 0 LUTs, fo 4); cls pr_reg -> pp_reg 13 (+0.278, route 1.48 / logic 0.80, 4 LUTs, fo 3);
  pgd u_rs o_vld -> CE 10 (+0.354, fo 32); b4 lane -> bl CE 8; b6.c1 lane u_lq -> DSP A 7 (+0.406, 2 LUTs); worst path b7.c2 pe row_d_reg -> u_cmem ar1_reg (+0.258, route 2.32).
p28: worst +0.239, median +0.380; mean route 2.00 / logic 0.15 (93.1 % route), 0.35 LUTs, fanout med 10 (max 357), 40 hard-block paths.
  b6.c2 u_bc_p tree stage 2 -> 3 45 (+0.239 worst path, route 2.13, 0 LUTs, fo 5); b4 sc bl -> LUTRAM WADR3 40 (+0.311, route 2.16, 0 LUTs, fo 357);
  b7 u_r rv_ -> LUTRAM WE 16 (+0.392, fo 164); b6.c2 lane u_lq -> DSP A 13 (+0.244, route 1.37 / logic 0.61, 2 LUTs); b3 win -> BRAM DIN 10 (+0.255);
  b6.c2 chain pe -> DSP C / BRAM 10 (+0.263); b0 u_bc_ln tree 9 (+0.308, fo 3); b6.c1 col iwe -> CE 8 (+0.270); b2 lane -> DSP B 8 (+0.300).
Change vs chip9_p31: the u_bc_bus tree hops (63 paths) are gone from the worst 200 (0 u_bc_bus paths in either run), the b1 lane DSP -> fabric family (29)
is gone (lane -> DSP A/B paths left are 2 LUTs, 0.5-0.6 ns logic); route-dominated again (91-93 %), fewer LUTs per path (0.35-0.61), fewer hard-block paths.
Limit at 2.8 ns: single wire hops of about 2.0-2.3 ns with 0 LUTs: u_bc_p tree stages in b6, and high-fanout (164-373) write enable / write address of
LUTRAM FIFOs (u_r rv_ -> WE, bl -> WADR3).  Next lever: replicate the LUTRAM WE / WADR drivers (fanout 164-373 -> ~40) and one more u_bc_p stage in b6.
WNS +0.24 at 2.8 ns suggests about 2.6-2.7 ns is within reach of this RTL (not run).
Each run dir here = lean fetch: postroute.dcp + rpt/ + status, VERSION, run.cfg, logs (+ launch/ = shipped package, 0.7 MB, made at launch).

Same flow on chip-v7 RTL (221026d, chip9, explore): 2.9 ns PASS WNS +0.171 WHS +0.004 (tau16); 3.0 ns FAIL WNS -0.278, 2 nets partly routed (placement outlier: post-place WNS estimate -0.34 vs +0.46 at 2.9 ns, post-place phys_opt 109 min; b6 sc lane register -> DSP A). The same RTL passes at 2.9 ns, so this is a placement-quality outlier, not an RTL limit.

## Independent check notes (2026-12-30)
- RTL (a2cafc6): fresh whole-network bench 64/64 classes and logits exact, 67/67 taps, 3,345.2 cycles/image steady state, first latency 19,962; +bp=30 exact; code fault fails; bin_suite, win_suite, b6 engine (nominal, +bp 30, mutants), lpe_i8, binary lpe, rq / rqw (mutants fail); new register slice rd_rs checked with a random back-pressure bench (20,000 words in order, mutant fails); code-write contract (ld_code one cycle after ld_we / ld_addr), rq latency constants 4 / 8, FIFO local reset release, URAM read latency 4, classifier program ready traced. Latent: a FIFO push in the reset-release cycle would be dropped (unreachable), window write -> pixel-ready margin is 2 cycles without an assertion, one code read-address chain without shreg_extract.
- Routes: both shipped packages identical to git archive a2cafc6 (128 files, incl. rtl/rd_rs.sv); rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; constraint file identical to chip-v7; run.cfg differs from chip-v7 only by the period and the added rd_rs.sv (rq_pkg before rq_lane); clk 2.800 ns (357.143 MHz) in the routed timing summary, check_timing no_clock 0 and unconstrained internal endpoints 0; 922,944 of 922,944 routable nets routed; DRC only RTSTAT-10 (nets without routable loads); 0 critical warnings; RAMB36 1,441, RAMB18 76, URAM 81, DSP 563 as chip-v7 (no trimming); 22 rd_rs instances present; dcp md5 2c699f33eb3d45f2e6f7203a89ce4d36 equal in fetch and backup.
- Latent: hold margin thin (WHS +0.003 ns, met); power in the table is vectorless only; out-of-context caveats as before (no clock buffer network, stream I/O not pin-validated); clock = the constraint, not the timed Fmax.
- chip-v8 = chip10_p28: 2.800 ns, 357.1 MHz, 357.1e6 / 3,345.2 = 106.8k img/s; 106.8k / 325.7k LUT = 328 img/s per kLUT (chip-v7 298, P3 64.7).
