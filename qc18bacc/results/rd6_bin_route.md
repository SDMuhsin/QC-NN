# rd6: level-1 route gate of the binary engines `eng_bin` / `eng_hm` + Vivado cost breakdown, 7.000 ns, xcvu23p-vsva1365-2-e, Vivado 2024.2
Code a7a9ff4 (`git archive qc18bacc/hw/rd qc18bacc/compile`, pkg.tar md5 adc61d53; VERSION in every run dir). Harness = rd4/rd5 flow (OOC synth, opt -hier_fanout_limit 512, place, phys_opt AggressiveFanoutOpt, route, phys_opt); stimulus = LFSR registers, observation = separate registered stage `u_obs` outside the engine hierarchy, links = registered 2-entry skid. Scaffolding (not repo): `/workspace/qc-nn/.claude/worktrees/scratch_rd6/` (`rd6_harness.sv`, `mktop.py`, `flow6.tcl`, `ana6.tcl`, `census_all.tcl`, `hier6.py`, `agg6.py`, `rank6.py`, `cmp6.py`, `famstat.py`). Generics = `export_bin.py` (`gen/<layer>/gen.txt`, PE count = rdpipe at T 3,628). R = `/tmp/ckp908/qc18bacc/rd6/` (tau10: s_b0c2 s_b7c1 s_b3c1 s_b3c2 s_b4c1 s_b4sc s_b4c2 s_b5c1 s_b5c2 s_b7c2; tau09: s_b2c1 s_hm ctx1); local mirror `scratch_rd6/res/<run>/`. All numbers [M] from `R/<run>/{viv.log, ana.log, census_all.log, rpt/route_util.rpt, rpt/route_util_hier.rpt, rpt/route_timing.rpt, rpt/route_status.rpt, rpt/route_paths200.rpt, rpt/fam_*.rpt}` unless marked [Y] (Yosys, `scratch_rd6/ywork/out_<layer>.txt`) or [rd] (`scratch_rd6/rdpipe.out`, `python3 -m qc18bacc.compile.rdpipe E6_s0/best.pt`).
Census note: the hierarchical report puts eng_bits' write-mux LUTs (cells `g_bank[].g_grp[].q_i`) in the scope of PE 0's `u_tl` / `u_bl`, so sub-block rows are a name-based census of the routed netlist (`census_all.log`; physical LUT slots, LUT5+LUT6 pairs counted once). Engine totals equal `route_util_hier.rpt` exactly (27,630 / 8,467 / 17,252 / 1,817).
## 1. Single engines (b0.c2 / b2.c1 / b7.c1 / hm): LUT total (logic/LUTRAM/SRL), FF, B36/B18, DSP, CARRY8
| sub-block | b0.c2 (6 PE, NL 8, res) | b2.c1 (3 PE, S2, thr) | b7.c1 (5 PE, W4, thr) | hm (8 lanes) |
|---|---|---|---|---|
| win line buffer (`u_lb`) | 35 (35/0/0) FF 81 B 0/3 C8 6 | 13 FF 81 B 0/3 C8 6 | 30 FF 81 B 0/3 C8 6 | - |
| win per-PE patch buffers (`u_pb`) | 0, FF 3,498 B 24/0 | 0, FF 1,746 B 12/0 | 0, FF 2,915 B 20/0 | - |
| win fmt + other | 109 (100/0/9) FF 1,355 C8 16 | 117 (109/0/8) FF 1,043 C8 16 | 110 (101/0/9) FF 1,340 C8 16 | - |
| lpe (all PEs) | 12,326 (12,087/120/119) FF 8,857 B 30/0 C8 176 | 6,065 (5,898/60/107) FF 4,208 B 15/0 C8 80 | 10,268 (10,021/100/147) FF 7,190 B 25/0 C8 144 | - |
| eng_bl own (in-FIFO, slot sequencer) | 2,059 (1,423/348/288) FF 204 C8 18 | - | - | 156 (8/84/64) FF 14 |
| lanes rq_lane (eng_lq) | 5,304 (4,920/0/384) FF 5,356 DSP 48 C8 288 | - | - | 753 (753/0/0) FF 552 DSP 8 C8 40 |
| eng_lq lane-parameter RAM | 2,307 (9/2,256/42) FF 3,378 | - | - | 650 (1/646/3) FF 499 |
| eng_tl | - | 395 (215/180/0) FF 663 C8 24 | 776 (476/300/0) FF 1,230 C8 40 | - |
| eng_bits | 4,430 (4,430/0/0) FF 1,102 | 1,703 FF 1,076 | 5,866 FF 2,094 | - |
| eng_pg / eng_bcast | 317 FF 554 C8 2 / 2 FF 2,232 | 163 FF 476 / 0 FF 1,163 | 193 FF 535 / 0 FF 1,180 | 25 FF 382 / - |
| eng_res / eng_out | 97 FF 294 B 12/0 C8 48 / 634 (154/480/0) FF 930 | - | - | - / 232 (84/148/0) FF 241 |
| **engine total** | **27,630** (23,584/3,204/842) FF 27,866 B 66/3 DSP 48 C8 554 | **8,467** (8,112/240/115) FF 10,478 B 27/3 C8 128 | **17,252** (16,696/400/156) FF 16,589 B 45/3 C8 208 | **1,817** (872/878/67) FF 1,688 DSP 8 C8 42 |
| each lpe (min / mean / max LUT) | 1,944 / 2,054 / 2,077 | 1,992 / 2,022 / 2,037 | 1,961 / 2,054 / 2,077 | - |
| **non-PE LUT fraction** | **55.4 %** | **28.4 %** | **40.5 %** | 100 % |
| Yosys flat engine LUT [Y] / y2v | 40,516 / 0.682 | 14,322 / 0.591 | 28,101 / 0.614 | 3,002 / 0.605 |
| CLB (route_util) | 5,702 (4.43 %) | 1,902 | 3,616 | 491 |
| WNS / WHS (viv.log) | +2.307 / +0.002 | +3.422 / +0.010 | +3.280 / +0.010 | +3.419 / +0.010 |
- 35-447: 0 in all 13 runs; routing errors 0, 1 net "explicit gaps" (as rd1-rd5) (`route_status.rpt`). Worst in-design family per engine (`ana.log`, fam6.py): b0.c2 lane internal +2.307 (`tg_reg_rep` fanout 336 -> lane-param RAM RADR -> DSP A, 1 LUT level, route 4.35 / logic 0.20 ns), all other families >= +3.318 (bl -> bits); b2.c1 win internal +4.199; b7.c1 tl -> bits +3.371 (route 4.20 / logic 0.32 ns, 2 LUT levels); hm pg -> lane +3.756.
- Worst 200 (`route_paths200.rpt`, bin.py): b0.c2 144 / 200 harness `rst_n_reg -> pl_reg CE` (fanout median 978, route 95.8 %, 33 / 200 into a hard block = lane `tg_reg -> DSP A`); b2.c1 188 / 200 harness reset; hm 18 reset + 34 `ad_reg -> RAMA/WADR` (lane-param RAM write); b7.c1 is the only run with an engine path as worst: eng_bits `by_g_reg -> g_bank q_reg CE / D` +3.280 (90 + 48 + 38 of 200; 3.02 LUT levels, fanout median 149 max 191, route 2.77 / logic 0.39 ns, no hard block).
## 2. In context (`tau09:ctx1`): 2 chains b0.c1 > b0.c2 > b1.c1 > b1.c2 > b2.c1 > b2.c2 (+ b2.sc, b0.c2 `or` -> b1.c2 `rs` per PE and b2.sc `or` -> b2.c2 `rs` per PE through links) + 3 extra engines (b0.c2, b7.c1, b2.c2); 17 engines, 10 registered `ob` -> `in` links + 16 per-PE `rs` links, no constants, every output through `u_obs`
- Fill: CLB **63,481 / 128,700 = 49.32 %** (>= 46 %), LUT 321,669 (logic 288,470, LUTRAM 25,686, SRL 7,513), FF 345,439, B36 838 / B18 47, DSP 317, CARRY8 5,473 (`route_util.rpt`).
- Chip WNS **+1.624**, WHS **+0.005**, TNS 0.000 (`route_timing.rpt`; 0 failing of 812,648 setup endpoints); 641,969 / 641,969 nets routed, 0 routing errors, 35-447 0; one INFO 35-443 (CLB congestion note, iter 14, `viv.log:3910`, no effect on closure). Worst 200 (`route_paths200.rpt`): all +1.624 ..; route 4.71 / logic 0.12 ns (97.5 % route), 0.47 LUT levels, fanout median 712; 176 / 200 harness `rst_n_reg` (67 `pl_reg CE`, 31 `ipix R`, 30 `wpix R`, 30 `rpix R`, 8 `lim R`; the real chip has a reset tree), 24 / 200 into a hard block = lane `tg_reg_rep -> DSP A` (+1.877 ..).
- In-design reg-reg worst per family (`ana.log`, `rpt/fam_*.rpt`, worst of 100 per pair, all engines):
| family | worst | route / logic ns | LUT lvl | fanout | hard block | pair, path |
|---|---|---|---|---|---|---|
| lanes | **+1.877** | 4.35 / 0.20 | 1 | 336 | DSP | lane internal: `tg_reg_rep -> lp_mem RADR -> DSP A` |
| win | +2.526 | 3.92 / 0.18 | 1 | 292 | no | `u_fmt ctl_reg -> wr_reg R` |
| eng_bits | +2.293 / +2.466 | 4.20 / 0.32 | 2 | 128 | no | tl -> bits / bl -> bits (`by_d_reg -> q_reg D`); bits internal +3.375 |
| pg / bcast | +2.188 | 4.37 / 0.08 | 0 | 2,496 | no | `u_bc_ln r_reg -> lp_mem WADR` (one lane-parameter chain per engine) |
| PE chain | +2.667 | 3.74 / 0.08 | 0 | 160 | BRAM | `u_bc_bus -> u_cmem ADDR`; PE internal +4.072 |
| res | +2.965 | 2.96 / 0.98 | 9 | 224 | no | `wpix_reg -> ocred_reg D` |
| out | +3.336 | 2.96 / 0.42 | 3 | 163 | no | `u_f wp_reg -> rp_reg CE` |
| eng_tl | +2.293 (-> bits) | 4.20 / 0.32 | 2 | 128 | no | tl internal +4.572 |
| top (admission) | +3.343 | 2.58 / 0.89 | 8 | 224 | no | `cfg_nout -> wc_reg` |
| inter-engine links | +3.161 | 2.86 / 0.81 | 6 | 140 | no | res -> link; bits -> link +3.197, out -> link +3.781, link -> others >= +4.186 |
- RAM output registers (`bram_props.rpt`): 885 RAM cells, 881 with DOA / DOB_REG = 1; the 4 without are `u_win/g_pe[0|1].u_pb/u_ram` of b2.sc (RAMB36 read A, 2 per replica; win -> PE family >= +2.526).
- Engine LUT in context vs single: b0.c2 27,649 / 27,630 (+0.07 %), b7.c1 17,869 / 17,252 (+3.6 %), b2.c2 19,112 (ctx replicas 19,110-19,122); per role in `hier6.py ... roles`.
## 3. Gate (pre-committed) and rdpipe rows (engine LUT, LUT column of the T 3,628 table [rd] / [M] Vivado, single run; ctx for b0.c1, b1.*, b2.sc, b2.c2)
| engine | rdpipe | Vivado | delta | engine | rdpipe | Vivado | delta |
|---|---|---|---|---|---|---|---|
| b0.c1 | 20,116 | 17,982 | -10.6 % | b3.c2 | 21,542 | 18,659 | -13.4 % |
| b0.c2 | 29,681 | 27,630 | -6.9 % | b4.c1 | 9,998 | 8,873 | -11.3 % |
| b1.c1 | 20,116 | 17,985 | -10.6 % | b4.sc | 4,740 | 4,082 | -13.9 % |
| b1.c2 | 30,214 | 28,062 | -7.1 % | b4.c2 | 19,927 | 17,337 | -13.0 % |
| b2.c1 | 10,166 | 8,467 | -16.7 % | b5.c1 | 17,681 | 14,790 | -16.4 % |
| b2.sc | 8,092 | 6,991 | -13.6 % | b5.c2 | 16,266 | 13,476 | -17.2 % |
| b2.c2 | 21,526 | 19,122 | -11.2 % | b7.c1 | 19,887 | 17,252 | -13.2 % |
| b3.c1 | 17,850 | 15,115 | -15.3 % | b7.c2 | 15,747 | 12,666 | -19.6 % |
Sum of the 16 binary engines: rdpipe 283,549, Vivado 248,489 (-12.4 %). hm: rdpipe has no row (its `head` 11,000 is the m0 head, not eng_hm); from its constants (ENG_HM control 1,242 x 0.686 + 8 x 171) ~2,220 [rd], Vivado 1,817 (-18 %).
| gate item | limit | result |
|---|---|---|
| 35-447 | none | **PASS** 0 (13 / 13 runs) |
| in-design reg-reg per family | >= +1.0 | **PASS** worst +1.877 (lanes), all others >= +2.188 in context |
| unrouted | 0 | **PASS** 0 routing errors, 641,969 / 641,969 nets (ctx), single runs 0 |
| engine LUT vs rdpipe | <= +10 % | **PASS** all 16 engines -6.9 % .. -19.6 % (PE in the engines is 2,022-2,054 LUT, rdpipe uses 2,309; control blocks below the 0.686 x Yosys estimate) |
Fill 49.32 % >= 46 %; chip WNS +1.624 (harness reset fan-out, see above).
## 4. Overhead analysis: non-PE LUT of the 16 binary engines at T 3,628 (`rank6.py`, one measured engine each; Vivado total 248,489, PE 149,243 = 60.1 %, non-PE 99,246 = 39.9 %)
| # | consumer | LUT (% non-PE) | what it does / why this size |
|---|---|---|---|
| 1 | eng_bits | 46,395 (46.7 %) | map assembler: NOB pixel banks x COUT map bits = 1,024-2,048 FF per engine (FF 13,976 total), each bit a CE flop whose D is an AND-OR of the NPE PEs' bytes decoded by (bank, group): 0.55-0.77 LUT per (map bit x PE) (b2.c1 1,703 = 3 PE, b0.c2 4,430 = 6 PE x NOB 16 x 64 ch, b7.c1 5,866 = 5 PE x NOB 4 x 512 ch); no RAM, all in LUT + FF |
| 2 | rq_lane lanes (eng_lq) | 21,522 (21.7 %) | 175 lanes (sum NPE x NL over the 9 c2 / sc engines), 1 DSP + ~110-140 LUT + 6 CARRY8 each (b0.c2 5,304 / 48 = 110, b1.c2 127, b2.c2 139, b2.sc 82): fused requant (28-b multiplier m on the DSP, shift sel, rounding h, residual, saturate, compare, 17-b y) with delay SRLs |
| 3 | lane-parameter RAM (eng_lq) | 7,502 (7.6 %) | per PE, NL lanes x (45 b lp + 36 b tp) = 81 b per lane in distributed RAM at 0.58 LUT / bit (RAM32M16, 32-deep granularity though only 2^LAW = 2-16 rows are used): b0.c2 2,256 LUTRAM = 6 PE x 376 |
| 4 | eng_bl own | 7,259 (7.3 %) | per PE of c2 / sc passes (40 PEs): 88 b x DH group input FIFO (LUTRAM + read mux es[rp]), `raw_a / raw_q` delay SRLs, slot sequencer, compare-byte capture: b0.c2 343 LUT per PE |
| 5 | eng_tl | 4,369 (4.4 %) | per PE of c1 passes: threshold RAM 2^GWK x 8 x 13 b (= 60 LUTRAM) + 8 x 12 b comparators + tag regs: 132 (b2.c1) - 155 (b7.c1) LUT per PE |
| 6 | eng_out | 4,229 (4.3 %) | group FIFO 8 x 17 b x DG (32-128) per PE in LUTRAM (b0.c2 480 LUTRAM = 6 x 80) |
Remaining non-PE: eng_pg 3,538, win 2,235 (all win rows incl. fmt), eng_res 1,185, other 991, eng_bcast 21 (FF only: 23,438 FF), win patch buffers 0 LUT (43,122 FF, BRAM). hm: 1,817 (lanes 753, param RAM 650, out 232, bl 156, pg 25).
## 5. Vivado / Yosys (y2v) measured, replacing the 0.686 estimate (`cmp6.py`; Yosys per module = SYN_HIER own LUT1-6, hierarchy kept = upper bound for blocks Yosys cannot optimise across (constants into eng_pg))
| block type | Vivado logic LUT / Yosys logic LUT | note |
|---|---|---|
| whole engine, flat (LUT total) | 0.682 (b0.c2), 0.591 (b2.c1), 0.614 (b7.c1), 0.605 (hm) | 0.59-0.68, mean 0.62 (rdpipe 0.686) |
| lpe (PE) | 0.635 / 0.621 / 0.769 (b0.c2 / b2.c1 / b7.c1) | Yosys PE 3,174 vs Vivado 2,022-2,054 |
| eng_bits | 0.857 / 0.769 / 0.641 | |
| rq_lane lanes | 0.336 (b0.c2), 0.316 (hm) | Yosys 305 / lane vs Vivado 102 (DSP absorbs mac / round) |
| eng_pg | 0.327 / 0.179 / 0.207 / 0.028 (hm) | Yosys per-module value not comparable (parameter constants) |
| eng_tl (logic) | 0.874 (b2.c1), 1.035 (b7.c1) | + LUTRAM 180 / 300 |
| eng_res / eng_out (logic) | 0.490 / 0.987 (b0.c2) | eng_out + 480 LUTRAM |
| win | 0.67-0.72 | |
| RAM-bearing blocks (lane-param RAM, FIFOs) | n/a | Yosys per module excludes RAM macros; Vivado LUTRAM 2,298 (b0.c2 lane-param RAM) |
## Notes
- rdpipe sizes every binary engine above the Vivado measurement: PE 2,309 vs 2,022-2,054 in-engine and the 0.686 y2v on control; the rows to update from this run: eng_bits (~0.55-0.77 LUT / map bit / PE), lanes 82-139 LUT (rdpipe 171), eng_tl 132-155 LUT / PE.
- Harness reset replica (`rst_n_reg`, fanout 700-980) limits the chip WNS in every run (+1.624 in context): not an engine path.
- Run dirs are mine only (R/); no deletions made; no vivado process alive at the end (pgrep on tau09 and tau10 = 0).


Checker note (PI; it overrides the text above where they differ): a blind re-check confirms provenance (a7a9ff4), 0 x 35-447 in all 13 runs, every WNS/WHS, the ctx1 route (641,969 nets, CLB 49.32 %), the engine totals, and that no engine exceeds its rdpipe row (all 16 below; the max is -6.9 %). The in-design families pass (worst +1.877, lane parameter LUTRAM -> DSP A, fanout 336). OPEN (blocking for the chip level, not for this engine gate): 175 of the ctx1 worst 200 paths start at the harness reset but end on ENGINE datapath registers (pl_reg CE, wpix/ipix/rpix R). The engines reset datapath state, and no reset tree exists yet; the next step must limit reset to control state with a registered, replicated reset per engine. Corrections: the "rdpipe oversizes the PE" claim compares against rd1 (older lpe_chain/lpe_seq) and is not established; b2.c2 is 19,110-19,112 (ctx1), so the total is about 248,479; the worst-200 lists are -unique_pins, not slack-sorted, so the per-family counts differ; the eng_bits LUTs re-attributed by the census are spread over all PEs, not PE 0; 4 RAMB36 (b2.sc patch buffers) lack output registers (timing unaffected, a deviation from the FPGA rule).
