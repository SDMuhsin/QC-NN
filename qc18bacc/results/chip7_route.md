# chip9: opt-hard5 221026d (timing round 5 on chip-v6: broadcast trees balanced and kept as flip-flops, shreg_extract no; window patch tree 3 stages), explore, launch.sh of 221026d (checkout h5_wt), chip_ooc.xdc + -p; gen/rd_cfg.sv md5 2ca14ab7 (same file as chip7 / chip8; file list identical to chip7): ALL PASS
| run (host) | period / clock | verdict | WNS | WHS | TNS | THS | unrouted | route err | 35-447 | DRC err | CLB | LUT | FF | SRL | B36 | B18 | URAM | DSP | hb_warn | P_vectorless |
| chip9_p33 (tau11) | 3.300 / 303.0 MHz | PASS | +0.304 | +0.009 | 0 | 0 | 0 | 0 | 0 | 0 (4 warnings: DPIP-2 3, RTSTAT-10 1) | 58.14 % | 323,460 | 496,896 | 6,349 | 1441 | 76 | 81 | 563 | 3 | 42.3 W |
| chip9_p31 (tau14) | 3.100 / 322.6 MHz | PASS | +0.223 | +0.009 | 0 | 0 | 0 | 0 | 0 | 0 (3 warnings: DPIP-2 2, RTSTAT-10 1) | 58.49 % | 323,429 | 496,810 | 6,349 | 1441 | 76 | 81 | 563 | 2 | 45.0 W |
| ref chip7_p35 (tau11, chip-v6) | 3.500 / 285.7 MHz | PASS | +0.266 | +0.005 | 0 | 0 | 0 | 0 | 0 | 0 | 57.30 % | 322,696 | 470,580 | 6,459 | 1441 | 76 | 81 | 563 | 0 | 39.6 W |
dcp md5: chip9_p33 9fa055ba9e4b5ffca316b9baa6b29b83 (263,907,403 B), chip9_p31 e5e62d5ca2396a39edea3586167bb29a (263,890,506 B).
Runtime: synth 13-14, place 27, physopt 1, route 48 (p33) / 57 (p31) min.  Pre-route estimate: WNS +0.54 / +0.52, WHS -0.23 / -0.25 (fixed by router).
vs chip7_p35: FF +26.3k (synth 496,888 vs 470,609; matches the ~+25k estimate), LUT +0.7k, CLB 57.3 -> 58.1-58.5 %, B36/B18/URAM/DSP equal.
hb_warn (advisory): DSP48E2 BREG not used on 3 / 2 u_lq lane u_mac (DRC DPIP-2); chip8 had PREG pulled out instead (DPOP-3); chip7 0.

Flip-flop checks (route_util_hier, summed over every eng_bcast / rd_rst instance; synth_util is flat):
- eng_bcast: chip7_p35 155 instances, SRL 541, FF 62,778, LUT 1,051 -> chip9 177 instances, SRL 0, FF 84,421, LUT 325-326 (both runs).  Tree stages stayed flip-flops.
- rd_rst: chip7_p35 SRL 0, FF 398 -> chip9_p33 SRL 0, FF 451; chip9_p31 SRL 0, FF 446.
- whole chip SRLs: synth 9,392 -> 8,754, routed 6,459 -> 6,349.
- DONT_TOUCH replicas survived: synth -> routed FF 496,888 -> 496,896 / 496,810 (chip7 470,609 -> 470,580); place phys_opt Equivalent Driver Rewiring
  blocked by Dont Touch on 452 / 448 drivers (chip7_p35 468), added 15-16 / removed 74.  No per-net replica probe run (logs + utilization only).

Worst 200 (fam.py), against chip7_p35 (3.5 ns: worst +0.266, median +0.474, route 2.58 / logic 0.20 ns = 92.8 % route, 0.51 LUTs, fo med 6, 28 hard-block paths):
p33: worst +0.304, median +0.587; mean route 2.12 / logic 0.28 (88.5 % route), 1.27 LUTs, fanout med 5 (max 181), 82 hard-block paths.
  b0.c1 win -> pbuf BRAM DIN 35 (+0.409, route 2.02, 0 LUTs, fo 4, RAMB36); b1.c2 lane 15 (+0.535, 3.3 LUTs); b6.c2 u_bc_bus tree 14 (+0.392, route 2.54, 0 LUTs, fo 5);
  b6.c1 u_bc_p -> pbuf BRAM 12 (+0.422); b0.c2 lane 11 (+0.580, 4 LUTs); b6.c1 u_bc_lp -> CE 11 (+0.609, 4 LUTs, fo 17); b6 sc lane -> DSP A 11 (+0.614);
  b6.c2 u_bc_p tree stage 1 -> 2 10 (+0.304 worst path, route 2.62, 0 LUTs, fo 4); b2 bl -> LUTRAM WADR 8 (fo 181).
p31: worst +0.223, median +0.444; mean route 2.10 / logic 0.28 (88.1 % route), 1.08 LUTs, fanout med 5 (max 164), 62 hard-block paths.
  b6.c2 u_bc_bus tree 44 (+0.279, route 2.55, 0 LUTs, fo 5); b1.c2 bl lane DSP -> fabric 29 (+0.270, route 1.67 / logic 0.77, 4 LUTs, fo 3);
  b6.c1 u_bc_bus tree stage 1 -> 2 19 (+0.223 worst path, route 2.35, 0 LUTs, fo 5); b6.c1 u_bc_p -> pbuf BRAM DIN 16 (+0.382); b4.c2 lane -> DSP B 10 (+0.408);
  b0.c2 lane 10 (+0.480, 3.7 LUTs); u_bc_we -> BRAM WE 8+8 (+0.293 / +0.337, fo 40).
Change vs chip7_p35: the b6.c2 u_chain pe -> R (31 paths, fo 72), win_fmt -> pbuf (14 + 6, fo 40-64, route 2.7-3.05), u_rc dist (10) and cls -> lo_data (10)
families are gone from the worst 200; the broadcast-tree hop got shorter (route 2.8 -> 2.35-2.55 ns, fanout 6 -> 4-5) and the lane DSP -> fabric
paths (3-4 LUTs, about 0.7-0.8 ns logic) now make up 25-50 of the worst 200.  Next limit below 3.1 ns: b6 u_bc_bus stage hops (~2.4-2.55 ns wire, 0 LUTs)
and b0/b1 lane DSP P -> fabric (3.3-4 LUTs).  The WNS of +0.22 at 3.1 ns suggests about 2.9-3.0 ns is reachable with this RTL (not run).
Each run dir here = full fetch: postroute.dcp + rpt/ + status, VERSION, run.cfg, logs, launch/ (shipped package).  hiersum.py = the eng_bcast / rd_rst sum used above.

Same flow on chip-v6 RTL (15d5d6a, chip8, explore): 3.4 ns PASS WNS +0.278 WHS +0.009 (tau16), 3.3 ns PASS WNS +0.169 WHS +0.003 (tau13); LUT 322.7k, FF 470.7-470.9k; worst = the same broadcast-tree stage hops as chip7.

## Independent check notes (2026-12-30)
- RTL (221026d): fresh whole-network bench 64/64 classes and logits exact, 67/67 taps, 3,345.2 cycles/image steady state, first latency 19,944; +bp=70 exact; code fault fails; bin_suite 17/17 with 7 faults failing; b6.c2 engine nominal and +bp 30 exact, merge_drop and res mutants fail; lpe_i8 directed tests and mutants; broadcast copy mapping checked for 765 (copies, stages) combinations; rq / rqw latency constants (6 / 13) used by every consumer; reset tree, program distributor reset, distributed-RAM FIFO, classifier skid buffer traced. Latent: one reset delay chain without shreg_extract (routed rd_rst has 0 SRLs), classifier program ready one cycle stale (safe while no extra beat is sent).
- Routes: shipped package identical to git archive 221026d (127 files); rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; constraint file unchanged, run.cfg differs only in period; clk 3.100 ns in the routed timing summary, exceptions only the reset false path and the period/2 datapath-only port budgets (1.55 ns at 3.1 ns); all 853,265 routable nets routed, 0 critical warnings, 0 removed-sequential messages; RAMB36 1,441, RAMB18 76, URAM 81, DSP 563 as chip-v6 (no trimming); dcp md5 equal in fetch and backup.
- Latent: 2 lane DSPs (b4, b7) take B from a fabric adder without an input register (DPIP-2, meets timing, slack +0.408); 140 nets with no routable loads are DONT_TOUCH replicas without consumers (158 in chip-v6). The reference chip7_p35 was routed from 9cf4e1d, the RTL merged in 15d5d6a.
- Out-of-context caveats (as before): no clock buffer network (OOC clock), stream I/O not pin-validated. Clock = the constraint (322.6 MHz), not the timed Fmax. Power figures in the table are vectorless only.
- chip-v7 = chip9_p31: 3.100 ns, 322.6 MHz, 322.6e6 / 3,345.2 = 96.4k img/s; 96.4k / 323.4k LUT = 298 img/s per kLUT (chip-v6 265, P3 64.7).
