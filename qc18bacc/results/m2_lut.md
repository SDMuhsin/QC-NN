# M2 LUT attribution (step 0 for the next RTL candidates), RTL 41da222, routed 7 ns dcp

Measurement only, no design change. [M] = measured on `i7/route.dcp` (read-only Vivado dumps), [E] = estimate with arithmetic, [R] = read from RTL.
Method: per-cell dump (name, ref, input pin -> driver cell) of the leaf cells, then fan-in cone walks from register D pins, stopped at registers / RAM outputs (python on the dump).
A cell is counted once chip-wide. "cell" = netlist LUT2..6 / MUXF / CARRY8; the report's packed LUT count is ~0.88-0.91 of the LUT cells (m1_options.md).
tau-09 `/tmp/ckp908/qc18bacc/opt_m0/`: `m2b_q.tcl`, `m2b_q2.tcl`, `m2b_q3.tcl`, `m2b_q4.tcl` (dump scripts), `m2b_actc0.txt`, `m2b_actc1.txt` (qba2_ctx 0 / 1, 39,413 + 50,589 cells), `m2b_actr.txt` (rest of u_act, 48,131), `m2b_pe.txt` (PEs r5c0, r0c0, r10c5, 9,468 cells), `m2b_peab.txt` (PE r5c0 with driver pins + LUT INIT), `m2b_s.txt` (all 32 `g_s[*].u_m`, 67,752 cells).

## 1. Line buffers + loaders (chip 52,121 packed LUT, 32,768 FF)

RTL: `qb_act2` (hw/rtl/qb_act2.sv, instantiated at qb_top.sv:397), contexts `qba2_ctx` / `qba2_lb`, pre-mux `qba2_pm`, S1 `qba2_s1r`, S2 `qba2_s2r` (qb_act2_net.sv). Live read path under the generate [M, netlist: 4,096 `u_s1/s1_reg` FF, 16 `u_selr` select copies of 39 b, no RPL / S1P copies]: QB_ACT_S1M = 1 + QB_ACT_S2M, i.e. `s1r` = 128 row-homed regs x 32 b = 4,096 b; the `s1` = 192 x 32 b bus (NS1) is tied to 0 (`assign s1 = '0`, qb_act2.sv:280) and is not in the netlist.
The report's row is three different things [M, `m2b_act*.txt`, 138,133 cells = 39,413 + 50,589 + 48,131 dumped]. Cells (LUT-class), 2 contexts x 16,384 lb FF (8 slots x 16 units x 128 b = 2,048 b/slot):
| function | cells | per stored bit (32,768) | what it is |
|---|---|---|---|
| load / shift mux: LUT driving lb FF D | 32,768 (LUT6 19,712, LUT5 5,888, LUT4 2,816, LUT3 4,096, MUXF7 256) | 1.00 | one per bit: sources W, lb[s+1], lb[s+2], lb[s+4] + 2 selects |
| 2nd-level of the same mux (LUT6 4,864 + LUT4 512, inputs are lb FFs, output feeds a load LUT) | 5,376 | 0.16 | wide shift sources |
| write-data select ws ? sdq : rdq (stand-alone LUT2) | 206 | 0.01 | the rest is folded into the load LUTs |
| hold / clear: CE driver LUT1 (clear = R pin of the FF, no LUT) | 256 | 0.01 | |
| **load / shift / write sub-total** | **38,606** | **1.18** | 73 % of the row |
| ctx pre-mux (lb0 / lb1 select): LUT3 9,984 + LUT6 256, filed under u_pm / ctx 1 | 10,240 | 0.31 | fanout 47,040 (mean 4.6 S1 terms each) |
| ctx control, address, remaining count (g_ctx, no lb in cone) | 4,123 | 0.13 | |
| **line-buffer function total (load + pre-mux + control)** | **52,969** | **1.62** | at the measured packing 0.968 (LUT cells -> report LUT, ctx0 20,632 / 21,315) about 51.3 k packed |
Reconciliation with m0_census 52,121 (= ctx0 20,632 + ctx1 31,489 as the tool files them): those two modules hold 21,315 + 32,491 = 53,806 cells, of which 11,077 are read-side cells (S1 10,821 + pre-mux 256 filed in ctx 1) and 42,729 are load / write / hold / control (38,606 + 4,123); the 9,984 pre-mux cells are filed outside the ctx modules (u_pm). So the census row is NOT the same set as my function total: 42.7 k (storage + control, 41.4 k packed) + 11.1 k (S1 / pre-mux filed in ctx 1) = 53.8 k cells = 52.1 k packed; my function total moves the 9,984 u_pm cells in and the 10,821 S1 cells out.
Read side behind it (not in that row): S1 AND-OR 24,535 + 337 cells, S2 gather 7,438, misc 1,058; S1 regs 4,096 FF, act 4,608 b. 46,368 S1-LUT inputs come from lb FFs / pre-mux: 46,368 / 32,768 stored bits = 1.41 S1 inputs per stored bit; each input is a ctx-merged position (pre-mux), so 2.83 per bit position of one context (46,368 / 16,384) [M]. Per S1 bit (4,096): 11.3 candidate terms.
Control copies: `g_lu*.g_ls*.u_l2` 480 FF / ctx; hold = FF CE, clear = FF R, both driven straight from these regs (no per-bit control LUT).
What a change must remove: the 38.6 k load/shift/write cells + 10.2 k pre-mux + 32.8 k FF = ~49 k cells; the S1 AND-OR (24.9 k) only if the read address replaces the 39-pattern select.

Can the storage leave the FFs? Read bandwidth [E from RTL/M]:
- PE array needs 36 B x 16 px x 8 b = 4,608 b / cycle (act_q); S1 level 128 x 32 = 4,096 b / cycle.
- RAMB36 = 72 b / port / cycle (512 x 72): 4,608 / 72 = 64 B36 is only the width floor of act_q. What S1 really reads per cycle is 5 relative slots x 2,048 b = 10,240 b (320 distinct 32-b words, `gen_act2_s2m.build()` [R]; = the 10,240 pre-mux cells), so one S1 register per BRAM lane is NOT viable: the 128 regs read 1,227 distinct (reg, slice) pairs of the 64 slices = 19.2 copies per stored bit, 285-318 lane writes per 512-b quarter line (128 lanes, up to 7 slices of one quarter in one lane). Replacing the old estimate (2.83 / 1.41 per bit ratios do not carry over to a circular layout). Viable layout: 5 slot-copies x 29 B36 = 145 B36, depth 16 of 512 words (3.1 %), bits used 16 x 2,048 x 5 = 164 kb of 5.3 Mb (3.1 %): 286.5 + 145 = 431.5 of 2,112 = 20.4 % (from 13.6 %). Detail, timing and plan: m3_lb_bram.md.
- LUTRAM (SLICEM, 1 bit / LUT / read): 10,240 read bits / cycle = 10.2 k LUTRAM LUTs (64-deep, 16 words used) in SLICEM-only sites, vs 145 B36; competes for the CLB fill (86.9 %), BRAM is 86 % idle: BRAM wins. SRL: not usable (writes land in the middle slots, only head-in).
- Shift becomes an address offset, the ctx select an address bit; the S1 AND-OR and s1r stay (they read the BRAM outputs). Net LUT [E-unsupported]: see m3_lb_bram.md.

## 2. PE sum stage (qbc_pe_acc_u, PP = 1; 1,049 LUT + 56 CARRY8 per PE = 1,105 cells, 3 PEs identical [M])
Cone of the 160 acc FFs back to u_q / nnw_p / stem_p / g3n_p / ctl_p, PEs r5c0, r0c0, r10c5 give identical counts; chip = x128 [M, `m2b_pe.txt`]. All 1,105 cells are filed in the PE hierarchy (no qbc_br cells); 134 k LUT-cells chip-wide.
Cells that take a signal directly (per PE / per lane = /8): NNw operand 320 / 40; stem or g3n 176 / 22; plane 233 / 29; first / neg / valid / acc feedback 320 / 40; none of these (pure adder on u_q) 272 / 34. Cumulative cone signature: plain 16, stem only 24, plane only 1, NNw-without-stem 336, stem+NNw 288, with acc/ctl 56 + 152, +plane 104.
Constant ablation on the netlist (INIT truth tables + CARRY8 propagate, `m2b_peab.txt`, PE r5c0), cells that collapse to a constant or a single-input pass, therefore need not exist (lower bound), versus cells that only lose inputs (still a LUT, packing may or may not free it):
| tied to 0 | collapse (const + single input) per PE | x128 chip | LUTs losing an input per PE |
|---|---|---|---|
| nnw_p = 0 (NNw operand removed) | 64 (8 + 56) | 8.2 k | 320 |
| stem_p = g3n_p = 0 (stem 1,2,4,+-8 packing) | 32 (16 + 16) | 4.1 k | 184 |
| plane = 0 (bit-plane shift) | 62 (0 + 62) | 7.9 k | 233 |
| nnw + stem | 112 | 14.3 k | 408 |
| nnw + plane | 126 | 16.1 k | 553 |
| all three | 174 (24 + 150) | 22.3 k | 641 |
Reconciliation: single-ablation collapse sets overlap only for NNw and stem (8 cells in both): NNw only 56, stem only 24, plane only 62, NNw and stem 8 (NNw 64, stem 32, plane 62 as in the table). nnw+plane 126 = 64 + 62 and stem+plane 94 = 32 + 62 are additive; nnw+stem 112 > 64 + 32 - 8 = 88 and all three 174 > 150 (the union of the three single sets, 56 + 24 + 62 + 8) by 24 cells: those 24 collapse only when NNw and stem are removed together (the two feed the same adder LUTs). The "150" inside "174 (24 + 150)" is const 24 + single-input 150, a coincidence with the union 150. CARRY8: 56 per PE, all three ablations leave their S / DI chains unknown, no CARRY8 disappears (a narrower carry chain was not tested).
Reading: NNw is 8 cells per lane (matches the m1 estimate ~9 / operand: -8.2 k chip) but 320 cells per PE touch it; stem packing 4 per lane (-4.1 k); plane shift 8 per lane (-7.9 k; a Horner shift or a fixed-shift mapping would have to drop these + the neg XOR). They are floors, a re-synthesised narrower datapath can drop part of the "loses an input" cells (m1 estimates -8 k NNw, -15..-25 k Horner stay [E-unsupported] and are now bounded: collapse floor 8.2 k / 7.9 k).

## 3. S write-back data network (all 32 lanes, `m2b_s.txt`, 50,792 u_m cells)
True fan-in cones from `pd_reg` (data), `pm_reg` (mask), `pa_reg` (address) D pins to registers / RAM outputs, shared cells once, 242 cells shared by two lanes' cones [M]:
- cone cells chip-wide **42,334** (pd 41,641, pm 416, pa 277) = 37,310 LUT + 4,480 MUXF7 + 544 MUXF8 (about 33.5 k packed LUT); lanes 0-15: 14,569 (avg 911), lanes 16-31: 27,765 (avg 1,735); outside any cone (RAM merge / forward / compare glue) 8,458 cells (m1: 8.3 k).
- leaves are only g_wbc / g_wbq / g_wbk registers, `ewq` / `efq` enables and g_errk; a few cone inputs are LUT cells outside u_m (g_wbc.hpend / zpend decode, g_errk.q_swa; 218 input refs) and were treated as leaves; 23 cone cells live in another lane's u_m than the lane whose cone reaches them (lane 16 reads lane 17 cells), counted once.
Cells by exact set of source groups reached (unique chip-wide), pd cones:
| source (group) | cells | function |
|---|---|---|
| HQ only (g_wbc ha / hs0 / htp / hct / hpend) | 13,549 | rotate (rup16 by l0) + word AND-OR |
| wbq data + wbk control (fyq / wyq with qstr / qr / qc2) | 11,537 | int8 stream / b6.c2 pixel -> lane select |
| HQD only (hde / hdo / hds / hoy) | 4,669 | HQD rotate, lanes 16-31 only |
| Z only (zb / zy / zct / zkh / zpend) | 3,510 | Z bit gather, lanes 16-31 only |
| merge of >= 2 data groups (HQ+Z 2,079 + 85, HQ+HQD+Z 2,068, HQ+wbq+wbk 2,048, all four 2,046 + 2, HQ+other 18) | 8,346 | source select between groups |
| enable-only (efq / ewq) 28, wbk-only 2 | 30 | decode |
| **pd total** | **41,641** | 13,549 + 11,537 + 4,669 + 3,510 + 8,346 + 30; pm 416 + pa 277 = 42,334 |
(The 248 control-only cells, no data leaf, are not a row: they are inside the rows above, e.g. the 30 decode cells and part of the merges.)
Mask (pm cones, 416): qmall, qm16, HQ / HQD / Z tags; address (pa, 277): qa, htp, hct, zct, g_errk (46 cells reach g_errk, pm 8, pd 2).
By cone shape (pd): single data bit 803, several bits of one family (rotate / AND-OR) 23,665, several families 16,925, control-only 248.
Cumulative reach (a cell counts in every group it sees): HQ 21,895, wbk ctl 15,635, wbq 15,633, Z 9,790, HQD 8,785.
RTL: write-back in qb_top.sv (`g_wbq` 1330 registered fyq / wyq, `b_ef_ew` 1350 rotators rup16 / rup8 and the source select, `g_wbk` 1525 registered controls, `g_wbc` 1769 HQ / HQD / Z staging, `g_errk` 2117); S memory `g_s[*].u_m` (qbt_rf2p).
What a change must remove: the 8.3 k merge cells (source select) only if one source is dropped from the lanes (e.g. Z / HQD staged in FFs: removes lane 16-31's extra ~8.2 k = 4,669 + 3,510 exclusive plus part of the merges); the per-source rotators (13.5 k + 11.5 k) only if rotation is moved off the S-port (e.g. into the write order); each is the m1 candidate (h) -10..-16 k [E-unsupported], now bounded by these cell counts.

## Scope notes
- Cell attribution comes from cone signatures and constant ablation, not from RTL names (the tool files most of these cells under the wrong module).
- The first full `u_act` dump (`m2b_act.txt`, `m2b_act.log`, unbuffered drivers) was slow and is superseded by `m2b_actc0/c1/r.txt`; its vivado session may still be running on tau-09 (not killed by rule).
