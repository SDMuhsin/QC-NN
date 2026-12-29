# opt_rank_d2: drop-in optimisations for the 12-31 06:00-18:00 window (analysis only, no RTL change)

Code 7fe35ab. FOM = img/s per kLUT at 7 ns, img/s = 1 / (7 ns x cycles per image). Every FOM below is given as **raw / +stall** (5 % stall margin on the interval) and compared like for like.
Constraint chosen by the PI: **img/s >= P3 (39,376), best FOM under it.** Each candidate is kept only if the whole chip re-routes at 7 ns and the whole-network bench stays bit-exact (CHIP3D_PLAN.md).
Labels: [M] measured Vivado (file + row given), [E] estimate (arithmetic given), [rd] rdpipe model output.
Revision 2: fixes an independent checker's findings (raw vs +stall FOM comparison; T sweep below 3,400; eng_bl DIST is not always on; utilisation, B36 and DSP wording).

## Sources (scratch, `/tmp/qcnn_scratch/optrank/`)
- `rd_wide.txt`: `python3 -m qc18bacc.compile.rdpipe E6_s0/best.pt --t-lo 3400 --t-hi 6400 --step 20` (committed constants).
- `rd_meas.txt`: the same sweep with the measured in-engine costs `--lut-pe 2054 --lut-lane 125 --y2v 0.62 --int8-factor 0.927`.
  Measured basis: PE 2,022-2,054 [M] rd6 sec. 1 "each lpe"; lanes 82-139 [M] rd6 sec. 4 row 2; engine y2v 0.59-0.68 [M] rd6 sec. 5; int8 PE 1,904 [M] rd3.
- `tsweep.txt`, `tdetail.txt`: `tsweep.py` (rdpipe.plan at **every T from 2,700 to 3,700 in steps of 2**, printing only the T where the plan changes) plus per-engine n, NL, GWK, SB, LAW and DIST at T 3,328 / 3,382 / 3,628 / 4,100.
- `lanes_dh.txt`: the NL needed for eng_bl input-FIFO caps of 4 / 6 / 8.
- `bin_rate.py --picks`: the binary PE counts already benched (calibration + held-out, full-tensor compare).
- Measured sub-blocks: `qc18bacc/results/rd6_bin_route.md` sec. 1 / 2 / 4 / 5; `qc18bacc/results/rd5_eng_route.md` (int8 engine, block-RAM lane parameters, BRAM -> DSP paths).

## 1. Operating point T (generics only), at img/s >= P3
Every distinct plan in T 2,700-3,700 [rd]. **No plan exists below T 3,302**: the b6.c1 worst image never goes under 3,302 cycles, at any PE count (floor reached at 15 PEs).
| T | interval | img/s raw / +stall | PEs | LUT | B36 (fill of 2,112) | DSP (fill of 1,320) | FOM raw / +stall | >= P3 raw / +stall |
|---|---|---|---|---|---|---|---|---|
| 3,302 | 3,302 | 43,264 / 41,204 | 126 | 407.4k | 1,449 (68.6 %) | 607 (46.0 %) | 106.2 / 101.1 | yes / yes |
| 3,314 | 3,313 | 43,120 / 41,067 | 125 | 405.2k | 1,440 (68.2 %) | 599 (45.4 %) | 106.4 / 101.4 | yes / yes |
| **3,328** | **3,328** | **42,926 / 40,882** | **119** | **385.6k** | **1,378 (65.2 %)** | **589 (44.6 %)** | **111.3 / 106.0** | **yes / yes** |
| 3,382 | 3,382 | 42,240 / 40,229 | 118 | 383.4k | 1,365 (64.6 %) | 581 (44.0 %) | 110.2 / 104.9 | yes / yes |
| 3,472 | 3,471 | 41,157 / 39,197 | 116 | 378.8k | 1,343 (63.6 %) | 564 (42.7 %) | 108.7 / 103.5 | yes / **no** |
| 3,460 | 3,459 | 41,300 / 39,333 | 117 | 381.0k | 1,356 (64.2 %) | 572 (43.3 %) | 108.4 / 103.2 | yes / **no** |
| 3,628 (headline) | 3,575 | 39,960 / 38,057 | 115 | 376.5k | 1,330 (63.0 %) | 556 (42.1 %) | 106.1 / 101.1 | yes / **no** |
| 4,100 (reference only) | 4,097 | 34,869 / 33,208 | 92 | 292.6k | 1,090 (51.6 %) | 412 (31.2 %) | 119.2 / 113.5 | **no / no** |
- **Best under the constraint: T 3,328, FOM 111.3 / 106.0 (+4.9 % against the headline, both columns).** It is also the only top point that stays above P3 with the stall margin included, apart from 3,382 and the 3,30x points.
  Runners-up: T 3,382 (110.2 / 104.9), 3,472 (108.7 / 103.5), 3,460 (108.4 / 103.2); the last two drop below P3 with the stall margin.
- Why it works: for every T in [3,328, 3,628] the binary passes keep the PE counts and NL of T 3,628. Their cycles are 2,048-3,328, data-independent, and the largest are the 3,328 of b2.c2 / b3.c2 / b4.c2 / b5.c2.
  So the headline pays for binary engines that can already run at 3,328, while b6.c2 (worst image 3,575) sets the interval. Adding 3 b6.c2 PEs and 1 b6.c1 PE costs +9.1k LUT (+2.4 %) and buys +7.4 % img/s.
  At T 3,328 the bottleneck becomes the data-independent binary 3,328; b6.c2's worst image is 3,291.
- Below 3,328, the binary b2.c2-b5.c2 passes must step up in PEs, so LUT jumps (+19.6k at 3,314) and FOM falls.
- Changes against T 3,628 (`tdetail.txt`):
  - binary engines: none (n and NL identical);
  - **b6.c1 13 -> 14 PEs**, **b6.c2 27 -> 30 PEs**; b6.sc 2 and the int8 wide lanes (3 per int8 engine) unchanged;
  - stem lanes 19 -> 20 (rate-matched); hm 8 lanes unchanged.
  - At T 3,382: b6.c1 14, **b6.c2 29**.
- **Never benched**: b6.c1 at 14 PEs and b6.c2 at 30 PEs (int8 PE sweeps were c1 13 / 24 / 40, c2 27 / 48, sc 2 / 8 / 16 / 32); for T 3,382, b6.c2 at 29.
  Every binary count at T 3,328 is the T 3,628 count (bin_suite + bin_rate calibration).
  For reference, T 4,100 would introduce 14 never-benched binary counts (n 4 on b0-b3, b5, b7 and b4.c2; n 2 on b2.c1 / b4.c1; n 1 on b2.sc), plus b6.c1 12 and b6.c2 24.
- Utilisation, raw PE-cycles / (n x interval):
  - T 3,628: binary 0.57-0.92 (b2.sc and b4.sc 0.57; rdpipe prints these with the stall margin: 0.55-0.87); b6.c1 0.93, b6.sc 0.80, b6.c2 0.97.
  - T 3,328: binary 0.62-0.98; b6.c1 0.93, b6.sc 0.86, b6.c2 0.94.
  - T 4,100: all binary 1.00 except b4.sc 0.50 (2,048 cycles, 1 PE is its minimum); b6.c1 0.88 (4,097), b6.sc 0.70, b6.c2 0.95 (4,096).
- DSP per plan = 8 per int8 PE + 2 per int8 wide lane + 1 per rq_lane (binary, stem, hm):
  - T 3,628: 42 x 8 + 9 x 2 + (175 + 19 + 8) = 336 + 18 + 202 = 556;
  - T 3,328: 46 x 8 + 9 x 2 + (175 + 20 + 8) = 368 + 18 + 203 = 589;
  - T 4,100: 38 x 8 + 6 x 2 + (76 + 16 + 4) = 304 + 12 + 96 = 412.
- Measured-cost check [rd-meas]: the same picture; T 3,628 gives 118.5 / 112.9. The 3,328 point was not re-run at measured costs. The binary side is identical, so the delta is the 4 int8 PEs (4 x 1,904 = 7.6k [M]) plus 1 stem lane.

## 2. Lane-parameter RAM: which engines use distributed RAM today
eng_bl instantiates eng_lq with `.DIST(LAW <= 6)`, where LAW = GWK + SB and SB = clog2(ceil(8 / NL)) (1 when NS = 1).
| engine (T 3,628 = T 3,328) | n | NL | GWK | SB | LAW | DIST now | LUTRAM [E] | if block RAM: RAMB18 per PE | B36-eq |
|---|---|---|---|---|---|---|---|---|---|
| b0.c2, b1.c2 (each) | 6 | 8 | 1 | 1 | 2 | yes | 2,256 (= [M] rd6 sec. 1, 6 x 376) | 10 lp + 8 tp = 18 | 54 |
| b2.sc | 2 | 8 | 3 | 1 | 4 | yes | 752 | 18 | 18 |
| b2.c2, b3.c2 (each) | 5 | 3 | 2 | 2 | 4 | yes | 720 | 4 + 3 = 7 | 17.5 |
| b4.sc | 1 | 8 | 5 | 1 | 6 | yes | 648 | 18 | 9 |
| b4.c2, b5.c2 (each) | 5 | 2 | 3 | 2 | 5 | yes | 480 | 3 + 2 = 5 | 12.5 |
| **b7.c2** | 5 | 1 | 4 | 3 | **7** | **no: already block RAM** | 0 | - | 0 |
| hm (eng_hm -> eng_bl) | - | 8 | 5 | 1 | 6 | yes | 646 [M] (rd6 sec. 1 hm) | 18 | 9 |
- [E] LUTRAM = n x ceil(NL x 81 / 14) x 8 (RAM32M16, up to 32 deep), and ~1 LUT/b at 64 deep (hm). Sum over the DIST engines: 8,312 binary + 648 hm = 8,960 [E].
  **Measured: 7,502 [M]** (rd6 sec. 4 row 3, census of the routed binary engines; b7.c2 contributes 0 there because its lane RAM is block RAM) **+ 646 [M] hm = 8.1k.** Use the measured figure.
- Block RAM per PE = ceil(45 NL / 36) + ceil(36 NL / 36) RAMB18 (SDP, 36 b, depth <= 512). At NL 8 that is 10 (lp) + 8 (tp) = 18 RAMB18 = 9 B36-eq.
  The checker counts 10 B36 at NL 8; take 10 as the upper bound (Vivado may not pair the lp / tp halves). Total +204 B36-eq, upper bound +220 (16 NL-8 PEs incl. hm).
  The int8 lanes confirm the formula: 174 + 63 b -> 5 + 2 RAMB18 = 3.5 B36 (B36_ENG_I8, rd5).
- Fill after the change at T 3,328: B36 1,378 -> **1,582-1,598 (74.9-75.7 %)**; at T 3,628: 1,330 -> 1,534-1,550 (72.6-73.4 %).
- At T 4,100 (reference only): b4.c2 / b5.c2 move to NL 1 with LAW 6 (still DIST), b7.c2 stays block RAM. 4,300 LUT [E] x 0.90 (measured / estimate at T 3,628) = ~3.9k, +90.5 B36-eq.

## 3. Candidate table (at the chosen T 3,328 unless stated)
| # | candidate | (1) mechanism | (2) LUT saving, arithmetic | (3) throughput | (4) FOM raw / +stall | (5) RTL size | (6) route risk at 7 ns | (7) bench | (8) <= 6 h one agent |
|---|---|---|---|---|---|---|---|---|---|
| 1 | **Operating point T 3,628 -> 3,328** | b6.c1 13 -> 14 PEs, b6.c2 27 -> 30 PEs, stem lanes 19 -> 20; binary engines unchanged | LUT **+9.1k** [rd] (376.5k -> 385.6k); measured basis 4 x 1,904 [M] = 7.6k + eng_col per PE + 1 lane | interval 3,575 -> 3,328: **+7.4 %** (39,960 -> 42,926 img/s; with stall 40,882 >= P3, the headline's 38,057 is not) | **106.1 / 101.1 -> 111.3 / 106.0 (+4.9 %)** | parameter-only: export_eng `--npe` for b6.c1 / b6.c2 + the chip-top generic table | **low-medium.** B36 +48 (65.2 %), DSP +33 (44.6 %), CLB fill +~2 %. The b6.c2 engine grows 27 -> 30 PEs: its CE fan-outs (`f_lead` / `o_vld` / `wp`, fanout 152-184, +1.754 in rd5 context, the worst in-design family there) grow with it, and eng_bcast goes to 5 groups of 6. Binary engines identical | run_eng c1 14 / c2 30 (exact, + 3 faults FAIL), cal_eng at 30; whole-network bench >= 64 images; whole-chip cycles/img <= 3,328 x 1.05 | yes: smallest change; benches can be prepared on 12-30 |
| 2 | **Lane-parameter LUTRAM -> block RAM** in the DIST engines (all c2 / sc except b7.c2, and hm) | eng_lq's block-RAM branch (already used by the int8 engines and by b7.c2: read at `go`, RAM output reg, lane input reg, ED 3; same timing as the distributed branch by construction). Make DIST a parameter of eng_bl (pass-through in eng_bin / eng_hm), set to 0 | **8.1k [M]** = 7,502 (rd6 sec. 4 row 3) + 646 (hm), the same at T 3,328 and 3,628 (identical binary engines) | none | at T 3,328: 385.6k -> 377.5k, **111.3 / 106.0 -> 113.7 / 108.3 (+2.2 %)** | one module (~3 lines) | **low-medium.** It removes the worst in-design family of rd6 ctx1: +1.877, `tg_reg_rep` fanout 336 -> LUTRAM RADR -> DSP A, route 4.35 ns (rd6 sec. 2). Block RAM -> DSP already routes in rd5 (lane DIN +4.792, col -> lane +4.756) and in b7.c2 (rd6 ctx1, within its +1.877 floor). Cost: +204-220 B36 -> 74.9-75.7 %. Risk = BRAM site density: an NL-8 c2 PE goes from 9 (code 5 + patch 4) to 18-19 B36, against ~4 B36 of column next to its ~256 CLB, so the PE spreads out | bin_suite 17/17 exact + 7 faults FAIL (lane_row must still fail); tb_hm; whole-network bench | yes |
| 3 | rq lanes (21.5k [M]) shared pool | one lane pool per engine | the 12-23 study: net -84 LUT. Use per PE at T 3,628 / 3,328 is 0.51-1.00 (`lanes_dh.txt`); ideal pool ~131 vs 175 lanes = -5.5k [E], eaten by an n:1 mux of ~100 b + tags per lane into DSP A | none | ~0 | multi-module | medium | full | no; **NOT worth** |
| 3b | fewer lanes via a deeper eng_bl FIFO (DH_MAX 4 -> 8) | parameter-only | **0**: lanes are rate-bound; 175 at cap 4, 6 and 8 alike (`lanes_dh.txt`) | - | 0 | - | - | - | **NOT worth** |
| 4 | eng_bl own (7,259 [M], rd6 sec. 4 row 4) | in-FIFO, raw delay SRLs, slot sequencer per c2 / sc PE | <= ~2k [E]: most of the 343 LUT/PE in b0.c2 is the NL x NS slot mux into the lanes, which is needed | none | <= +0.5 % | one module | medium (DSP A path) | full suite | no; **NOT worth** |
| 5 | eng_tl (4,369 [M], row 5) | threshold folded into the PE accumulator start | ~96 LUT x 33 c1 PEs = ~3.2k [E], minus the PE preset mux | none | <= +0.8 % | **leaf PE change** (lpe, lpe_acc, eng_tl, exporter) | medium | all lpe benches + binthr proof | no; **NOT worth** |
| 6 | eng_out group FIFO (4,229 [M], row 6) -> block RAM | async-read LUTRAM FIFO (136 b x DG 16-32) -> FWFT block RAM | ~80 LUTRAM/PE (b0.c2 480 = 6 x 80) x 40 c2 / sc PEs = ~3.2k [E]; +2 B36/PE (+80 B36, to ~79-80 % with #2) | none | ~+0.8 % | one module (a new FIFO variant; eng_fifo is shared with the int8 engines) | medium (the `or` stream feeds the next engine's residual) | bin_suite + residual faults + whole-network | borderline; 4th item only if a slot is left |
| 7 | win patch buffers | - | **0 LUT [M]** (rd6 sec. 1 `u_pb`: 0 LUT, 43,122 FF, 4 B36/PE) | none | 0 | - | - | - | **not a FOM lever.** Hygiene only: 4 b2.sc pbuf RAMB36 without OREG |
| 8 | b6 elastic sizing (mean + 1-image buffer) | int8 PEs sized to the mean image | [rd] policy table: +3.9 % at T 4,100; at T 3,628, 106.1 -> 111.6 raw | data-dependent (1,379-4,484 of 10,000 images above T) | as stated | multi-module (image buffers in the top) | medium | elastic whole-network | no; **NOT in window** (data-dependent claim) |
| 9 | head / stem / glue | eng_hm 1,817 [M]; the rdpipe totals carry head 11,000 (m0), glue 6,000 and stem 6,336, all [E] / old-design numbers (23.3k = 6 % of 385.6k) | unknown | - | unknown until routed | - | - | - | measure in the first full-chip route_util_hier; act after 01-01 if large |
| 10 | shared per-stage control | one eng_pg per stage | eng_pg 3,538 [M] total; eng_bcast 21 LUT (+23,438 FF); <= ~2.5k [E] | none | <= +0.7 % | multi-module | **high**: brings back the long shared program bus (the rd4 failure, +0.741) | full | no; **NOT worth** |
| 11 | popcount on DSP / carry, PE micro-cuts | leaf redesign | PE = ~68 % of LUT [rd] (255.4k + 4 x 2,062 of 385.6k): the only large lever left | - | large | leaf + all engines | high | all | no; after the deadline |
| 12 | lane parameters -> URAM | 72-b URAM, 0 used | as #2 | none | as #2 | one module | higher than #2: few URAM columns, so the NL x 81 b buses to the DSPs are long | as #2 | no; #2 dominates |
| 13 | T 4,100 | binary period 3 -> 4 | -83.9k [rd] | **-12.7 %, below P3** | 119.2 / 113.5 | generics; 16 never-benched counts | lower fill | all engines | **excluded by the PI constraint** |

## Not worth it in this window
- Lane pooling / deeper FIFOs (#3, #3b): measured -84 LUT, and the cap gives 0.
- eng_bl / eng_tl / eng_pg cuts (#4, #5, #10): <= ~0.8 % each. They are leaf or bus-pattern risks.
- Patch buffers (#7): 0 LUT.
- Elastic int8 sizing (#8): a data-dependent claim that needs image buffers.
- PE / popcount redesign (#11): a leaf change.
- T 4,100 (#13): violates img/s >= P3.

## Recommended order for 12-31 (max 4)
1. **T 3,328** (generics only: b6.c1 14, b6.c2 30, stem 20 lanes). FOM 106.1 / 101.1 -> 111.3 / 106.0, 42,926 img/s (40,882 with stall, >= P3), LUT +9.1k, B36 65.2 %, DSP 44.6 %.
   Bench the never-benched b6.c1 14 / b6.c2 30 engines on 12-30. Host 1, 06:00.
2. **Lane-parameter RAM -> block RAM** in the DIST engines (b7.c2 already is block RAM): -8.1k [M], FOM +2.2 %, B36 +204-220.
   Host 2, 06:00, on the frozen chip, in parallel with #1, so a failure points to one change.
3. **#1 + #2 combined** after both PASS: ~377.5k LUT, FOM ~113.7 / 108.3, B36 ~75-76 %. Start it before the 18:00 cut-off.
4. Optional, only if a host is idle: eng_out FIFO -> block RAM (#6, ~3.2k [E], +0.8 %). Otherwise use the slot for re-runs and SAIF power.

## Independent check notes (2026-12-29)
- Numbers reproduce at T 3,328 / 3,382; T 3,300 infeasible. The sweep stepped by 2 (odd T not run); among stall-passing plans in [3,302, 3,628], T 3,328 is best.
- At measured costs T 3,328 gives 345.6k LUT, FOM 124.2 / 118.3 (beats 3,400-3,440 and the 3,628 headline), but T 3,302-3,398 was not swept at measured costs, so the measured-cost optimum is not established.
- Text errors: never-benched binary-count statements disagree (14 / 16; checker counts 15, every engine except b4.sc); the LUTRAM formula holds only for LAW <= 5 (b4.sc, LAW 6, is 648 not 376); the BRAM branch adds ED-1 pipeline stages (NL x 81 FF per PE) not in the accounting; "b6.c1 floor at 15 PEs" is unsupported; row 1 interval 3,575 vs 3,576 in the sweep.
