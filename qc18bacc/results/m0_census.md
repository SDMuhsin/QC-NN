# M0 census: resources and cycles of the signed-off accelerator (RTL 41da222, 7 ns routed)

Measurement only, no design change. Part xcvu23p-vsva1365-2-e, Vivado 2024.2, design state `Physopt postRoute`.
Labels: [M] measured on the routed checkpoint / RTL schedule, [Mod] compile-model run (compile/cycles.py, supply.py, static_seq.py hooks), [R] read from RTL.
Chip totals [M]: LUT 608,561 (59.11 %: logic 601,082, LUTRAM 2,240, SRL 5,239), FF 316,422 (15.37 %), CARRY8 16,415 (12.75 %),
RAMB36 286 + RAMB18 1 (13.57 %), URAM 2 (0.57 %), DSP 332 (25.15 %), **CLB 111,885 / 128,700 = 86.93 %** (the binding resource; LUT per CLB = 608,561 / (111,885 x 8) = 68 %, computed from these totals; `i7/rpt/route_util.rpt` also lists 142,700 of 316,422 FFs "driven from outside the CLB").

## 1. Hierarchical utilisation by module family (depth 4, routed dcp)

Evidence [M]: `report_utilization -hierarchical -hierarchical_depth 4` on `i7/route.dcp` of `g23.tar.gz` (reproduced into
`opt_m0/m0_hier_d4.rpt`, identical to the archived `i7/rpt/route_util_hier.rpt`); CARRY8 per family from `opt_m0/carry_names.txt`.
Family = sum of the report's rows of that family at the shallowest level that fixes it. The tool counts a combined LUT pair in both
neighbouring modules, so the family LUTs add up to 624,274 (+2.6 % over the chip 608,561); percent = LUT / 1,029,600 (chip LUT).

| family | RTL file (module) | LUT | % chip LUT | LUTRAM / SRL | FF | CARRY8 | B36 (+B18) | URAM | DSP |
|---|---|---|---|---|---|---|---|---|---|
| PE array, 128 PEs (qbc_pe, hierarchy sites) | hw/rtl/qb_core.sv (qbc_pe, qbc_pe_pop_u, qbc_pe_acc_u, qbc_pe_cmp, qbc_pe_shd) | 241,471 | 23.45 | 0 / 0 | 102,120 | 9,216 | 0 | 0 | 0 |
| qbc_br x8: RTL is register-only (qb_core.sv:74-88, 516 FF / instance = 360 c + 10 nnw + 10 ctl + 136 t2); its 112,680 LUT (14,085 / instance) are flattened logic the tool filed there, mostly PE select/popcount (see 3) | qb_core.sv (qbc_br) | 112,680 | 10.94 | 0 / 0 | 4,128 | 0 | 0 | 0 | 0 |
| **PE array incl. qbc_br: attributed total (all of qbc_br added to qbc_pe); range 241,471 (qbc_pe only, 23.45 %) to 354,151; family rows double-count packed pairs, so the family sum is +15,713 over the chip and 354,151 is itself approximate** | | **354,151** | **34.40** | | 106,248 | 9,216 | | | |
| per PE (128), report sites: qbc_pe 1,886.5 avg + qbc_br 880.3 (112,680 / 128) | | 2,767 | 0.27 | | 830 | 72 | | | |
| code decoders (8 x 36 qbc_dec + NNw) | qb_core.sv (qbc_coldec), qb_dec.sv | 8,064 | 0.78 | 0 / 0 | 0 | 0 | 0 | 0 | 0 |
| line buffers + loaders (2 contexts, 8 x 2048 b line buffer each, in FF) | qb_act2.sv (qba2_ctx x2) | 52,121 | 5.06 | 0 / 0 | 35,598 | 41 (all u_act) | 0 | 0 | 0 |
| act supply select / pipe (S1 AND-OR, premux, S2, act reg) | qb_act2_net.sv (qba2_s1r, qba2_pm, qba2_s2r), qb_act.sv (qba_areg) | 15,793 | 1.53 | 0 / 3,490 | 7,346 | | 0 | 0 | 0 |
| activation memories B1 / B2 + image | qb_top.sv (g_map 8 x qbt_rf2p, g_img 4 x qbt_rfsp), fpga/mem/qb_mem_fpga.sv | 2,612 | 0.25 | 0 / 0 | 4,176 | 0 | 40 | 0 | 0 |
| S / skip store (32 x qbt_rf2p 256 x 128) | qb_top.sv (g_s), qb_mem_fpga.sv | 41,045 | 3.99 | 0 / 0 | 16,736 | 0 | 128 | 0 | 0 |
| weight-code memories (48 x qbt_rfsp 204 x 144) | qb_top.sv (g_wl) | 448 | 0.04 | 0 / 0 | 0 | 72 | 96 | 0 | 0 |
| parameter memory + fetch path (qb_prm: 9 x 240 x 144) | qb_seq.sv (qb_prm) | 19,184 | 1.86 | 0 / 0 | 24,970 | 5 | 18 | 0 | 0 |
| core parameter banks (fused / wide records) | qb_core.sv (qbc_pbank_f, qbc_pbank_w) | 11,227 | 1.09 | 0 / 0 | 11,064 | 84 | 0 | 0 | 0 |
| PPU fused lanes, 256 | qb_lane_f.sv (qbf_lane) | 51,038 | 4.96 | 0 / 1 | 39,682 | 5,120 | 0 | 0 | 256 |
| PPU wide lanes, 32 | qb_core.sv (qbcw_lane) | 11,496 | 1.12 | 0 / 481 | 5,379 | 844 | 0 | 0 | 64 |
| head / FC (pool, FC 128 x 3232 in URAM, 4 head lanes) | qb_head.sv | 11,004 | 1.07 | 0 / 15 | 12,426 | 774 | 0 | 2 | 8 |
| sequencer / control (qb_seq_rt, descriptor memories) | qb_seq_rt.sv | 10,043 | 0.98 | 2,240 / 0 | 4,227 | 205 | 4 (+1) | 0 | 4 |
| replication / distribution copies elsewhere (qb_rtree / qb_rep, g_dist, g_cdp, g_srd_col, g_wbc, u_wc, u_wvc, u_rt, g_rtr, g_creg) | qb_rep.sv, qb_top.sv, qb_core.sv, qb_act2.sv | 24,898 | 2.42 | 0 / 1,152 | 6,143 | 0 | 0 | 0 | 0 |
| everything else (top glue, delay lines, core glue, chip glue) | qb_top.sv, qb_core.sv, qb_chip.sv | 11,150 | 1.08 | 0 / 100 | 42,427 | 54 (incl. g_creg 16) | 0 | 0 | 0 |

Notes: (a) the 3 `qb_rtree` instances of u_act (13,920 LUT, only 834 FF) sit in "distribution copies"; the report files S1 select cones under them, so this row is partly activation select logic.
(b) CLB fill, not any hard block, limits the design: BRAM 13.6 %, DSP 25 %, URAM 0.6 % are all far below LUT 59 % / CLB 87 %.
(c) FFs are cheap here (15 %); 39,586 FFs sit in the top glue (delay lines of write-back / address pipes, qbt_dreg).

## 2. Memory census (every BRAM / URAM, 286 RAMB36 + 1 RAMB18 + 2 URAM288)

Evidence [M]: per-cell primitive list `opt_m0/ram_cells.txt` (289 cells: 96 + 18 + 8 + 2 + 2 (+1 RAMB18) single-copy, 64 + 64 + 16 + 16 mr / mo copies, 2 URAM).
Needed bits [M] from the sign-off program `v6/d6/prog` (`w_rows.txt` 611 x 2304 b, `fc_rows.txt` 3225 x 128 b, `p_rows.txt` 238 x 1296 b, `d_ds.txt` 617 x 80 b)
and the dataflow (S: 65,536 words x 16 b; B1 + B2: 2 x 65,536 b; image 65,536 b). 1 B36 = 36,864 b incl. parity, 1 URAM288 = 294,912 b.

| memory (RTL instance) | logical depth x width x n | bits needed | B36 alloc (bits) | need / alloc | why allocation > capacity |
|---|---|---|---|---|---|
| weight codes (qb_top g_wl, qbt_rfsp) | 204 x 144 x 48 = 1,410,048 b allocated words (16 lanes x 3 depth banks) | 1,407,744 used (611 rows x 2,304) | 96 (3,538,944) | 39.8 % | 144-b word = 2 B36 (72-b port); 204 of 512 words used; each lane reads 144 b per cycle from one of its 3 depth banks (2,304 b / cycle total) |
| S / skip store (g_s, qbt_rf2p) | 256 x 128 x 32 | 1,048,576 | 128 (4,718,592) | 22.2 % | two array copies per memory (read copy mr + old-word copy mo, because the bit-granular write mask needs a read-modify-write), x2; 256 of 512 words, x2; 128 b in a 144-b port pair, x1.125 |
| binary maps B1 / B2 (g_map 2 x 4, qbt_rf2p) | 128 x 128 x 8 | 131,072 | 32 (1,179,648) | 11.1 % | same two copies; 128 of 512 words (x4); 128-b width |
| image (g_img, qbt_rfsp) | 128 x 128 x 4 | 65,536 | 8 (294,912) | 22.2 % | 128 of 512 words; 4 banks for 512 b / cycle stem rows; `ram_cells.txt`: 2 RAMB36 per bank, both ports in 36-b mode (A = B = 36, true dual port), i.e. up to 2 x 72 = 144 b per bank for the 128-b word (bit-level pin mapping not checked; with port A alone it would be 72 b < 128) |
| parameter bank (qb_prm g_bn.g_pm, qbt_rfsp) | 240 x 144 x 9 | 308,448 (238 rows x 1,296) | 18 (663,552) | 46.5 % | 240 of 512 words; 144 b = 2 B36 per macro; 9 macros read in parallel (1,296 b / cycle) |
| sequencer descriptors, both lists together (u_ds + u_de, qbt_rfsp 80 x 624 each) | 80 x 624 x 2 | 98,720 (2 x 617 x 80) | 4 B36 + 1 B18 (165,888) | 59.5 % | `ram_cells.txt`: u_ds = 2 RAMB36 + 1 RAMB18, port A only at 36 / 36 / 18 = 90 b >= 80 b; u_de = 2 RAMB36 at 36 = 72 b < 80 b: 8 bits of u_de are not in a RAM primitive (pruned or mapped to logic; not determined); depth 617 of 1,024 |
| FC store (qb_head g_f128, qbt_rfsp 128 x 3232) | 128 x 3232 (3,225 used x 128 = 412,800; allocated 3,232 x 128 = 413,696) | 412,800 | 2 URAM (589,824) | 70.0 % | 72-b URAM port x 2 for 128 b; 3,225 of 4,096 words |
| **total BRAM + URAM** | | 3,060,096 + FC 412,800 = 3,472,896 (3.47 Mb) | 286.5 B36 (10,561,536 b) + 2 URAM | 29 % (31 % with FC) | allocation = 3.2x the logical capacity, 3.2x the needed bits |

Not in BRAM [M, R]: the two line-buffer contexts (2 x 8 x 2048 b = 32 kb) are FFs / LUT muxes (qba2_ctx 35,598 FF); sequencer fetch lists are LUTRAM (2,240);
act pipes / delay lines are SRLs (5,239). The allocation (11.15 Mb incl. the URAMs) exceeds the logical capacity (3,479,808 b = 3.48 Mb) and the needed bits (3,472,896 b = 3.47 Mb) by 3.2x because of 72-b ports, 512-word granules and the S / B 2-copy RMW scheme (`fpga/mem/qb_mem_fpga.sv`).

## 3. LUT census of one PE (PE row 5, column 0; PE 0's own hierarchy holds 2,290 LUT cells + 72 CARRY8, `opt_m0/pe0_cells.txt`)

Evidence [M]: netlist fan-out cones from `opt_m0/col0_edges.txt` (all leaf cells of column 0: 16 PEs, the column's qbc_br and decoders), classified by the register
group each LUT / CARRY8 reaches (script `scratchpad/colcls.py`, `stage1.py`); logic depth from the source registers. A cell is "private to the PE" when its cone ends only in this PE's FFs, wherever the tool filed it.
Counts are LUT **cells** (netlist LUT2..LUT6), measured for PE row 5: 3,265 = 2,265 filed in its own qbc_pe hierarchy + 1,000 filed in qbc_br (and 72 CARRY8, all in qbc_pe). Measured for PE 0 from `pe0_cells.txt`: 2,290 LUT cells in its hierarchy (LUT6 1,088 + LUT5 568 + LUT3 257 + LUT2 193 + LUT4 184) + 72 CARRY8 + 798 FF; PE 0 vs PE 5 hierarchy counts differ (2,290 vs 2,265; column 0 average 2,267). The report's packed LUT figure is 2,767 per PE on average (1,886.5 + 880.3; O5/O6 pairs share a LUT, ratio 2,767 / 3,265 = 0.85). Everything in the table is measured as a cell count per cone (PE row 5); the function names are attributed from the RTL (`qbc_pe_pop_u`, `qbc_pe_acc_u`) and logic depth, not read from the netlist.
Why the qbc_br LUTs belong to the PE: qbc_br is register-only RTL (qb_core.sv:74-88, 516 FF) yet holds 14,085 LUT / instance; in column 0, 16,000 of its 16,233 LUT cells (98.6 %) have a fan-out cone ending in the FFs of exactly one PE (1,000 per PE x 16), the other 233 are shared (`col0_edges.txt`, script `chk.py`); every layer-1 LUT in the PE (576) feeds a LUT filed under qbc_br (same `i___NNN_i_*` name stem on both sides). So the split of one logic cone across two hierarchy names is the tool's; 354,151 is an attributed total (range 241,471 = qbc_pe only, to 354,151 = all of qbc_br added; not a strict bound because packed pairs are double-counted across rows); the cone evidence supports adding qbc_br apart from its 233 / 16,233 shared cells.
The 576 LUT under `u_pe/g_s0cr.u_ina` per PE: `qbc_reg` is pure FF in RTL (qb_core.sv:38-40, `q <= d`; 288 FF). These 576 LUT cells are exactly the layer-1 LUT6 of the select cone (all 576 feed qbc_br-filed LUTs); Vivado named them after the register their inputs come from. They are not RTL logic of qbc_reg.
RTL: qb_core.sv `qbc_pe` (KB 36, ACC_W 20, CR 1, PP 1). 576 MAC slots = 8 lanes x 72 terms (36 bytes x 2 terms).

| sub-function | LUT cells | CARRY8 | FF | LUT cells / slot | how identified |
|---|---|---|---|---|---|
| rotate / select + XOR + AND (x = t0 & (rot[k] ^ t1)): layer 1 LUT6 x 576, layer 2 LUT5 x 576 | 1,152 | 0 | | 2.00 | layers 1-2 read a_q (4 per cell) and the code bits c_q (k, t0, t1) |
| popcount trees (4 groups x 18 terms per lane, 32 trees): layers 3-6 (LUT3 x 288, LUT3/LUT5 x 192, LUT5/LUT6 x 128, LUT3/LUT6 x 128) | 736 | 0 | | 1.28 | cones ending in u_q (8 x 4 x 5 = 160 FF) |
| group-weighted sum and - NNw (stem weights 1,2,4,+-8, g3n): acc-cone depth 1-6 | 697 | 24 | | 1.21 | RTL qbc_pe_acc_u; n_neg itself is counted once per column in the decoders (qbc_coldec 1,008 / column = 63 / PE) |
| shift by plane + XOR neg: depth 7-9 | 296 | 8 | | 0.51 | |
| accumulate (base = first ? 0 : acc) + sv: depth 10-12 | 56 | 24 | 160 (acc) | 0.10 | 3 CARRY8 per lane |
| comparators b2 (acc >= T', 8 lanes) | 168 | 16 | 8 | 0.29 | cone ending in b2 |
| shadow capture / row-shift / lane-serial mux (u_shd) | 160 | 0 | 160 | 0.28 | cone ending in shd (3:1 mux per bit) |
| S0 input registers (a_q 288), u_q 160, control / NNw copies 22 | 0 | 0 | 470 | | FDRE |
| **PE total** | **3,265** | **72** | **798** (+32 share of qbc_br = 830) | **5.67** (3,265 / 576; 4.80 packed = 2,767 / 576) | |

Check: 1,152 + 736 + 697 + 296 + 56 + 168 + 160 = 3,265 LUT cells; CARRY8 24 + 8 + 24 + 16 = 72; FF 288 + 160 + 160 + 160 + 8 + 22 = 798.
Column 0 totals [M, `chk.py`]: LUT cells in the 16 PE hierarchies 36,274 (36,164 private to one PE, 110 shared), in qbc_br 16,233 (16,000 private, 233 shared), in the decoders 1,080 (shared); 36,164 + 16,000 = 52,164 = 16 x 3,260.25 (PE 5 has 3,265).
Split of the 3,265: select / XOR / AND 35 %, popcount 23 %, weighted sum / n_neg 21 %, shift / accumulate 11 %, comparators 5 %, shadow 5 %.

## 4. Cycles: 3,371 modelled vs ~3,842 RTL

[M] RTL: `QB_CHIP_TB` GLS of the routed netlist (`sim7/vcs/sim.log`): image intervals 3,851 / 3,819 / -, `tiles 600 cycle_mismatch 0` (every tile end equals `sched.txt`), rtl_end = model + 3, interval = model + 4.
Model of the signed-off program `v6/d6/prog/model.txt`: mean 3,844.4 over val[:100] (3,719..3,935); fpga_7ns.md 3,842 over test[:1000]. Throughput interval 3,819 for image 0 (model 3,815); head (3,252 cycles) overlaps the next image (latency only); program load (16,387 host writes) and image load (512 writes, img_free +279, hidden under the previous image) are not in the interval; reset is configuration-time (FF INIT) and adds no per-image cycles.
The 3,370.8 of cycles.md:386 (E6_s0, NW 32, val[:500], network E6_s0) is the ideal list scheduler: window 4, free activation supply, no write-back latency (v1.2). The decomposition below starts from 3,377.6 (same scheduler, network qcacc65_s0, val[:100]); the two start points (difference 6.8) differ in both the network (E6_s0 vs qcacc65_s0) and the validation subset (val[:500] vs val[:100]). Sources are kept apart: [Mod] per-pass columns = qcacc65_s0 model; [M] last column and the 36.0 % block-6 figure = sign-off program `sched.txt`, "image 0" = bench dir `v6/d6/img0` (CIFAR val image 0, model 3,815), which `sim.log` calls "img 1" (the bench ran img60, img0, img61).

### Where the extra ~470 cycles go [Mod], run on qcacc65_s0, val[:100]. This per-pass / per-block decomposition is for qcacc65_s0, NOT the signed-off network (I could not identify its checkpoint: per-image values differ, e.g. image 0 3,831 vs 3,815); only the mean matches (3,848.9 vs 3,844.4 = +4.5). The sign-off RTL schedule `sched.txt` is exact for its own network.

Variants of `compile/cycles.list_schedule` (cumulative): v1.2 3,377.6 -> two array contexts (ctx = 2, as built) 3,479.6 -> + activation supply (config C, qb_act2: map port 512 b, S port 2048 b, cold windows) 3,656.1 -> + RTL write-back latency D = 6 and hm bubble (static_seq.hooks) **3,848.9**.

| pass | array items | v1.2 | + ctx 2 | + supply | + latency D6 | RTL model | RTL img 0 (tile-end frontier) |
|---|---|---|---|---|---|---|---|
| stem | 128 | 136 | 0 | +24 | +6 | 166 | 166 |
| b0.c1 / c2 | 128 / 128 | 128 / 134 | 0 / 0 | +1 / +18 | +7 / 0 | 136 / 152 | 136 / 152 |
| b1.c1 / c2 | 128 / 128 | 128 / 195 | 0 / 0 | +1 / +11 | +7 / -4 | 136 / 202 | 136 / 202 |
| b2.c1 / sc / c2 | 64 / 32 / 128 | 64 / 32 / 137 | 0 / 0 / +81 | +5 / +25 / -13 | +16 / -3 / +104 | 85 / 54 / 309 | 85 / 233 / 130 (sc + c2 = 363; model 54 + 309 = 363) |
| b3.c1 / c2 | 128 / 128 | 128 / 128 | 0 / 0 | +17 / 0 | 0 / 0 | 145 / 128 | 145 / 128 |
| b4.c1 / sc / c2 | 64 / 16 / 128 | 64 / 25 / 143 | 0 / 0 / +21 | +21 / +9 / -9 | 0 / 0 / +8 | 85 / 34 / 163 | 85 / 69 / 128 (sc + c2 = 197; model 34 + 163 = 197) |
| b5.c1 / c2 | 128 / 128 | 128 / 128 | 0 / 0 | +17 / 0 | 0 / 0 | 145 / 128 | 145 / 128 |
| b6.hm | 0 | 80 | 0 | 0 | +23 | 103 | (in b6.c1) |
| b6.c1 | 348 | 374 | 0 | 0 | 0 | 374 | 439 (incl. hm) |
| b6.sc | 46 | 46 | 0 | +22 | +26 | 95 | 280 (approximate; only sc + c2 = 936 is a tile-end sum, model 991) |
| b6.c2 | 680 | 908 | 0 | +1 | -13 | 896 | 656 |
| b7.c1 / c2 | 128 / 128 | 128 / 144 | 0 / 0 | +7 / +19 | +27 / -12 | 162 / 151 | 194 / 162 |
| **image** | 2,914 | **3,377.6** | **+102.0** | **+176.6** | **+192.7** | **3,848.9** (+471.3) | 3,815 (3,799 at last tile end + 16 tail) |

Reading: the +471 are (1) the 2-context limit +102 (almost all b2.c2 +81, b4.c2 +21: the array waits at pass boundaries), (2) activation supply +177 (cold windows and row loads on every binary pass, 1-24 cycles each; b6.sc +22 S-word reads), (3) write-back latency / hm bubble +193 (b2.c2 +104, b7.c1 +27, b6.sc +26, b6.hm +23, b2.c1 +16). Array item cycles are 2,914 of 3,849 (76 %); 935 cycles are drain-bound or idle, of which the v1.2 part (464: b6.c2 +228, b6.hm 80, b1.c2 +67, ...) is already in the 3,371.
Frontier = tile-end increments of `v6/d6/img0/sched.txt` (RTL-exact); different image and checkpoint than the model rows, so rows differ by data-dependent b6 plane skipping (+-100 cycles over images).

**Block 6** (hm, c1, sc, c2): model (qcacc65_s0, attributed) hm 103 + c1 374 + sc 95 + c2 896 = 1,468 cycles = **38.1 %** of 3,849; sign-off RTL img 0: tile-end window 2,068 -> 3,443 = 1,375 cycles = **36.0 %** of 3,815 (hm + c1 439 = 2,507 - 2,068, both tile ends; sc + c2 = 3,443 - 2,507 = 936 is supported, but the sc 280 / c2 656 split is approximate: the two passes interleave and 2,787 is not a tile end in `sched.txt`); b6.c2 needs only 680 array items but takes 896 cycles (wide-lane drain 32 cycles / tile x 8 tiles + shadow stalls), plane skip 28-34 % (data dependent).

## Summary of shares
Top-5 resource consumers (LUT, % of chip LUT 1,029,600): PE array incl. qbc_br 354,151 (34.4 %); line buffers + loaders 52,121 (5.1 %); PPU fused lanes 51,038 (5.0 %, + 256 DSP); S / skip store 41,045 LUT (4.0 %) + 128 B36 (44.8 % of all BRAM); weight-code memories 96 B36 (33.6 % of BRAM, 0.04 % LUT).
Top-3 cycle consumers (model, % of 3,849): b6.c2 896 (23.3 %); b6.c1 + hm 477 (12.4 %); b2.c2 309 (8.0 %) (block 6 total 38.1 % model qcacc65_s0; 36.0 % sign-off RTL image 0).

## Evidence / commands
- tau-09 `/tmp/ckp908/qc18bacc/opt_m0/`: `i7/route.dcp`, `i7/rpt/` (from `~/qb_evidence/fpga_7ns_41da222/g23.tar.gz`, `tar xzf g23.tar.gz ./i7/route.dcp ./i7/rpt`), `m0_hier_d4.rpt`, `pe0_cells_util.rpt`, `ram_cells.txt`, `pe0_cells.txt`, `pe0_edges.txt`, `col0_edges.txt`, `carry_names.txt`, `q1.tcl..q5.tcl` (Vivado batch, `open_checkpoint`, `get_cells -hier -filter PRIMITIVE_LEVEL==LEAF`), `v6/d6/prog/*`, `v6/d6/img0/sched.txt`, `sim7/vcs/sim.log`.
- cycle model: `CUDA_VISIBLE_DEVICES=0 python3 decomp.py <qcacc65_s0/best.pt> <cache> 100 <out>` (calls `Cy.list_schedule` with ctx / `SU.Supply(**ET.CFG_C)` / `SS.hooks(prog, 6)`; scratch script, outputs `decomp_s0.txt`); qcacc65_s1 gives 3,786.4; static-order per-image model values in `model.txt`.
- Existing docs: `results/cycles.md` (3,370.8), `results/supply.md` (C0 / C steps), `results/fpga_7ns.md`.
