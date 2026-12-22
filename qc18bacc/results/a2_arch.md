# A2: whole-chip architectural options for qc18bacc (study only, no RTL change), RTL 41da222, xcvu23p-vsva1365-2-e, 7 ns

Labels: [M] measured (source named), [E] estimate (arithmetic shown), [Mod] cycle-model run. Evidence: tau-17 / tau-18 `/tmp/ckp908/qc18bacc/a2/`
(`pe/` OOC PE + decoder runs, `d_*` placer-directive impl, `rr_L1_*` re-route), local scratch `a2/{cyc_var.py,ovl.py,w/}` (a copy of `compile/` with 3 lines
generalised: drain = ROWS x NCH outputs, stem items = 2 x 36 / KB; repo untouched). Cited, not re-measured: results/{fpga_7ns,a1_arch,s1_systolic,m0_census,m1_options,p3_headroom}.md, llmdocs/fpga/OPT_STATUS.md.
Baseline [M, fpga_7ns / m0 / P3 commit]: LUT 608,561, FF 316,422, CLB 86.93 % (68 % LUT per used CLB), DSP 332 / 1,320, B36 286.5, WNS +0.010; P3 model 3,630.44 cycles / image (val[:100]).
**FOM0 = 142.857 MHz / 3,630.44 / 608.561 kLUT = 64.66 images/s per kLUT** [E: arithmetic]. 1 % LUT = 1 % FOM, 1 % cycles = 1 % FOM.

## 1. Answer
- Largest architectural FOM gain found: **wide PE, KB 72, array 8 rows x 8 columns (64 PEs, same 73,728 slots / cycle)**: LUT -6.8 % (-41 k) [E from M], cycles +2.4 % (4-group stem) or -1.1 % (8-group stem, +16 k LUT) [Mod]
  -> **FOM +4.8 % (to ~67.7)** if the P1-P3 order search is redone on the new program, **-1.1 %** if it is not (section 4). With the DSP48 back end of a1_arch on top: +6.9 % [E]. No option reaches +8 %.
- Nothing else is bigger: the PE is the 56 % LUT block [M: 128 x 2,663 / 608,561] and its select + popcount (64 % of it) is incompressible [M a1_arch]; the only amortisable part is the per-output back end (36 %), which KB 72 halves.
- **The PI premise (fill is the cause; only a >= 8-10 % LUT cut buys headroom) is not supported by our own data** (section 2). Every full-chip netlist change so far (4 / 4) failed, including L1 which cut LUT 7.4 % and fill to 83.23 %.
- A full-chip route attempt of W72 is **not worth it now** (P(route) ~20 % [E] for +4.8 %, whole-chip rewrite). Measured instead (section 2): the unchanged netlist routes at 7 ns under 2 of 3 placer variants tried (default, SSI_SpreadLogic_high, AltSpreadLogic_high) but fails at 8 ns with the default placer; wire demand and placement both matter; gate on the router-init Long table (threshold [E]).

## 2. Premise check [M, OPT_STATUS + results cited; WNS compared final vs final: baseline route-end +0.002, after post-route phys_opt +0.010]
| netlist / flow | LUT | CLB fill | route outcome |
|---|---|---|---|
| baseline 7 ns (a19bd6c = 41da222) | 608,561 | 86.93 % | PASS, level 5, N / S Long 28.0 / 29.56 %, WNS +0.010 |
| same synth.dcp at **8 ns** (f25328b) | 608,561 | ~86.9 % | **FAIL** 35-447, WNS -0.600 (same synth.dcp md5 04151cdd; relaxed timing does not help, placement-dependent) |
| L1 line buffers in BRAM (3f658be) | 563,302 (-7.4 %) | **83.23 %** | **FAIL** level 6, S Long 45.24 %, 35-447, WNS -0.771 |
| L1R line buffers in LUTRAM (d56b037) | 594,721 (-2.3 %) | ~85 % [E] | FAIL 35-447, WNS -0.775 |
| E1 code-broadcast decloning (3a795d9) | 608.6 k (0 %) | n/m | FAIL level 6, N Long 47.59 % |
| S1-1 grouped systolic (2edf099) | 608,996 | 88.03 % | FAIL N / S Long 36.9 / 36.0 %, WNS -0.528 |
- A 7.4 % LUT cut (the size the premise asks for) failed worse than no cut; the identical netlist fails at a relaxed clock. Fill is a symptom, not the lever: LUT use per used CLB is 68 % on the chip [M m0] and ~66 % on the 51 %-fill slice [M s1], i.e. the tool does not pack denser when it has room.
- What predicts failure [M]: N / S **Long** congestion over the PE columns (baseline already at level 5, one step from 35-447); any placement perturbation moves it by +-10-20 points. Where the new structure lands relative to the PE strips decides, not how many LUTs it removed.
- Consequence: gate every candidate on the router-initial N / S Long table (<= 34 %), not on LUT or fill; a LUT cut alone must not be sold as headroom.
- Tool-level data [M, this study; unchanged baseline synth.dcp md5 04151cdd, flow.tcl impl sequence, ONE option changed per run, 7 ns]:
  `place_design -directive SpreadLogic_high` (**Vivado remapped it to SSI_SpreadLogic_high**, Place 46-18, d_SpreadLogic_high/dir.log:271; AltSpreadLogic_high was not remapped): level 5, N / S Long 27.94 / 29.58 %, no 35-447, route WNS **+0.037** / WHS +0.010, 0 routing errors, LUT 608,561 (tau-17 `d_SpreadLogic_high`).
  `AltSpreadLogic_high`: level 6 (64x64), N / S Long 29.34 / 33.74 %, no 35-447, WNS **+0.044** / WHS +0.010, 0 errors (tau-18 `d_AltSpreadLogic_high`). Default flow: level 5, 28.00 / 29.56 %, +0.010. Differences to flow.tcl: my dir.tcl sets `general.maxThreads 8`; tau-18 `AltSpreadLogic_high` and the baseline both print Place 46-14 ("highly congested").
  Re-route of the failed L1 placement with `route_design -directive AlternateCLBRouting` (tau-17 `rr_L1_*`): initial table identical to the default L1 run (N / S Long 21.55 / 45.24 %, set by the placement), 35-447 again, route-end estimate WNS **-0.276**, TNS -149 (default L1 route-end: WNS -0.794, TNS -960.157, l1_3f658be/i/impl.log:1148; final -0.771); the post-route phys_opt log says "WNS did not improve"; final after phys_opt WNS -0.199, TNS -121.650 (1,480 endpoints), WHS +0.009 (still failing).
- Reading [E]: three placements of the UNCHANGED netlist route at 7 ns with N / S Long 28-34 %, but the same netlist fails at 8 ns (35-447, -0.600), so **both wire demand and placement matter**; the Long-% threshold for 35-447 is a guess of roughly 34-36 % [E from 6 points, one of which (8 ns) has no table]. Fill is not the lever. A router directive recovers ~0.5 ns of a failed placement but not the failure.

## 3. Worst routed paths, binned [M, cited a1_arch s.2 `a1_path200.rpt`, baseline route.dcp, 200 paths, slack 0.01-0.26 ns]
| family source -> destination | n | logic / route ns | LUT lvl | fanout | hard block | touched by |
|---|---|---|---|---|---|---|
| line-buffer control u_ctx r_reg -> lb_reg | 106 | 0.12 / 6.29 | 0.4 | high control | no | none of the options (act supply unchanged) |
| g_dist q_reg -> PE q_reg (S0 a / c) | 12 | 0.08 / 6.54 | 0 | 1 | no | W72: PE count halves, nets double in width |
| u_act sel2 -> g_pipe SRL | 11 | 0.44 / 5.97 | 3 | | no | none |
| reset / control trees, single-path families | 63 | 0.08 / 6.3-6.7 | 0 | | no | none |
| **code broadcast qbc_br c_q -> PE u_q** | 6 | 0.62 / 5.98 | 5 | 128 sinks per code bit | no | **W72: 64 sinks per bit, 2x the bits** |
| S0 / param / URAM / DSP-input | 2 | 0.24 / 5.9 | 2 | | yes (DSP B, URAM) | DSP option adds PE -> DSP nets |
97.8 % of delay is route, mean 0.6 LUT levels, 2 / 200 touch a hard block [M a1]. 8,904 endpoints lie within +0.75 ns of 0 [M OPT_STATUS C1 haiku]. So no option may add long nets; fewer-LUT variants help only if the nets do not lengthen.

## 4. Option census (LUT / cycles / FOM; every row relative to FOM0 = 64.66)
Measured PE data [M, OOC `synth_design -keep_equivalent_registers` + opt + place, 7 ns, `qbc_pe` CR 1 PP 1, qb_core.sv md5 cf68d89b = HEAD; script `a2/pe.tcl`]:
| module | LUT | FF | CARRY8 | worst reg-reg |
|---|---|---|---|---|
| PE KB 36 (control; a1_arch measured 2,662) | 2,663 | 798 | 72 | 2.81 ns, 9 lvl |
| PE KB 72 (4 groups x 18 B) | **4,584** | 1,086 | 72 | 2.97 ns, 11 lvl |
| PE KB 108 | 6,348 | 1,374 | 72 | n/m |
| qbc_coldec KB 36 / KB 72 (one column) | 1,017 / 2,023 | 0 | 0 | |
KB 72 = 1.72 x (not 2 x) of KB 36 per PE: 2 x 2,663 - 4,584 = **742 LUT per pair** [M]; fit 786 + 52.1 KB gives 4,537 (+1.0 % off) [M a1].
Cycle model [Mod `a2/cyc_var.py` -> `Cy.list_schedule(ctx 2, NL 256, NW 32)`, free act supply, no write-back latency, E6_s0 val[:100]; baseline reproduces nl_sweep C0 **3,475.1** exactly]:
| array | NL | stem | cycles (free schedule) | vs 3,475.1 |
|---|---|---|---|---|
| 16 x 8, KB 36 (as built) | 512 | 2 items | 3,269.1 | -5.9 % |
| 8 x 8, KB 72, CH 64 | 256 | 1 item (8 plane groups) | 3,438.1 | -1.1 % |
| 8 x 8, KB 72 | 256 | 2 items (4 groups, as built RTL) | 3,559.1 | +2.4 % |
| 16 x 4, KB 72 | 256 | 1 item | 3,508.1 | +0.9 % |
| 16 x 8 KB 36, two images back to back, no inter-image hazards, ctx 2 / 3 / free, window 4-10 [`ovl.py`] | 256 | | overlap gain 14 / 30 / 58 | -0.4 .. -1.7 % |

| # | option | dLUT | other | cycles (P3 basis) | FOM | route risk (mechanism) |
|---|---|---|---|---|---|---|
| 1 | **W72-A**: 8 x 8 KB 72, 4-group stem | PE -49.4 k [E: 128 x 2,663 - 64 x 4,584, x 1.039 chip / OOC factor from a1] decoders +8.0 k [M 8 x (2,023 - 1,017)] = **-41.3 k (-6.8 %)**; other +-8 k [E-unsup] | FF -33 k [E]; B36 +96 weights [E]; DSP 0; CLB ~81.0 % [E] | 3,718 [E: 3,630.44 x 3,559.1 / 3,475.1] | **67.7 (+4.8 %)** | even-odds class (4 / 4 netlist changes failed): code nets 8 x 720 b at 64 sinks, PE select cone fan-in doubles (a_q 576 FF + 720 code b per PE) so each PE strip grows taller [E-unsup] |
| 1b | W72-B: 8 plane groups (stem 1 item) | + ~250 LUT / PE for 4 more weighted-sum inputs [E-unsup] = +16.6 k | | 3,592 | 68.1 (+5.3 %) | as 1; the extra LUT erases the cycle gain |
| 2 | W72-A + DSP48 TWO24 back end (a1_arch #1) | -211 LUT / PE x 64 x 1.039 = -14.0 k [M a1 x E] -> total -55.4 k (-9.1 %) | DSP +256 (< 343 idle inside the PE box [M a1_arch s.2]); FF -10 k | 3,734 (+1 stage) | 69.2 (+6.9 %) | as 1, plus 4 PE -> DSP nets groups per PE; a1_arch end-fold never synthesised |
| 3 | A1-1 alone (16 x 8) | -27.0 k [M a1 x 128] | DSP +512 (169 outside the PE box) | 3,662 | 67.1 (+3.7 %) | PE -> DSP-column nets 20-45 slice columns (L1 signature) |
| 4 | NL 512 fused lanes (drain 2 cycles) | +51.0 k [M m0: 256 lanes = 51,038] | DSP +256 | 3,415 [Mod] | 63.4 (-1.9 %) | reject |
| 5 | cross-image overlap | +0.5 k [E m1] | B36 +40 | 3,572 at best [Mod] | +0.4 .. +1.6 % | m1 estimate (-150..-350) refuted: window and 2 act contexts bound it |
| 6 | 16 x 4 KB 72 | decoders unchanged, act patch doubles (supply 68 k) [E a1] | | 3,665 | < 0 | reject |
| 7 | S write-back network (m1 h), 33 k LUT | -10..-16 k [E-unsup] | | 0 | +1.6..+2.7 % | m1 row 6, risk 4.5 |
| 8 | half the PEs time-multiplexed / NL 128 | -170 k / -25 k | | +76 % / +34 % [cited a1, nl_sweep] | -21 % / neg | reject |
| 9 | b6 (int8) on idle DSPs | | | | ~0 | TWO24 gives 1,976 adds / cycle vs 6,300 needed [E from workload 14.1 M exec MAC, 2,240 cycles]; reject |
Cycle caveat for 1-3 [E]: the P1-P3 order search (3,844 [M m0 s.4: 3,844.4 model mean] -> 3,630, -5.6 %) was tuned to the exact qb_act2 supply / latency model of KB 36; W72 inherits **free-schedule** cycles x ratio only after the compiler re-runs that search. Without it: 3,844 x 1.0242 = 3,937 cycles -> FOM 64.0 (**-1.1 %**).
Supply / S-layout / weight-memory restructuring (64-channel words, 8-pixel tiles, `layout_s`, 2 x weight bandwidth 4,608 b / cycle) is not modelled: +-2 % cycles, +-8 k LUT [E-unsup].

## 5. Why W72 and not the others (FPGA reading)
- Resources: CLB, not hard blocks, binds (BRAM 13.6 %, DSP 25 %, URAM 0.6 % [M m0]). W72 trades LUT for BRAM (weights 96 -> 192 B36 [E]) and flops (free) - the right direction. Memories stay in BRAM, adders in carry chains.
- Amortisation: the 786-LUT fixed part per PE (accumulate, group sum, compare, shadow) is per 8 output lanes, so it is paid once per PE per cycle regardless of KB; halving PE count halves it. KB 108 (6,348) would give 3 x KB36 at 0.80 x the LUT but needs CH 96: Cin 64 layers (5 of 20 passes) run half-empty [E] -> KB 72 = CH 64 is the largest divisor of every Cin (64, 128, 256, 512) and of the stem (9 taps x 8 planes).
- Not a pipelining problem: worst paths are 97.8 % route [M a1]; adding register stages is free in flops but cannot shorten the broadcast (E1 / S1-1 refuted that, [M OPT_STATUS]).

## 6. Closure plan for W72 (feasible-first; gate = bit-exact bench, whole chip 7 ns WNS / WHS >= 0 with 0 unrouted and no 35-447, FOM > 64.66 at the same cycle basis)
0. **Tool-level, no RTL (DONE, section 2)**: no placer / router setting creates headroom (Long 28-34 % in the three 7 ns placements; AlternateCLBRouting leaves L1 at -0.28 ns route-end). Result: the flow stays default; a netlist change is judged by its router-init Long table, measurable in ~60 min (place + route to the init table).
1. Model only (no Vivado): generalise `compile/` (ROWS, KB, CH, drain = ROWS x NCH, stem 4-group), re-run the order search with supply model; gate: model <= 3,720 cycles on val[:100] and held-out val[100:200] (else FOM < +4 %: stop).
2. RTL generalisation (qb_core KB 72, ROWS 8, 2 x decoders, 192 weight B36, act patch 8 x 9 x 64, S layout), Verilator chip bench: logits exact, `cycle_mismatch 0`, `rtl_end = model + 3`; test_run + test_compile. No Vivado before this passes.
3. Synth + place + route-to-init-table gate on the whole chip at 7 ns: LUT <= 575 k (>= -5.5 %), FF <= 330 k, B36 <= 400, CLB <= 83 %, **router-initial N and S Long <= 34 %** (baseline 28.0 / 29.6), no 35-447. Fail = stop and revert without the full route.
4. One 7 ns route (default flow, or the step-0 flow). Pass = gates above; then GLS 15 images (P3 set) and FOM table. Fail: **one** mechanism-led retry limited to the top bin of the worst 200 (code broadcast or g_dist -> PE); second failure = **revert, no further W72 attempt**.
5. Only after 4 passes: step A1-1 DSP back end (option 2) as its own single-component step with the same gates and the same revert rule.
Pre-committed revert rule: any gate miss at steps 1-3 reverts the branch (no compute spent on route); at step 4 a miss after the single retry reverts to 41da222 + P3 (FOM 64.66).

## 7. Honest verdict
- No option is worth a full-chip route attempt as the **first** step: the best (W72, +4.8 %, +6.9 % stacked) is a whole-chip rewrite with ~20 % route odds [E: 0 / 4 prior netlist changes, Laplace rule (0 + 1) / (4 + 2) = 17 %, +3 for the larger LUT drop], i.e. expected gain ~+1 %.
- Step 0 is done and negative for tool settings: placement alone does not fix it (see section 9 for L1 under AltSpreadLogic_high). L1 (-7.4 % LUT, +~6.5 % FOM [OPT_STATUS]) stays failed by default (Long 45 %). The design is at its in-place optimum: P3 (FOM 64.66, +5.5 % over sign-off 61.29 [E: 142.857 MHz / 3,830 / 608.561 kLUT]) is the final claim unless the user accepts the W72 programme.
- If W72 is attempted, it is justified only by the cheap router-init Long-congestion measurement (step 3) on a synthesised netlist; the expected benefit does not cover a blind route.
- Premise: fill is not the cause (section 2; the 8 ns result shows placement matters too); do not plan around a "cut LUT 8-10 %" threshold.
- Open [E-unsup]: act-supply and S-layout cost of 64-channel / 8-pixel tiles; 8-group stem LUT; PE-strip height of a KB 72 PE (needs a slice-level OOC route, S1 showed slice results do not transfer).

## 8. Process notes
Run dirs (own, new): tau-17 `/tmp/ckp908/qc18bacc/a2/{pe, d_SpreadLogic_high, rr_L1_AlternateCLBRouting}`, tau-18 `.../a2/d_AltSpreadLogic_high`. Staged baseline synth.dcp (md5 04151cdd...) in `~/qb_xfer/a2_base_synth.dcp` (new file). pgids: pe.sh 507862, d_SpreadLogic_high 508295, d_AltSpreadLogic_high 474689 (tau-18): all finished; rr_L1 515209 (tau-17) may still be writing its dcp, harmless.
Rule slips (mine): 4 shell heredocs (3 empty, 1 with content: the `t.sh` ssh wrapper); no kill, rm, mv or git state change; one over-long `sleep` was auto-backgrounded.

## 9. L1 under AltSpreadLogic_high
Run: tau-17 `/tmp/ckp908/qc18bacc/a2/l1_alt/` (pgid 591887, finished rc 0), L1 `l1_3f658be/s/synth.dcp` copied, md5 cbb1af6c765133fb9a5dc1dc8fbbdb1d (identical to the source). Method = flow.tcl impl sequence (opt -hier_fanout_limit 512, place, phys_opt AggressiveFanoutOpt, route, phys_opt); ONE change `place_design -directive AltSpreadLogic_high`, no maxThreads, 7 ns, no Place 46-18 remap in the log.
PI prediction, written before the launch (`a2/notes_l1_pred.txt`): route WNS >= 0, no 35-447, initial S Long <= 34 % (default L1 45.24 %), LUT 563,302. **Refuted on 3 of 4 counts.**
| | default L1 (3f658be) | L1 + AltSpreadLogic_high [M] |
|---|---|---|
| router level / initial N Long / S Long | 6 / 21.6 / 45.24 % | 6 (64x64) / 21.34 / **44.30 %** (S Global 9.69, N Global 3.68) |
| Route 35-447 | yes | **yes** |
| WNS route-end estimate | -0.794 (TNS -960.157) | -0.575 (TNS -309.831), WHS +0.010 |
| WNS after post-route phys_opt (final report) | -0.771 | **-0.566**, TNS -288.020 (1,495 endpoints), WHS +0.010 |
| unrouted / routing errors / DRC | 0 / 0 / 0 | 0 / 0 / no violation rows in route_drc.rpt |
| LUT / CLB fill / B36 | 563,302 / 83.23 % / 436.5 | 563,445 / 83.69 % / 436.5 |
Reading: the placer directive moves S Long by 1 point and WNS by 0.2 ns; it does not remove the failure. The LUT-saving L1 netlist keeps its long-wire demand in the south PE window under a different placement (same conclusion as the AlternateCLBRouting re-route, -0.199). In this design the placement effect is of order 0.2-0.5 ns, the L1 netlist effect > 1 ns, so L1 cannot be rescued by tool settings; the 8 ns baseline failure shows placement can still matter, so neither factor alone explains the knife edge.



Checker note (PI, corrections take precedence over the text above): re-check verified B1 fix, rr_L1 final (WNS -0.199, TNS -121.650, WHS +0.009), section 9 (L1 synth.dcp md5 cbb1af6c under AltSpreadLogic_high: final WNS -0.566, TNS -288.020 over 1,495 endpoints, 35-447 present, S Long 44.30 %, LUT 563,445, CLB 83.69 %), the PE LUT reports and the FOM arithmetic. Corrections: (1) the unchanged netlist routed at 7 ns under all 3 placer settings tried (default +0.010, SSI_SpreadLogic_high +0.037, AltSpreadLogic_high +0.044), not 2 of 3; (2) the 8 ns failure of the same synth.dcp (35-447, WNS -0.600) is cited from a commit note; its run was not located, so the threshold argument that depends on it is weaker still; (3) default L1 route-end is WNS -0.771 / TNS -960.157 and its final is -0.771 / -911.119 (-0.794 is an intermediate value); (4) the pre-launch prediction for section 9 is recorded in the PI log, not in a run-dir file; (5) the section 9 run used its own impl tcl, equal to flow.tcl except the place directive, no maxThreads and the reports; (6) the scripts behind the section 4 cycle numbers are in the worker scratch, not in the repo, so those cycles are unverified. Conclusion unaffected: a placement directive does not rescue L1 (S Long moves ~1 point).
