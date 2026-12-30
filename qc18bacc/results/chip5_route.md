# chip6: opt-hard3 3dbde39 (timing round 3 on chip-v4), explore, launch.sh of 3dbde39, chip_ooc.xdc + -p; rd_cfg.sv regenerated at 3dbde39 md5 2ca14ab7: ALL PASS
| run (host) | period / clock | verdict | WNS | WHS | unrouted | route err | 35-447 | CLB | LUT | FF | B36 | DSP | hb_warn | P_vectorless |
| chip6_p45 (tau13) | 4.500 / 222.2 MHz | PASS | +0.581 | +0.005 | 0 | 0 | 0 | 53.44 % | 315,363 | 399,971 | 1441 | 563 | 0 | 30.7 W |
| chip6_p42 (tau16) | 4.200 / 238.1 MHz | PASS | +0.402 | +0.005 | 0 | 0 | 0 | 52.98 % | 315,342 | 399,967 | 1441 | 563 | 0 | 32.9 W |
| chip6_p40 (tau11) | 4.000 / 250.0 MHz | PASS | +0.389 | +0.006 | 0 | 0 | 0 | 53.62 % | 315,374 | 399,967 | 1441 | 563 | 0 | 34.6 W |
A/B at 4.5 ns vs chip-v4 (chip5_p45 +0.399): +0.581 (+0.18, inside the +/-0.5 ns noise band); LUT +409, FF -1.8k, B36/DSP equal.
Runtime (p40): synth 13, opt 2, place 24, physopt 1, route 40, postroute 2 min.
Worst 200 (fam.py), all route-dominated (91-94 % route, mean 0.2-0.3 ns logic):
p40: mean route 2.80 / logic 0.19 ns, 0.99 LUTs, fo med 80 (max 184), 142 hard-block paths.
  bcast->lane 66 (worst +0.389, b0.c2 u_bc_ln tree leaf r_reg -> lane param BRAM DIN, route 2.85 / logic 0.08, 0 LUTs, fo 6);
  u_b6 internal 109 (+0.500, DSP A, 1.3 LUTs, fo 160); stem 13 (+0.581, fo 59); b1->b0 CE 5 (+0.775, 5 LUTs, fo 67).
p42: mean route 2.79 / logic 0.26, 1.78 LUTs, fo med 39 (max 230), 32 hard-block paths.
  u_b6 128 (+0.402, win_fmt e_patch_reg -> wg_data_reg, 0.8 LUTs); b4->b3 eng_bits CE 49 (+0.761, 4.5 LUTs, fo 62); b0 bcast->lane BRAM addr 8.
p45: mean route 2.84 / logic 0.22, 1.40 LUTs, fo med 30 (max 325).
  u_b6 129 (+0.581, u_bc_bus tree r_reg -> cmem BRAM DIN); b1 16 (CE, URAM); b4 pg->win CE 15 (+1.117, 5 LUTs, fo 176); u_rst->stem 7 (fo 216).
WNS ~ +0.4 at 4.2 and 4.0 ns: the limit is below 4.0 ns.  Remaining families are one-hop wires into BRAM/DSP pins (0 LUTs, fanout 6-160):
next lever = BRAM/DSP input registers placed next to the hard block (pipeline the leaf of the broadcast tree into the lane-param BRAM DIN, b6 DSP A), then the
eng_bits CE (4.5-5 LUT levels) as the first logic-dominated family.
Each run dir here = full fetch: postroute.dcp + rpt/ (timing_summary, route_util(_hier), paths200, fam_paths200, hold50, hardblock, drc, congestion, power) + status, logs.

## Independent check notes (2026-12-30)
- RTL (3dbde39): fresh whole-network bench 64/64 classes and logits exact, 67/67 taps, 3,345.2 cycles/image steady state; +bp=30 exact; code fault fails; bin_suite, win_suite and b6.c2 engine benches exact with mutants failing; eng_bcast tree checked standalone for NC 1..64, FO 1/2/6, ST 1..3.
- Routes: shipped package identical to git archive 3dbde39; rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; constraint file identical to chip-v4 apart from the period; TNS/THS/pulse width 0 violations, 0 unconstrained endpoints, 0 critical warnings; RAMB36 1,441, RAMB18 76, URAM 81, DSP 563 identical to chip-v4 (no trimming); routed dcp md5 equal on server and local copy.
- Out-of-context caveats (as before): no clock buffer network (OOC clock), stream I/O not pin-validated, one net with explicit gaps. Power figure in the table is vectorless only.
- chip-v5 = chip6_p40: 4.000 ns, 250.0 MHz, 250e6 / 3,345.2 = 74.7k img/s; 74.7k / 315.4k LUT = 237 img/s per kLUT (P3: 64.7).
