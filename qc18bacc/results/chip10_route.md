# chip12: opt-hard8 298d8ff (timing round 8 on chip-v8 a2cafc6: 14 RTL files changed, no new file), explore, launch.sh -c 298d8ff from a clean worktree, chip_ooc.xdc + -p; gen/rd_cfg.sv md5 2ca14ab7 (same file as chip7-11); 58-file source list identical to chip10; shipped package 128 files
| run (host) | period / clock | verdict | WNS | WHS | TNS | THS | unrouted | route err | 35-447 | DRC err | CLB | LUT | FF | LUTRAM | SRL | B36 | B18 | URAM | DSP | hb_warn | P_vectorless |
| chip12_p25 (tau11) | 2.500 / 400.0 MHz | PASS | +0.060 | +0.010 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 62.97 % | 326,335 | 590,076 | 24,990 | 3,645 | 1441 | 76 | 81 | 563 | 2 | 57.1 W |
| chip12_p24 (tau10) | 2.400 / 416.7 MHz | PASS | +0.069 | +0.001 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 64.09 % | 326,616 | 590,801 | 24,990 | 3,645 | 1441 | 76 | 81 | 563 | 22 | 59.4 W |
| ref chip10_p26 (tau11, chip-v8) | 2.600 / 384.6 MHz | PASS | +0.103 | +0.005 | 0 | 0 | 0 | 0 | 0 | 0 | 63.38 % | 326,040 | 573,867 | 24,934 | 5,613 | 1441 | 76 | 81 | 563 | 0 | 54.7 W |
| ref chip10_p25 (tau13, chip-v8) | 2.500 / 400.0 MHz | PASS | +0.041 | +0.002 | 0 | 0 | 0 | 0 | 0 | 0 | 62.12 % | 326,543 | 575,092 | - | 5,613 | 1441 | 76 | 81 | 563 | 16 | 57.3 W |
dcp md5: chip12_p25 020877903d0900d48f9e4b680da466d6 (281,145,493 B).  Runtime: synth 14, place 33, physopt 3, route 54 min.  Pre-route estimate WNS +0.21.
Size: synth FF 590,072 vs chip-v8 573,887 = +16.2k; synth LUT 332,836-332,886 vs 334,720-335,196 = -2.3k.  Routed LUT +0.3k vs chip10_p26, CLB 63.0 %.
I have no chip-v9 netlist to compare against, so these deltas are vs chip-v8 a2cafc6.  The brief expected +6-10k FF vs chip-v9.
hb_warn 2 (advisory): 1 RAMB36 (b0.c1 pe[4] u_cmem) without DOA_REG / DOB_REG.
Copies (route_util_hier sums, chip10_p26 -> chip12_p25):
- eng_fifo: FF 5,331 -> 7,515, SRL 0.
- rd_fifo: FF 25,065 -> 28,342, SRL 0.
- eng_bcast: FF 121,910 -> 123,266.
- rd_rst: FF 368 -> 742.
- rd_rs: FF 1,754 -> 2,128.
All SRL 0, LUTRAM unchanged (eng_fifo 1,848, rd_fifo 11,128).
Synth -> routed FF 590,072 -> 590,076.  Equivalent Driver Rewiring blocked by Dont Touch on 803 drivers (chip10_p26 423), so the replicas survived.

Worst 200 (fam.py), chip12_p25 at 2.5 ns against chip10_p26 at 2.6 ns:
- chip10_p26: worst +0.103, median +0.283; mean route 1.86 / logic 0.28 (87.0 % route), 1.05 LUTs, fanout median 16, 14 hard-block paths.
  Families: cls pr -> pp 28; u_bc_p tree 28 (+ 5); stem 58 (ye / win / e2g); b4 bl -> WADR0 8 (fanout 360).
- chip12_p25: worst +0.060, median +0.197; mean route 1.57 / logic 0.53 (74.6 % route), 2.50 LUTs, fanout median 456 (max 456), 6 hard-block paths.
  - stem rwd_reg -> win_reg R: 117 paths, +0.106; route 1.46 / logic 0.65, 3 LUTs, fanout 456.
  - stem rwd_reg -> cy_reg: 12 paths, +0.133; 4 LUTs, fanout 456.
  - b2 sc bl rpd_reg -> raw_a_reg: 7 paths, +0.060 (worst path); route 2.17, 1 LUT, fanout 91.
  - b3 / b0 bl rpd -> raw: 10 + 5 paths, fanout 90.
  - cls pr -> pp: 6 paths, +0.181, 4 LUTs.
  - stem win_reg: 5 paths; b6 hm bl: 5 paths.
Change: the u_bc_p tree hops (33 -> 0) and cls pr -> pp (28 -> 7) have left the worst 200.  stem now holds 143 of the 200 (58 in chip10_p26).
The new limiter is a single net: stem rwd_reg, fanout 456, driving win_reg resets and cy_reg through 3-4 LUTs.  It holds 129 paths, still with
+0.106 ns margin at 2.5 ns.  The worst path, though, is the bl rpd_reg -> raw_a_reg hop (fanout 90, 1 LUT, about 2.2 ns of wire).
Next levers: replicate stem rwd_reg (fanout 456 -> ~30 per copy) and bl rpd_reg (fanout 90).
At 2.5 ns, chip12_p25 has +0.060 against chip10_p25's +0.041 (explore): within run-to-run noise, not a clear gain.
chip12_p24 at 2.4 ns (416.7 MHz) PASS: dcp md5 75ffbb7eb589d7f8dc9c14d80e2b161f (283,207,731 B).
  Runtime: synth 14, place 34, physopt 1, route 65 min.  Pre-route estimate WNS +0.24.
  hb_warn 22 (advisory): 11 RAMB36 without DOA_REG / DOB_REG.  Copies as in p25 (eng_fifo FF 7,515, rd_fifo 28,342, all SRL 0).  Dont Touch on 764 drivers.
  Worst 200: worst +0.069, median +0.200; mean route 1.65 / logic 0.38 (81.4 % route), 1.80 LUTs, fanout median 90 (max 456), 16 hard-block paths.
  - bl rpd_reg -> raw_a_reg in b1 / b0 / b2 / b6 hm: 10 + 11 + 9 + 12 paths, +0.069 (worst path); route about 1.9-2.0, 1 LUT, fanout 90-130.
  - stem rwd_reg -> win_reg R: 41 paths, +0.155; 4 LUTs, fanout 456.
  - b6.c2 out u_f -> b7 LUTRAM WE: 16 paths, fanout 163.
  - b6.c2 pe chain: 11 + 6 paths, +0.085; 3.6 LUTs.
  - b6 pg cfg_nch: 6 paths, 4 LUTs.
  - u_bc_p: 5 paths.
  Counts in the worst 200: cls 21, stem 53, u_bc_p 5.
  At 2.4 ns the worst paths are spread out, and none is below +0.069.  The most common limiter is the bl rpd_reg -> raw_a_reg wire hop
  (fanout 90-130, 1 LUT, about 2 ns of route), with the stem rwd_reg (fanout 456) next.
  Both are replication candidates.
Each run dir here = lean fetch: postroute.dcp + rpt/ + status, VERSION, run.cfg, logs (+ launch/ = shipped package, 0.7 MB).

Same flow on chip-v8 / v9 RTL (a2cafc6): 2.55 ns explore WNS +0.126, 2.5 ns explore +0.041 and spread +0.074 (CLB 67.5 %), all PASS.

## Independent check notes (2026-12-31)
- RTL (298d8ff): fresh whole-network bench 64/64 exact, 67/67 taps, 3,345.2 cycles/image steady state, first latency 19,963 (+1 for the classifier stage); +bp=30 and +bp=70 exact; code fault fails; bin_suite 17 layers + threshold-lane bench with 7 faults failing; win_suite 19 with 6 mutants failing; b6 engines nominal and +bp 30 with mutants failing (b6.sc merge_drop has no effect on that 1x1 layer, as in earlier rounds); lpe_i8, binary lpe, rq / rqw with mutants failing. Classifier adder tree restaged with the identical sum (mod 2^SW), FL 7, output-FIFO start margin 19; stem ring / window copies, per-PE start copies, code-RAM read address 3 stages with the same row-to-code offset, chunked FIFO copies traced. Latent: a few DONT_TOUCH copies drive nothing (stem ye, lpe_acc merge flag where MERGE=0); sequencer limits registered one cycle after a config load (configuration is static while busy); per-chunk FIFO output drivers are disjoint slices (accepted by Vivado, no multi-driver message).
- Route chip12_p24: shipped package identical to git archive 298d8ff; rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; constraint file and file list identical to chip-v9, run.cfg differs only in the period; 2.400 ns applied, no_clock 0, unconstrained internal endpoints 0; 934,973 of 934,973 nets routed, 0 route errors; DRC only RTSTAT-10 (3,007 nets without routable loads, chip-v9 2,320); 0 critical warnings; RAMB36 1,441, RAMB18 76, URAM 81, DSP 563 (no trimming); synth FF +16.2k vs chip-v9; dcp md5 75ffbb7eb589d7f8dc9c14d80e2b161f equal in fetch and backup.
- Latent: 11 code-memory RAMB36 (22 advisory messages) run without their output register; their read path goes straight into fabric (worst +0.185 ns); WHS +0.001 ns (50 worst hold paths <= +0.009), met with no margin, out-of-context clock with no uncertainty; functional evidence is RTL-level plus the SAIF run of the routed netlist (class check on every image).
- chip-v10 = chip12_p24: 2.400 ns, 416.7 MHz, 416.7e6 / 3,345.2 = 124.6k img/s; 124.6k / 326.6k LUT = 381 img/s per kLUT (chip-v9 353, P3 64.7).
