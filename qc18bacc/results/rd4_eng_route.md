# rd4: level-1 route gate, int8 layer engine `eng_i8` (b6.c2 27 PE, b6.c1 13 PE, b6.sc 2 PE), 7.000 ns, xcvu23p-vsva1365-2-e, Vivado 2024.2

Code: `git archive b5c2832 qc18bacc/hw/rd qc18bacc/compile` + VERSION (= b5c2832) in each run dir (`pkg.tar` md5 893c3f04 on both hosts); no repo RTL edited. Flow = rd1-rd3 flow (OOC synth `-keep_equivalent_registers`, `opt_design -hier_fanout_limit 512`, place, `phys_opt AggressiveFanoutOpt`, route, `phys_opt`) + `ana.tcl` on `route.dcp`. All numbers [M]; paths are `/tmp/ckp908/qc18bacc/rd4/<run>/` (`viv.log`, `ana.log`, `rpt/*.rpt`, `bram_post.log`, `cens.log`): `tau09:s_c2b` (single b6.c2), `tau10:s_c1b`, `tau09:s_scb`, `tau10:ctx1` (context).
Harness = scaffolding `/tmp/claude-0/s/234660785637/scratchpad/rd4/`, md5: `rd4_harness.sv` ecd0164c, `flow.tcl` 0e83c5b6, `ana.tcl` e1562030, `clk.xdc` e12a9408, `run.sh` ccb0fc47, `cens.tcl` a63d47b1, `bram_post.tcl` ffeb0e68, `collect.sh` b969eb05, `bin.py` faddfd45, `hier2.py` 0ec1f8dc. Interfaces are real: pg / in / rs streams and ob / or ready come from a 512-b LFSR (registered, rotated view per engine, nothing constant); engine outputs leave only through ports into a separate registered observation stage (`rd4_obs`, outside the engine rows). `in_vld` = registered `raw & in_rdy`. Block 6 chained as built: c1.ob -> registered 2-entry skid link -> c2.in (valid gated by `in_rdy`), sc.or -> link -> c2.rs; c1.in / sc.in come from their own LFSR streams. Parameters = `syn_eng.sh` / `run_eng.sh` (c1 KIND0 K3 S2 W8 NB8 NL3; sc KIND1 K1 S2 W8 NB8 NL4; c2 KIND2 K3 S1 W4 NB16 NL3).

## Verdict (pre-committed gate, rd0 section 6): **FAIL on one item** (pg -> PE family +0.741 ns, limit +1.0); the other three items pass
| item | limit | measured | |
|---|---|---|---|
| 35-447 | none | 0 (`ctx1/viv.log`; 35-443 also 0; singles 0 / 0 / 0) | pass |
| in-design reg-reg WNS per family | >= +1.0 | all families >= +1.600 except **eng_pg -> PE code RAM (`pl_reg -> u_cmem mem_reg DIN`) +0.741** (single c2: +1.102) (`ctx1/rpt/fam_pg_pe.rpt`) | **FAIL (-0.259)** |
| unrouted | 0 | 0 routing errors, 793,029 / 793,029 routable nets fully routed (`ctx1/rpt/route_status.rpt`; 1 net "with explicit gaps", as rd1-rd3) | pass |
| engine LUT vs rdpipe row | <= 67.7k (b6.c2) | engine's own hierarchy row `u_eng`: single 58,759, in context 57,762-57,764 (3 engines); rdpipe 61,537 -> -4.5 % / -6.1 % | pass |
No run died, no retry used. (Superseded: `s_c2`, `s_c1`, `s_sc` died at synth on a harness part-select error in the top fold, fixed in the harness, rerun as `*b`; not used.)

## 1. Single engines (one `eng_i8` + stimulus + observation), `u_eng` rows of `route_util_hier.rpt`
| | b6.c2 (27 PE, 3 lanes) `s_c2b` | b6.c1 (13 PE, 3 lanes) `s_c1b` | b6.sc (2 PE, 4 lanes) `s_scb` |
|---|---|---|---|
| engine LUT / FF | **58,759** / 69,499 | 28,523 / 34,802 | 5,408 / 7,438 |
| rdpipe LUT | 61,537 (-4.5 %) | 30,506 (-6.5 %) | 6,303 (-14 %) |
| LUTRAM / SRL | 626 / 781 | 398 / 388 | 140 / 136 |
| B36 / B18 | 366 / 3 (= 367.5; rdpipe 368) | 127 / 2 (rdpipe 129) | 25 / 2 (rdpipe 26) |
| DSP / CARRY8 (whole run) | 222 / 78 | 110 / 45 | 24 / 48 |
| WNS / WHS (all paths) | +1.102 / +0.010 | +2.266 / +0.010 | +3.421 / +0.010 |
Sub-blocks of b6.c2 (LUT / LUTRAM / SRL / FF / B36 / B18 / DSP / CARRY8): win 340 / 32 / 13 / 18,836 / 222 / 0 / 0 / 22; PE chain 52,234 / 486 / 728 / 39,095 / 135 / 0 / 216 / 0 (27 PE rows 1,894-1,937, mean 1,934.0, each 8 DSP, 5 B36, FF 1,299-1,452); eng_col 4,885 / 0 / 0 / 9,115 / 2 / 1 / 0 / 4; eng_lane 756 / 0 / 40 / 969 / 3 / 1 / 6 / 39 (rqw_lane rows 238-241 LUT, 304 FF, 2 DSP each, 3 lanes); eng_out 162 (54 logic + 108 LUTRAM) / 209 FF; eng_pg 375 / 1,221 FF / CARRY8 2; eng_res 36 / 54 FF / 4 B36 + 1 B18 (`s_c2b/rpt/route_util_hier.rpt`, `s_c2b/cens.log`). c1: win 318 / 9,703 FF / 58 B36, chain 24,653 (13 PE 1,894-1,897), col 2,282, lane 673, out 222, pg 350; sc: win 225 / 10 B36, chain 3,789 (2 PE 1,891-1,895), col 368, lane 794, out 100, pg 136.
- The PE is ~1,900 LUT harness-free (observation only on ports, so no XOR tree sits in PE rows): in context c1 1,899-1,902, c2 1,898-1,901, sc 1,900 (all 126 PE rows; rd2's 2,053 included harness fold, rd3's 1,903 is confirmed on every PE). Largest non-PE LUT block is eng_col (4.9k, 9.1k FF = 8 % of the engine).
- Registers absorbed: DSP all 1,132 (context) with MREG = PREG = CREG = 1; PE DSP AREG1 BREG2 ADREG1 DREG1 OPMODE/INMODE/ALUMODE REG 1 (1,008 cells, one set), wide-lane DSP 30 x AREG1/BREG1 + 30 x AREG2/BREG2 (stimulus register absorbed as A1/B1, as rd3 note 3), neighbour rq_lane 64 (`ctx1/rpt/dsp_props.rpt`). BRAM: PE code RAMs 135 B36 (c2) DOA = DOB = 1; win 222 B36 read on port B DOB_REG 1 (c2). **Not absorbed (engine RTL, 11 of 369 RAM cells in c2)**: eng_col pixel RAM 3 (2 B36 + 1 B18), eng_lane parameter RAM 3 (`lp_mem`, 2 B36 + 1 B18), eng_res ring 5 (4 B36 + 1 B18), DOA_REG = DOB_REG = 0 on the read port (`s_c2b/bram_post.log`); same in c1, sc and all context copies. They are not on the limiting paths (col -> lane +2.63) but cost one clk-to-out of BRAM time on every read.
- Single-run families (worst of 100, `s_c2b/ana.log`): win-win +2.688, PE-PE +2.656, PE-col +2.804, col-col +2.832, col-lane +2.782, lane-lane +2.559, **pg-PE +1.102, pg-lane +1.276, pg-pg +1.314**, all others >= +4.38. Worst-200 all paths (+1.102 ...): route 4.39 / logic 0.12 ns (97.4 % route), 0.12 LUT levels, fanout median 56 max 784, 111 of 200 into a hard block (BRAM DIN).

## 2. In context (`tau10:ctx1`): 3 x block 6 chained (3 x [sc 2 PE, c1 13 PE, c2 27 PE] = 126 int8 PE, 36 wide lanes, 6 registered stream links) + neighbours 2 x b0.c1 (6 PE) + 1 x b2.c2 + 1 x b4.c2 (5 PE) = 22 binary PE, 64 rq_lane, real win + lpe_chain + rq_lane (rd3 `rd3_eng_bin`, harness XOR in their own rows)
- **Which resource binds**: a 4th block-6 chain needs +356 DSP and +521.5 B36: DSP 1,132 + 356 = 1,488 > 1,320 and B36 1,768.5 + 521.5 = 2,290 > 2,112, so the block count is DSP- and B36-bound at 3. Three chains alone are 276,341 LUT (block rows 92,100-92,136), 1,068 DSP (80.9 %), 1,565.5 B36, i.e. LUT-light (~42 % CLB [E], not measured); the 4 neighbour engines (61.7k LUT, 64 DSP, 144 B36 + 12 B18) bring fill past the gate.
- Chip (`ctx1/rpt/route_util.rpt`): CLB LUT 339,235 (32.95 %; logic 326,473, LUTRAM 6,220, SRL 6,542), FF 411,695, CARRY8 1,801, **CLB fill 58.56 %** (75,364 / 128,700; gate >= 46 %), **B36 1,768.5 / 2,112 (83.74 %)** (1,752 RAMB36 + 33 RAMB18 cells), **DSP 1,132 / 1,320 (85.76 %)**. Synth said 342,136 LUT / 1,768.5 / 1,132.
- Timing (`route_timing.rpt`): **WNS +0.741, WHS +0.002, TNS 0.000** (0 failing of 1,010,181 setup / 1,010,178 hold endpoints). 0 routing errors, 35-447 x 0, 35-443 x 0. Router overlaps (`viv.log`): 145,748 -> 11,432 -> 991 -> 267 -> 133 -> 86 -> 64 -> 53 -> 38 -> 21 -> 14 -> 11 -> 6 -> 4 -> 4 -> 3 -> 4 -> 2 (x6) -> 1 -> 0, post-route phys_opt 25 -> 3 -> 0. Placer congestion N global 2x2, long 4x4, short 4x4; global V routing 14.93 %.
- Engine rows in context (`ctx1/rpt/route_util_hier.rpt`, `hier2.py`): c2 57,762-57,764 LUT (win 339-340, chain 51,293-51,296, col 4,883-4,885, lane 756, out 162, pg 318-319, res 35-38), 366 B36 + 3 B18, 222 DSP; c1 28,530-28,533; sc 5,419. Links u_lk_in 67 LUT / 130 FF, u_lk_rs 154-155 / 306 (harness, outside the engine rows). No PE, lane or DSP trimmed (126 PE x 8 DSP + 36 lanes x 2 = 1,080; 1,068 block-6 DSP + 64 neighbours = 1,132).
- **In-design worst slack per family, all engines (100 worst each, unique pins, `ctx1/ana.log`, `rpt/fam_<src>_<dst>.rpt`)**:
| family | worst | route / logic ns | LUT lvls | fanout med / max | hard block | top source -> dest |
|---|---|---|---|---|---|---|
| **pg -> PE** | **+0.741** | 4.77 / 0.08 (98.4 %) | 0.0 | 27 / 271 | 100 / 100 (DINA/DINB of PE `u_cmem`) | `u_pg/pl_reg[] -> g_pe[].u_pe/u_cmem/mem_reg_0..3/DIN` (code row bus, fanout 27-28 PE, route 5.8 ns on the worst) |
| win internal | +1.600 | 3.27 / 0.08 (97.6 %) | 0.0 | 36 / 42 | 99 / 100 (BRAM ADDR) | `wg_addr_reg -> mem_reg_bram ADDRARDADDR` |
| PE -> col | +1.609 | 4.61 / 0.20 (95.8 %) | 1.0 | 159 / 159 | 0 | `o_vld_reg -> es_reg CE` 100 |
| col internal | +1.624 | 4.59 / 0.21 (95.6 %) | 1.4 | 159 / 160 | 0 | `wp_reg -> es_reg CE` 83, `sel_q -> cws` 17 |
| pg -> lane | +1.900 | 3.53 / 0.08 (97.8 %) | 0.0 | 29 / 147 | 100 / 100 | `pl_reg -> lp_mem / tp_mem DIN` |
| PE chain internal | +2.014 | 4.19 / 0.21 (95.2 %) | 1.1 | 153 / 184 | 13 | `f_lead / f_v -> o_sum / part_sum CE` (rd2 net) |
| pg internal | +2.271 | 3.49 / 0.13 | 0.5 | 81 / 83 | 0 | `pe_reg -> cfg_rows CE` |
| col -> lane | +2.628 | 2.24 / 1.24 (64 % route) | 3.8 | 22 / 22 | 100 / 100 (BRAM clk-to-out, no out reg) | `u_col mem_reg CLKARDCLK -> DSP A` |
| lane internal | +2.985 | 2.24 / 1.11 | 3.2 | 22 / 60 | 100 / 100 | `lp_mem -> DSP A` |
| out internal, lane -> out, lane -> col, out -> col/lane | +3.722, +4.845, +4.022, +4.284 / +4.894 | | | | | |
| win -> PE, PE -> win, col -> PE, col -> win, pg -> win/col | +3.791, +4.985, +4.553, +5.006, +4.706 / +5.011 | | | | | |
| **inter-engine links** (eng -> link / link -> eng / link -> link) | +3.582 (top -> link), +3.869 (out -> link) / +4.449 (link -> out), +4.719 (link -> win), +4.935 / +3.677 | 2.12 / 0.96 (top -> link) | 6.0 (`wpix_reg -> r1_reg CE`) | 156 | 0 | |
Harness families (not gated): stim -> engine >= +4.822; engine -> obs >= +3.897; **harness reset `rst_n_reg_replica` -> engine / link CE and R pins: +1.352 (worst of 147 such paths in the worst 200, 5.06-5.29 ns data path)** (real chip: reset tree).
- Worst 200, all paths (`route_paths200.rpt`, `bin.py`): +0.741 .. +1.681; route 5.00 / logic 0.18 ns (96.5 % route), 0.97 LUT levels, fanout median 169 max 271, 26 of 200 into a hard block. Origin: 147 harness reset register, 25 `u_pg` (pg -> PE code RAM, +0.741 .. ), 21 harness observation `o_reg -> acc_reg`, 6 `u_acc`, 1 `u_win`. So the in-design limiter is the program-load bus, the rest is reset scaffolding.
- Engine-own RAMs without output register in context: 72 of 1,785 RAM cells (col 27, lane 30, res 15); the other 1,713 (PE code 740 B36, win 690 + 268 + 12) have it on the read port (`ctx1/bram_post.log`).

## Findings for the PI (no RTL changed)
1. The gate fails by 0.26 ns on one family: the `eng_pg` code-row bus `pl_reg` (360 b) is one plain register per bit broadcast to all 27 PE code RAMs (fanout 27-28, 0 LUT, 5.8 ns route, BRAM DIN pin). Single c2 had +1.102, context +0.741: it degrades with fill. FPGA fix, RTL not done here: a registered fan-out tree (one replicated register stage per group of 4-5 PE, adding 1-2 cycles to the program load; the load is a strobe stream so latency is free), same for the lane / tp parameter buses (+1.900) and the cfg registers.
2. Next weakest in-design nets are the same rd2-type CE fan-outs: `eng_col` `es_reg` CE (159 sinks, +1.609 / +1.624) and PE `f_lead / f_v` capture-enable (+2.014): per-group replicated enables would move them.
3. eng_col / eng_lane / eng_res RAMs lack the output register (72 cells); not limiting now.
4. Engine LUT is 4.5-14 % below the rdpipe rows, B36 equal to the model; rdpipe may be re-based (c2 58.8k, c1 28.5k, sc 5.4k, PE 1,900).
5. Fill 58.6 % > 46 % was set by the neighbour choice (2 + 1 + 1 binary engines, as rd3); lower-fill context not run (rule: never lower fill).

## Rule slips (no damage)
Local shell: one `<<<` here-string and one `<<'EOF'` heredoc (empty scratch file `hier.awk`), one `python3 -I -` with `2>/dev/null`, several `/dev/null` redirects (`cat > /dev/null`, `cp /dev/null`, `>/dev/null 2>&1` on two scp/ssh helper calls). `post.sh` was relaunched once by mistake on `s_c2b` (rewrote `cens.log` / `bram_post.log` with identical content). No tau heredoc, rm, mv, kill, git state change, known_hosts edit; runs only in new `/tmp/ckp908/qc18bacc/rd4/<run>/` dirs on tau09 / tau10 (`free -g` 8-19 GB free before every launch; ctx1 peaked ~22 GB used). Live pgids at report time: none (tau09, tau10: `pgrep -c vivado` 0; finished pgids 1632321, 1632478, 1082033, 1086745).
