# rd5: level-1 route re-gate of `eng_i8` after the program-bus / RAM-output-register fix, 7.000 ns, xcvu23p-vsva1365-2-e, Vivado 2024.2

Code = 2a06af9 (worktree refreshed by `git archive 2a06af9`, `diff -rq` against the archive = only the files below) + rd5 fix; `VERSION` "2a06af9 + rd5 fix" + md5 of the 7 changed files in every run dir; `pkg.tar` md5 d6f4c975 (rd4: 893c3f04). Harness = rd4 flow unchanged (`flow.tcl` 0e83c5b6, `rd4_harness.sv` ecd0164c, `clk.xdc`, `run.sh`, `collect.sh`, `bin.py`, `bram_post.tcl`, `hier2.py` same md5 as rd4); `ana.tcl` 4eab2f02 = rd4 + `u_bc_*` cells count to the pg group; new `din.tcl` dda6d947 (DIN / ADDR / WE pins of the code RAMs and lane RAMs); scaffolding `/tmp/claude-0/s/234660785637/scratchpad/rd5/`. Runs `/tmp/ckp908/qc18bacc/rd5/<run>/` (`viv.log`, `ana.log`, `rpt/*.rpt`, `bram_post.log`, `din.log`): `tau09:s_c2b` (single b6.c2), `tau09:ctx2` (context = rd4 ctx1: 3 x block 6 + 2 x b0.c1 + 1 x b2.c2 + 1 x b4.c2). Superseded first round (eng_lane without the 3rd read stage): `tau09:s_c2`, `tau10:ctx1`. All numbers [M].

## Fix (RTL)
- New `rtl/eng_bcast.sv` (23 lines): registered broadcast tree, `ST` stages, `NC` copies per stage (one per consumer group, `keep`). `eng_i8`: `eng_pg` unchanged; its outputs (`_p`) go through 3 trees, `PGST` = 2 stages: code row + N_neg bus {cw_data 360, cw_addr, nw_data, nw_addr} one copy per group of `PGRP` = 6 PE (5 groups at 27 PE); the 2 x 27 per-PE write strobes one chain; `run` + lane RAM write strobes / addresses / data (lp 174 b, tp 63 b) one chain. `run` is delayed with the strobes, so the last write lands before the engine starts. Program load +2 cycles, nothing else.
- RAM output registers: `eng_col` pixel RAM, `eng_res` ring, `eng_lane` lp / tp RAM get the BRAM output register; `eng_lane` reads are now array + output reg + lane input reg (ED = 3 cycles; tags `ts/tv[ED]`, `ts[LATE+ED]`, `TD = RQW_LAT + ED`, `raw_r`, `res_r`). Round 1 had ED = 2: Vivado then absorbed the 2nd `pq` register into the lane DSP and left 2 lp B36 per engine without DOB_REG (ctx1: 21 cells NOREG); the 3rd stage fixed it.
- Not done: `cfg_*` regs (static, fanout 1 / `cfg_nch` fanout 27, +3.27 in context), `mk_*`, win -> PE buses (already registered, +4.68). `run_eng.sh` / `syn_eng.sh` list `eng_bcast.sv`.
- Changed files (md5): eng_bcast.sv ae9181c6, eng_i8.sv 503c38e8, eng_col.sv 71269593, eng_lane.sv 4a76dbfc, eng_res.sv 682a378e, tb/run_eng.sh 9c6d0973, tb/syn_eng.sh 23a3ab13.

## Benches (local Verilator, cuda:0 only; logs `/tmp/claude-0/s/234660785637/scratchpad/rd5v/b_*.log`, vectors `.../rd5v/<c2_27|c1_13|sc_2|c2_27_lane_row>`, E6_s0 best.pt, 8 images)
| bench | result |
|---|---|
| run_eng b6.c2 27 / b6.c1 13 / b6.sc 2 | PASS x3, 0 mismatches, err 0 (ob 2048/2048 + or 8192/8192; ob 8192/8192; or 8192/8192) |
| faults lane_row / res / merge_drop (c2 27) | FAIL x3 as required: 37 / 10,183 / 4,618 mismatches |
| run_lpe_i8 real (b6.c2, 27 PE, 4 img) / `--directed` | PASS 4096/4096 / DIRECTED PASS (nowait, ackread mutants fail) |
| win_suite | 19 nominal PASS, 6 mutants FAIL (expected) |
- Cycles (`b_c2_27.log` vs baseline 2a06af9 `b_base_c2_27.log`, same vectors): per-image intervals identical (3243 3184 3268 3184 3184 3241 3184); total first pixel .. last word 25,892 -> 25,894 (c2), 26,961 -> 26,963 (c1), 24,899 -> 24,901 (sc): +2 cycles per run (lane latency +2), first pixel start +2 (program load). Cycles per image unchanged.
- `cal_eng.py` c2/27 (`cal_eng.log`): 7 intervals, RTL mean 3213, model mean 3213, max |model / RTL - 1| 0.00 % (limit 2 %) PASS.

## Gate (pre-committed): **PASS on all four items**
| item | limit | measured |
|---|---|---|
| 35-447 | none | 0 (`ctx2/viv.log`; 35-443 0; single `s_c2b` 0 / 0) |
| in-design reg-reg per family | >= +1.0 | worst +1.754 (PE chain internal) in `ctx2`; **program bus +3.756** (see below) |
| unrouted | 0 | 0 routing errors, 822,640 / 822,640 nets routed (`ctx2/rpt/route_status.rpt`; 1 net "explicit gaps" as rd1-rd4) |
| engine LUT | <= 67.7k | `u_eng` c2 57,906-57,911 in context (`ctx2/rpt/route_util_hier.rpt`, `hier2.py`), single 58,929 (rd4 58,759: +170 LUT, +4,410 FF `u_bc_*`, 0 LUT in the trees) |

## Program-bus family (the failed item), worst of 100, code RAM `u_cmem` DIN (`rpt/din_code.rpt`, `din.log`)
| | rd4 ctx1 | rd5 `ctx2` | rd5 `s_c2b` |
|---|---|---|---|
| `u_bc_bus r_reg -> u_cmem DIN` | +0.741 (`pl_reg`, route 5.8 ns, fanout 27-28) | **+3.756** (`g_blk[2].u/u_c2`) | **+4.306** (route 1.86 / logic 0.08 ns, 0 LUT, fanout 6, 100 / 100 into BRAM DIN) |
| code RAM ADDR / WE (`din_codectl`) | - | +3.266 (fanout median 76, max 78, hard block 100 / 100) | +3.752 |
| lane lp / tp RAM DIN, WE, ADDR (`din_lane`) | +1.900 | +4.792 | +5.610 |
`fam_pg_pe` (`pg` group = `u_pg` + `u_bc_*`): +3.266 in context, now `cfg_nch` -> PE sequencer (route 2.68 / logic 0.34 ns, 2.46 LUT levels, fanout median 27 max 76, 24 of 100 into a hard block); all-engine DIN minimum over every `u_cmem` incl. the neighbour engines' harness-loaded `w_reg` = +3.614.

## In-design families, all engines in context (`ctx2/ana.log`, `rpt/fam_<src>_<dst>.rpt`; rd4 ctx1 in brackets)
| family | worst | route / logic ns | LUT lvls | fanout med / max | hard block |
|---|---|---|---|---|---|
| PE chain internal (`f_lead -> part_sum / o_sum CE`) | +1.754 (+2.014) | 4.26 / 0.21 | 1.07 | 152 / 184 | 7 / 100 |
| PE -> col (`o_vld -> es_reg CE`) | +1.872 (+1.609) | 4.48 / 0.20 | 1.0 | 160 / 160 | 0 |
| col internal (`wp -> es_reg CE`) | +1.924 (+1.624) | 4.46 / 0.19 | 1.19 | 160 / 161 | 0 |
| win internal (`e_patch -> wg_data`, `wg_addr -> BRAM ADDR`) | +1.983 (+1.600) | 3.43 / 0.08 | 0.0 | 43 / 144 | 61 / 100 |
| pg -> col (`cfg_nch -> PE seq -> resv -> free`, source cfg reg) | +2.642 (+5.011) | 2.38 / 0.51 | 4.79 | 28 / 28 | 0 |
| pg internal | +2.795 (+2.271) | 3.08 / 0.14 | 0.45 | 34 / 40 | 0 |
| lane internal (`ts -> DSP A`) | +2.813 (+2.985) | 3.14 / 0.51 | 4.53 | 60 / 61 | 100 / 100 |
| pg -> PE / pg -> lane | +3.266 / +4.792 (+0.741 / +1.900) | see above | | | |
| col -> lane (`mem_reg -> raw_r`, BRAM output reg now on) | +4.756 (+2.628) | 0.91 / 0.25 | 0.84 | 1 / 8 | 58 / 100 |
| win -> PE, win -> col, PE -> win, col -> win, col -> PE | +4.681, +4.128, +4.989, +3.810, +4.044 (win -> PE was +3.791) | | | | |
| lane -> col / out, out -> col / lane / out, pg -> win, top -> lane / top | +3.858 / +4.807, +4.255 / +4.461 / +4.077, +4.568, +5.066 / +4.503 | | | | |
| inter-engine links (top -> link, win -> link, out -> link, link -> win / out / top, link -> link) | +3.512, +4.266, +3.944, +3.671, +4.192, +5.120, +5.404 | | | | |
- Harness families (not gated): `rst_n_reg_replica` -> engine CE / R: +1.197 (rd4 +1.352), also the chip WNS (`route_timing.rpt` WNS +1.197, WHS +0.001, TNS 0.000, 0 failing of 1,040,830 endpoints); stim -> engine >= +4.975; engine -> obs >= +4.212.
- Worst 200 all paths (`route_paths200.rpt`, `bin.py`): +1.197 .. ; route 5.21 / logic 0.17 ns (96.9 % route), 1.00 LUT level, fanout median 165 max 165, 0 of 200 into a hard block; origin 200 / 200 harness reset replica (189 -> `pl_reg CE`, 8 -> `g_chk.cr_reg CE`, 2 -> `ad_reg CE`, 1 -> `pe_reg CE`, reset enable fan-out of the harness, real chip = reset tree). No engine data path is in the worst 200 (rd4: 25 of 200 were `u_pg`).
- Fill (`ctx2/rpt/route_util.rpt`): CLB LUT 339,161 (32.94 %), FF 441,096 (rd4 411,695), CLB fill **59.93 %** (77,125 / 128,700; rd4 58.56 %), B36 1,768.5 / 2,112 (83.74 %), DSP 1,132 / 1,320 (`dsp_props.rpt`). Single c2 (`s_c2b`): WNS +2.166 (rd4 +1.102), 59,013 LUT, 75,304 FF, 367.5 B36 (`route_util.rpt`); worst families PE -> col +2.166, col -> col +2.169, PE -> PE +3.045, win internal +2.961, pg internal +3.146, col -> lane +5.112.
- RAM output registers (`bram_post.log`): single 369 RAM cells, DOB_REG = 1 on 368 (the 369th, `u_col mem_reg_2` RAMB18, has DOA_REG = 1), 0 NOREG; `ctx2` 1,785 cells, 0 NOREG (rd4: 72). `eng_col` pixel RAM, `eng_lane` lp / tp, `eng_res` all take the latency (no other consumer; shown by the exact benches).
- Superseded round 1 (`ctx1`, ED = 2): WNS +0.756, pe -> col +1.172, col -> col +1.085, code DIN +3.683, 21 lp_mem cells NOREG: in-design pass but near the limit, replaced by `ctx2` (+1.754 minimum).

## Notes
Margins shrink with fill (single +2.166, context +1.754 on the CE fan-outs `f_lead / o_vld / wp`, rd2 type nets): the next lever, not needed for this gate, is per-group replicated enables. Local volume `/` (overlay) was 100 % full during the work (404 / 421 GB; scratchpad parent 116 GB, my `rd5v/work` 4.2 GB, no deletion allowed): a few tool outputs were cut and re-read.
