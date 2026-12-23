# rd3: route gate for level 0c `rq_lane` and level 0d `win`, 7.000 ns, xcvu23p-vsva1365-2-e, Vivado 2024.2

Code: `git archive d5e35a2 qc18bacc/hw/rd qc18bacc/compile` + VERSION (= d5e35a2) in each run dir; no repo RTL edited. Flow = rd1/rd2 flow (OOC synth `-keep_equivalent_registers`, `opt_design -hier_fanout_limit 512`, place, `phys_opt AggressiveFanoutOpt`, route, `phys_opt`). Run dirs `/tmp/ckp908/qc18bacc/rd3/<run>/` (`viv.log`, `rpt/*.rpt`): `tau09:s_lane`, `tau09:s_win8` (b6.c2), `tau09:s_win0` (b0.c1), `tau10:c1` (context). All numbers [M] unless tagged [E].
Harness = scaffolding, `/tmp/claude-0/s/234660785637/scratchpad/rd3/`, md5 (prefix): `rd3_harness.sv` 3116879f, `flow.tcl` bc3ea4fb, `clk.xdc` e12a9408, `run.sh` b93dbcdd, `bin.py` faddfd45, `collect.sh` e6781fb9, `bram_post.tcl` b8d47afb, `acc_census.tcl` 3476b69a, `cells.tcl` d39454b3, `insp_pb.tcl` 6fa8b137, `pkg.tar` 4158166e.
Win geometries (generics): b6.c2 K3 S1 W4 H4 NB16 INB8 NPE27; b0.c1 K3 S1 W32 H32 NB2 INB1 NPE6; context also b2.c2 (W16 H16 NB4 NPE5) and b4.c2 (W8 H8 NB8 NPE5), taken from the scratch `syn_b*.txt` geometry lines, not re-derived from the compiler.

## Verdict (pre-committed gate): PASS on every item
| item | limit | measured | |
|---|---|---|---|
| 35-447 | none | 0 (`c1/viv.log`; 0 x 35-443) | pass |
| leaf reg-reg WNS per family | >= +1.0 | win internal +2.332, win->PE +3.734, PE->win +4.993, PE->lane +3.114, lane internal +3.714 (`c1/rpt/<family>.rpt`) | pass |
| unrouted | 0 | 0 routing errors, 762,890 / 762,890 routable nets fully routed (`c1/rpt/route_status.rpt`; 1 net "with explicit gaps", as rd1/rd2, not investigated) | pass |
| BRAM output regs absorbed | all | all 1,791 RAM cells: read port has its output register = 1 (below) | pass |
| win LUT / engine | <= 1,000 | b6.c2 340-341, binary 141-152 | pass |
| rq_lane LUT / lane | 150 budget, fail > 300 | 163 single, 171 in context (all 240 lanes 171) | **cost finding (+13 / +21 over 150), not a fail** |
Gate run `c1` is the only context run; no run died, no retry, fill never lowered.

## 1. Single instances (`s_lane`, `s_win8`, `s_win0`; harness registers the stimulus, folds / XORs every output)
| | rq_lane | win b6.c2 (27 PE) | win b0.c1 (6 PE) |
|---|---|---|---|
| LUT (hier row) | **163** = 152 logic + 11 SRL | **340** = 295 logic + 32 LUTRAM + 13 SRL (row 1,636 minus 27 x 48 harness fold LUT sitting in the `u_pb` rows, `s_win8/insp.out` cell names `g_st[].f`) | **144** = 135 logic + 9 SRL |
| FF | 108 | 18,920 (of which `dly` 15,552, `wg_data` 2,016) | 4,938 |
| LUTRAM / SRL | 0 / 11 | 32 (8 RAM128X1D) / 13 | 0 / 9 |
| B36 / B18 | 0 / 0 | 222 B36 (216 patch + 6 ring) / 0 | 24 / 3 |
| DSP / CARRY8 | 1 / 6 | 0 / 22 | 0 / 22 |
| WNS / WHS (all paths) | +3.424 / +0.014 | +3.419 / +0.010 | +3.422 / +0.010 |
| leaf reg-reg worst | +4.750 (lane_lane) | +4.821 (win_win) | +5.275 (win_win) |
| route status | 0 errors | 0 errors | 0 errors, 0 x 35-447 |
Yosys [E] said lane 220, win 125-333: Vivado lane 163 (below Yosys, above budget), win b6.c2 340.
- Lane split (`s_lane/rpt/route_util_hier.rpt`): `u_mac` 80 LUT + 18 FF + 1 DSP (the C-port correction mux `c1` and the `x1` / `k1` registers), lane top 72 logic + 11 SRL, `rq_fin` / `rq_win` fold into the top (0 rows). Fabric registers left: s4 19, rs3 17, x1 16, t4 16, h3 16, y_o 14 (`s_lane/cells.out`). Fabric arithmetic: 6 CARRY8 (x = bias +- acc, window shift s, compare). The multiply and the p = m2 + c1 add are inside the DSP: no multiplier or accumulate CARRY8 in fabric.
- DSP48E2 properties (`s_lane/rpt/dsp_props.rpt`): AREG **2**, BREG 1, CREG 1, DREG 1, ADREG 1, MREG 1, PREG 1, OPMODE/ALUMODE/INMODE regs 0 (static), USE_MULT MULTIPLY, AMULTSEL A, BMULTSEL B. AREG 2 = Vivado absorbed the harness stimulus register of `m` as A1 on top of the RTL `a1`; a real engine feeding `m` from a parameter register gets the same absorption only if that register is a plain FF.
- BRAM (`s_win8/rpt/bram_props.rpt`, `bp.out`: read port found from the DOUT pins that drive nets): 222 B36 are TDP 36-wide, read on port B, DOB_REG 1 (port A, unused for read: DOA_REG 0). `s_win0`: 24 B36 + 3 B18 are 72 / 36-wide SDP, both DOA_REG and DOB_REG 1.
- Byproduct: of the single-win b6.c2 1,636 LUT, 1,296 are my fold stage; the win's own logic is 340.

## 2. In context (`tau10:c1`): 4 x b6.c2 engines + 3 x b0.c1 + 2 x b2.c2 + 2 x b4.c2 = 11 engines, 108 lpe_i8 + 38 lpe PEs, 240 rq_lane
Per engine: win -> real chain (lpe_i8_chain / lpe_chain; a_in from the win, mk_* from the win, closed handshake start = pix_rdy, win start = start && ready) -> lanes (32 per b6.c2, 16 per binary engine; lane j takes slice j%8 of o_sum of PE 7j mod NPE and its o_vld, sign-extended to 20 b). Stimulus per engine from a 288-b bank `w`, a 72-b bank `h` and a 256-b lane bank `lw` (shift + feedback of the engine's own outputs); all PE, win and lane outputs enter the registered XOR tree; nothing constant. Lane count / fill choice are mine (the task gave none).
- Chip (`rpt/route_util.rpt`): CLB LUT 343,319 (33.34 %), FF 389,342 (18.91 %), CARRY8 3,090, **CLB fill 57.15 %** (73,546 / 128,700; gate >= 46 %), **B36 1,770 + 21 B18 = 1,780.5 tiles of 2,112 (84.3 %)**, **DSP 1,104 / 1,320** (864 PE in one property set as rd2, 240 lane in one property set `LANE` as section 1).
- Timing (`route_timing.rpt`): **WNS +0.932, WHS +0.006, TNS 0.000**, 0 failing of 925,113 setup endpoints. WNS is a harness path: `w_reg -> ld_code BRAM DIN` (stim_leaf, +0.932, route 5.0 ns, fanout 32-36). Leaf reg-reg worst (200 paths each, `unique_pins`):
| family | worst / 200th | route / logic | LUT lvls | fanout med / max | hard block | top source -> dest |
|---|---|---|---|---|---|---|
| win internal | +2.332 / +3.561 | 3.19 / 0.08 (97.6 % route) | 0.0 | 40 / 176 | 197 of 200 (BRAM WEA / ADDR) | `wg_we_reg -> mem_reg_bram/WEA` 36, `wg_addr_reg -> mem_reg_bram/ADDR` 89 (top 8 listed) |
| win -> PE (win cells to PE / chain cells) | +3.734 / +5.994 | 1.13 / 0.13 (89 %) | 0.5 | 1 / 25 | 0 | `dly_reg -> a_q_reg` 108, `done_reg -> go_q_reg` 73 |
| PE -> win | +4.993 / +5.867 | 0.96 / 0.26 (79 %) | 1.6 | 9 / 19 | 0 | `mrem_reg -> addr_r_reg` 129, `ready_reg -> pcnt_reg/CE` 52 |
| PE -> lane | +3.114 / +3.886 | 2.39 / 0.41 (85 %) | 2.7 | 2 / 4 | 191 of 200 (DSP B) | `o_sum_reg -> DSP B` 191 (x = bias +- acc, then B), `o_sum_reg -> x1_reg` 9 |
| lane internal | +3.714 / +4.207 | 1.85 / 0.87 (68 %) | 5.7 | 4 / 22 | 170 of 200 (DSP out) | `DSP P -> s4_reg` 170 (window shift LUTs), `sel3_reg -> s4_reg` 29 |
| lane -> collection (20) | +5.321 | - | - | - | - | - |
| PE internal (as rd2) | +1.985 / +2.932 | 3.80 / 0.21 (95 %) | 1.1 | 153 / 184 | 31 | `f_v_reg / f_lead_reg -> o_sum / part_sum CE` 169: the rd2 capture-enable net, +1.985 here (rd2 +1.501) |
All-paths worst 200 (`route_paths200.rpt`): +0.932 .. , 98.4 % route (5.01 ns), 0.0 LUT levels, fanout median 32, 193 of 200 into a BRAM data pin, 100 % harness (`w_reg -> mem_reg DIN`). No win, lane or DSP path is in it.
- Routing (`viv.log`): 0 routing errors; router "Number of Nodes with overlaps" 140,124 -> 10,587 -> 940 -> 236 -> 137 -> 84 -> 67 -> 50 -> 37 -> 27 -> 21 -> 12 -> 10 -> 10 -> 10 -> 3 -> 2 -> 1 -> 0, then 30 -> 3 -> 1 -> 0 in the post-route phys_opt; 35-447 x 0, 35-443 x 0. Placer congestion (North / South / East / West, Global, Long, Short): 2x2 2x2 4x4 / 2x2 4x4 2x2 / 1x1 1x1 4x4 / 1x1 1x1 8x8. Global V / H routing utilisation 15.01 / 18.22 %.
- Per-instance LUT / trimming (`route_util_hier.rpt`): all 11 `u_win` rows present: b6.c2 340-341 (4 rows, FF 18,837, 222 B36, equals the single 340 after the fold), b0.c1 151-152 (3 rows, FF 4,934, 24 B36 + 3 B18; single 144), b2.c2 143-144 (2 rows, 20 B36), b4.c2 141-142 (2 rows). All 240 `u_lane` rows 171 LUT (161 logic + 10 SRL), 115 FF, 1 DSP: no lane trimmed. 240 lanes, 864 PE DSP: nothing missing. Binary lpe rows 2,285-2,394 (31 rows, mean 2,310 = rd1's 2,309) and 7 rows 2,218-2,222.
- **lpe_i8 rows, the rd2 "trimmed accumulator" (corrects rd2):** 108 rows 1,901-1,904 (84), 1,940-1,941 (4), 2,069-2,071 (16), 2,197-2,198 (4); `u_acc` 18-20 LUT in 84 PEs, 44 in 4, 179 in 16 (PE 5, 11, 17, 23 of each engine), 314 in 4 (PE 2). Census of the routed netlist (`c1/ac.out`): `u_acc` of PE 0 holds 14 LUT; PE 5 holds 175 LUT of which **159 are `red[]_i`**, PE 2 holds 310 of which **294 are `red[]_i`**, i.e. the harness output-XOR tree, which Vivado places in the `u_acc` rows of whichever PE drives it (per engine 4 x 159 + 294 = 930 LUT = the 167-bit x 27-input XOR). The real `lpe_i8_acc` is ~14-20 LUT; nothing was trimmed (8 DSP per PE x 108 = 864, every output observed). The honest in-context int8 PE is therefore **1,901-1,904 LUT** (rows without harness LUT), not the 2,053-2,071 of rd2; the rd2 single (`u_acc` 164) carried the same harness XOR [E, by the same mechanism, not re-run]. Binary `u_acc` carries the harness XOR the same way (rd1 note "~84 harness LUT").
- BRAM output registers (`c1/bp.out`, read port from the DOUT pins, 1,791 RAM cells): win 888 B36 read on B, DOB_REG 1; win 152 B36 + 21 B18 SDP, DOA = DOB = 1; PE `cmem` 730 B36, DOA = DOB = 1. 0 cells without an output register on the read port.

## Notes / open items for the PI (nothing changed in the RTL)
1. rq_lane is 163-171 LUT vs budget 150; half is `u_mac` (80 LUT: the m[27:26] correction mux that forms C, plus `a` / `k` split). Not tried: moving the correction into the DSP (e.g. A:B concatenation or the PREADD path).
2. Win cost per b6.c2 engine: 222 B36 (216 patch buffers = 8 per PE) + ~18.8k FF (`dly` routing registers 15.6k). Four such engines plus the PE code BRAMs use 84 % of the B36 on this chip with 7 binary engines.
3. The lane stimulus register of `m` was absorbed into the DSP as A1 (AREG 2); a real param path may not allow it.
4. Context lane / binary engine counts and the b2.c2 / b4.c2 geometries are my picks; fill 57 % > the 46 % gate. Gate-run families are not re-measured per geometry beyond what the table gives.

## Rule slips
Local (not tau): one stray `python3 -` (stdin) in a sed edit command, it is still alive locally as pid 2032322 (idle, waiting on stdin, not a tau process, not killed); several `< /dev/null` stdin redirects and `> /dev/null` on two detached tau `setsid` wrappers (bram_post, acc_census; rule: no /dev paths). No heredoc, rm, mv, kill, git state change; Vivado jobs only in new dirs under `/tmp/ckp908/qc18bacc/rd3/`. No run died. Live tau pgids at report time: none (tau09 and tau10: `pgrep -c vivado` 0, `free -g` 19-21 GB free).


Checker note (PI; it overrides the text above where they differ): a blind re-check confirms provenance (d5e35a2 md5s on both hosts) and every c1 gate number: 0 x 35-447, 762,890/762,890 routed, CLB 57.15 %, B36 1,780.5, DSP 1,104, WNS +0.932 (all 200 worst paths start in harness registers), WHS +0.006, every in-design family top >= +1.985, all 1,791 RAM cells with output register, win 141-341 LUT per engine, rq_lane 171 LUT + 1 DSP in context. Gate: PASS, except that rq_lane misses its 150 LUT budget (cost finding). NOT established: the claim that the int8 PE in context is about 1,903 LUT. The harness XOR does sit in the u_acc rows (rd2 and rd3), but the census covers 3 PEs of one engine, and one (1,646 without harness) is unreconciled. The cost model keeps 0.89 (2,053-2,071 LUT, rd2 note) until a harness-free measurement exists. Harness overhead in the fill: about 1-2 % of LUT. The local pid named in the slips section was stopped by the PI.
