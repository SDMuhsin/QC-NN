# rd7: all-engines route gate (every built layer engine placed together), 7.000 ns, xcvu23p-vsva1365-2-e, Vivado 2024.2
Provenance: **c66ae83** only (main; flow `hw/rd/impl`, harness `hw/rd/gate`, RTL incl. the eng_bits overhead cut 7fe35ab). Shipped with `qc18bacc/hw/rd/impl/launch.sh -c c66ae83 -r rd7b -H 09:dflt,10:explore -t gt_top -f "qc18bacc/hw/rd/rtl/*.sv qc18bacc/hw/rd/gate/harness.sv gen/gt_top.sv" -x qc18bacc/hw/rd/gate/ooc_7ns.xdc -F '*/u_eng/*' -g <GEN>/gt_top.sv`, no overlays (`VERSION`: commit c66ae83ec506, 0 UNCOMMITTED lines; gen/gt_top.sv md5 51adb9fd). Generated top, from the root of a c66ae83 tree (cuda:0):
`for L in b0.c1 b0.c2 b1.c1 b1.c2 b2.c1 b2.sc b2.c2 b3.c1 b3.c2 b4.c1 b4.sc b4.c2 b5.c1 b5.c2 b7.c1 b7.c2 b6.hm; do python3 qc18bacc/hw/rd/tb/export_bin.py /workspace/archive/tmp_root/qc18b/exc200/E6_s0/best.pt <GEN>/$L --layer $L --images 1; done; python3 qc18bacc/hw/rd/gate/mktop.py <GEN> <GEN>/gt_top.sv`
(binary PE counts = export_bin default = rdpipe at T 3,628; eng_i8 geometry from `tb/run_eng.sh`, PE counts b6.c1 13 / b6.sc 2 / b6.c2 27 = mktop default, equal to `python3 -m qc18bacc.compile.rdpipe <ckpt>` at T 3,628 rows b6.c1 13, b6.sc 2, b6.c2 27). Runs R = `/tmp/ckp908/qc18bacc/`: `tau09:rd7b_dflt` (strategy dflt), `tau10:rd7b_explore` (explore), in parallel. Local mirrors (reports + routed dcp): `/tmp/qcnn_scratch/chip/rd7b_{dflt,explore}/`. Numbers [M] from `R/<run>/{status.txt, rpt/*.rpt, rpt/fam_*.txt, viv_a1.log}`.
Flow: each step writes `<step>.dcp`, then `done/<step>` holding the dcp size, only after `write_checkpoint` returned; a resume opens the newest checkpoint whose size matches its marker. Verdict = WNS >= 0, WHS >= 0, 0 unrouted, 0 routing errors, 0 Route 35-447; `hardblock_warn` is advisory.
## Harness (`gate/harness.sv`, `gate/mktop.py`)
20 engines: 16 `eng_bin` (b0.c1 .. b5.c2, b7.c1, b7.c2), `eng_hm` (b6.hm), 3 `eng_i8` (b6.c1, b6.sc, b6.c2); stem not built (its streams are stimulus). Chained as in the network through 34 registered skid links + 3 forks (c1 -> c2, c2 -> next c1, block input forked to c1 + sc for b2 / b4 / b6, residual sc -> c2 and c2 -> next c2 per PE p < min NPE, b5.c2 PE 0 -> hm, hm -> b6.c1 + b6.sc, b6.c2 -> b7.c1 and b7.c2 PE 0). Other stream ends: LFSR stimulus (fixed non-zero start value, din mixed in) / registered observation through ports. Reset: `rstn_in` -> 2 sync regs -> 57 registered replicas -> one `max_fanout 64` register per wrapper / link.
## Result: both strategies PASS at 7.000 ns
| | rd7b_dflt (tau09) | rd7b_explore (tau10) |
|---|---|---|
| CLB | 68,172 / 128,700 = **52.97 %** | 66,485 = **51.66 %** |
| LUT (logic / LUTRAM / SRL) | 306,014 = 29.72 % (277,564 / 21,542 / 6,908) | 306,012 (277,562 / 21,542 / 6,908) |
| FF | 394,482 (19.16 %) | 392,098 (19.04 %) |
| RAMB36 / RAMB18 / URAM / DSP | 1,248 (59.09 %) / 56 / 0 / 537 (40.68 %) | same |
| WNS / WHS | **+0.717 / +0.003** | **+1.355 / +0.004** |
| unrouted / routing errors | 0 / 0 | 0 / 0 |
| Route 35-447 | 0 warnings (detector lines echoed: the one log line with "35-447" is lib.tcl's echoed regexp) | same |
| hardblock_warn (advisory) | 6 | 6 |
| verdict | PASS | PASS |
| minutes synth / place / route | 12 / 22 / 39 | 12 / 22 / 40 |
| power (vectorless, not SAIF) | 18.40 W | 18.36 W |
| DRC | 0 errors; 1 warning RTSTAT-10 (`dout`, OOC port) | same |
Engine LUT (`route_util_hier.rpt`, rd7b_dflt, wrapper rows): b6.c2 57,960 (`u_b6c2/u_eng` eng_i8 **57,937**; explore 57,944), b6.c1 28,615, b1.c2 24,217, b0.c2 23,614, b3.c2 15,039, b2.c2 14,838, b0.c1 14,016, b4.c2 14,000, b1.c1 13,951, b5.c2 13,528, b7.c2 12,826, b7.c1 11,763, b3.c1 11,686, b5.c1 11,678, b4.c1 7,102, b2.c1 7,099, b2.sc 6,933, b6.sc 5,638, b4.sc 4,083, hm 1,911; sum 300,497.
Previous run (ec49c36, before the eng_bits cut; same harness generator, tau09:rd7_dflt / tau10:rd7_explore): WNS +0.809 / +0.885, LUT 346,900 / 346,892, CLB 56.52 % / 56.26 %.
## Worst 200 (`rpt/fam_paths200.txt`, chip) and in-design reg-reg worst 200 (`rpt/fam_focus200.txt`, both ends in `*/u_eng/*`)
- dflt chip worst = harness top reset `r2_reg -> rs_reg[k]` (57 replicas over the die; 29 / 200, +0.717, route 5.02 / logic 0.08 ns, fanout 56); no reset path reaches an engine register. explore chip worst = in-design (below).
- Chip 200: dflt route 97.1 %, 0.38 LUTs, fanout median 160 (max 2,021), 18 into a hard block; explore route 90.0 %, 1.94 LUTs, fanout median 61 (max 365), 124 into a hard block.
| # | in-design family (src -> dst) | worst dflt / explore | n of 200 (d / e) | route / logic ns | LUTs | fanout | hard block | worst path |
|---|---|---|---|---|---|---|---|---|
| 1 | eng_pg -> eng_bcast (b6.c2 program bus, first tree stage) | - / **+1.355** | 0 / 3 | 4.96 / 0.08 | 0 | 34 | no | `u_b6c2 u_pg pl_reg[16] -> u_bc_bus r_reg[0][4][35] D` |
| 2 | wide lane tag -> fabric adder -> DSP A (b6.c2 eng_lane) | +2.221 / +1.896 | 9 / 138 | 3.78 / 0.44 | 1.5 (2 CARRY8) | 60-365 | DSP | `u_b6c2 u_lane u_lq ts_reg (fo 60) -> a11 carry -> u_mac ph_reg A[27]` (4 levels) |
| 3 | eng_col internal (select / write pointer -> group regs) | +2.136 / +2.281 | 13 / 33 | 4.21 / 0.19 | 1-3 | 160-161 | no | `u_b6c2 u_col wp_reg[17][0] -> es_reg[17][1][56] CE` |
| 4 | PE -> eng_col and PE -> PE (b6.c2 `u_acc o_vld` -> `es_reg` CE) | +2.214 (pe->col), +2.262 (pe->pe) / +2.549, +2.611 | 86 / 9 | 4.19 / 0.20 | 1 | 152-160 | no | `g_pe[20] u_acc o_vld_reg -> u_col es_reg[20][0][107] CE` |
| 5 | eng_bcast -> lane-parameter LUTRAM write address | +2.344 / - | 81 / 0 | 4.25 / 0.08 | 0 | 2,021 | no | `u_bc_ln r_reg -> lp / tp_mem WADR0` |
Also: win -> patch-buffer RAMB36 WEA (dflt +2.267, fo 136), eng_pg -> win admission (explore +2.608, 4 LUTs, fo 193).
**eng_bl -> eng_bits before vs after the cut**: ec49c36 worst +1.441 (explore, 76 / 200 in-design, fanout 144, 1.9 LUTs) / +2.548 (dflt, 5 / 200). c66ae83: no path into `u_bits` in either in-design worst 200, so the family is above the 200th path: > +2.522 (dflt) / > +2.705 (explore). The 16 binary engines lost 41.3k LUT (247.7k -> 206.4k; dflt wrapper rows b0.c2 27,431 -> 23,614, b7.c1 17,688 -> 11,763), CLB -3.6 points.
## Ranked fixes (FPGA way; none needed for this gate)
1. Family 2: the wide lane's fabric add before DSP A (`a11` carry chain fed by `ts_reg`, fanout 60) -> register the adder output (one more lane stage; latency is free) or replicate `ts_reg` per lane; 124-138 of the explore worst 200.
2. Family 1: register `eng_pg` outputs once more before the `eng_bcast` tree (or replicate `pl_reg` per tree branch); load-time only, latency free.
3. Families 3 / 4: replicate `o_vld` / `wp` / `sel_q` per column group (max_fanout 32) or decode one stage earlier.
4. Family 5: per-PE-group copies of the lane-parameter write bus in eng_bcast (fanout 2,021 -> ~350), as the code-row bus already has.
5. Chip top (level 2): two-level reset tree (regional register -> engines); per-consumer registered skid on every forked stream (no combined ready across engines).
## Hard blocks (`rpt/hardblock.rpt`, both runs identical; advisory)
DSP48E2 537 / 537 with A / B / M / P registers; RAMB18 56, 0 without; URAM 0; RAMB36 1,248, 3 cells without the output register on both used read ports = hardblock_warn 6: `u_b2sc` win patch buffers `g_pe[0].u_pb/u_ram/mem_reg_1`, `g_pe[1].u_pb/u_ram/mem_reg_3`, `u_b4sc g_pe[0].u_pb/u_ram/mem_reg_3` (timing unaffected; fix = output register on the patch-buffer read).
## Notes
- Power is vectorless on LFSR stimulus, not a sign-off number (no SAIF).
- Harness simplifications: binary per-PE residual links only for p < min NPE; b6.c2 `or` (8 x 19 b) into b7.c2 PE 0 as 8 x 17 b; b5.c2 PE 0 only into hm.

## Independent check notes (2026-12-29)
- All c66ae83 numbers verified against the mirrored reports (status, route_util, route_util_hier, route_status, hardblock, power 18.40 / 18.36 W vectorless).
- dflt chip worst +0.717 is a single harness-reset path (29 of the worst 200 are reset; bcast -> lane 65, pe -> pe 48): "worst path", not "dominates"; it is a gate-harness artifact.
- The ec49c36 comparison used a different harness generator (md5 793196b9 vs 51adb9fd) and 10 uncommitted overlays, so the 41.3k binary-engine LUT drop is not a clean isolation of the eng_bits change; the ec49c36 explore numbers have no local mirror.
- "No reset path reaches an engine register" is checked on the worst-200 lists only. Each run log has 2 CRITICAL WARNING Vivado 12-4439 (report_timing object count), no effect on the verdict.
