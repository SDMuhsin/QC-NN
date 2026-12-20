# M3 line buffers -> BRAM: FPGA-native microarchitecture for qb_act2 (design study, no RTL change), base RTL 41da222 / 7 ns, rev 3

Labels: [M] measured (read-only Vivado 2024.2 on the routed `i7/route.dcp`, tau-09 `/tmp/ckp908/qc18bacc/opt_m0/`: `m2b_lbtim.txt`, `m3s0_*`; or cycle-model runs on val[:100]), [R] read from RTL / generator tables, [E] estimate. LUT = packed (cells x 0.968). Scratch `.../scratchpad/m3/` (`cyc.py`, `coll.py`, `fan.py`, `m3s0_*.tcl`, `m3s0_an.py`). Part xcvu23p-vsva1365-**2**-e, 1 SLR.

## 0. Problem [M, R]
- lb (qba2_lb, 2 ctx x 16,384 FF) -> pre-mux (10,240 cells) -> S1 `qba2_s1r` (128 regs, 1,470 terms) -> s1r -> S2 -> act. Target: load / shift / write 38,606 cells + pre-mux 10,240 + 32,768 FF.
- S1 reads 320 distinct 32-b words (slots 0..4 x 64 slices) = 10,240 b / cycle; slots 5..7 never. Rejected: one BRAM lane per S1 reg (19.2 copies per stored bit).

## 1. Layout A5: 5 slot copies, 64-b words, one write grant per cycle
- Copy k = full image of 2 ctx x 8 rows x 2,048 b, read as relative slot k (output = today's `lbm` slot k; S1/S2 and the 39 selects unchanged); read address {ctx, (vb + k) mod 8}. Shift = address add, ctx select = address bit. **Depth use ~3 %**: 16 of 512 words, 164 kb of 5.3 Mb; BRAM is used for its ports, not its capacity.
- Alignment: 512 mod 72 = 8, a quarter would straddle 72-b words. Use 512 x 64 data (SDP, 8 parity bits unused): a copy = 32 B36, a 512-b quarter = exactly 8 B36, an sdq row = 32. 5 copies = **160 B36**.
- Write collision [R qb_act2.sv:144-158]: `gm` (map port, rdq quarter) and `gs` (S port, sdq row) are granted independently, so ctx0 on the map port and ctx1 on the S port can both write in one cycle; an SDP B36 has one write port. Rejected: per-context copies (320 B36, pre-mux comes back: LUT saving 48.8 k -> 38.6 k; see section 5); TDP (36-b ports, none left for the read).
  **Chosen: one write grant per cycle** (`gs` held off while `gm`, older tile first), one 2,048-b write word, per-quarter write enables, ~20 LUT. **Evidence is model-only** [M]: the replay of the baseline schedule (100 images, 136,800 map + 62,248 S port-load cycles) has 0 cycles with both ports loading, and aliasing the two ports in the model gives 3,844.44 (delta 0.00). So the guard never fires in the model; whether it can fire in the RTL (e.g. cycles outside the model: pads, clears, rows of the 3rd tile) is untested: it needs a **directed RTL test** (both ports request in one cycle from different contexts; expect the older tile first and no lost write).
- Clear / pad rows are written zero rows (model: a pad line costs one lb write, `supply.py` 12-14); hold = no write enable. No read-during-write (row read after LAT, slot rewritten after its last item); READ_FIRST kept.

## 2. Timing: measured BRAM clock-to-out, read pipeline (finding 5)
- [M] m2b_lbtim, 200 worst lb -> s1 paths: worst slack 0.765 ns, DP 5.775 = logic 0.298 + net 5.477 (94.8 % route), 2 LUT levels, no hard block; median slack 2.8; lb FFs and S1 regs spread over tile X 1..70 (die-wide fan-in).
- [M] BRAM clock-pin -> output arc (`report_timing -from RAMB36E2/CLKARDCLK|CLKBWRCLK`, -2 grade, max delay) on existing RAMB36E2 `g_img[*].u_m/g_b.mem_reg_*` (all 286 RAMB36E2 in this design have DOA_REG = DOB_REG = 0): **Tco 0.873 .. 0.963 ns without output register** (CLKARDCLK -> DOUTADOUT 0.913 / 0.873, CLKBWRCLK -> DOUTBDOUT 0.963). No cell has DOB_REG = 1, so the registered arc was read from the same cell with DOA_REG / DOB_REG set to 1 in the loaded session only (nothing saved, design unchanged): **Tco 0.213 .. 0.226 ns with the output register**. (My earlier 1.3 / 0.4 ns figures were wrong.)
- Consequence [E]: DOB_REG = 1 costs ~0.1 ns more than an FF (FF Tcko ~0.1): lb -> S1 slack 0.765 -> ~0.65 at equal route. DOB_REG = 0 costs ~0.8 ns more: ~ -0.05 ns at equal route, fails or is marginal. Both assume the BRAM -> S1 route equals today's FF -> S1 route (5.5 ns); BRAM outputs sit in BRAM columns (section 5), so the route may be longer: DOB_REG = 1 plus an optional fanout FF.
- Pipeline (per copy): address FF (x 4 replicas) -> RAMB36 (2 edges with DOB_REG) -> [fanout FF, 1 per output bit, 10,240 FF] -> S1 AND-OR -> s1r. Write: rdq / sdq -> ws mux -> write-word FF -> 5 copies. The 2 BRAM edges replace the 2 LBD delay stages, so with no fanout FF D is unchanged (6) and LAT is +1 (write-word FF); each fanout FF is D + 1. S-a = no fanout FF (D 6), S-b = one (D 7, central), S-c = two (D 8, margin).

## 3. Cycles [M] (finding 6)
`cyc.py`: `list_schedule(ctx 2, Supply(CFG_C), lat = hooks(prog, D))`, `supply.LAT / TAIL` set at run time, network E6_s0, val[:100]; baseline reproduces **3,844.44** (min 3,719, max 3,935).
| run (LAT / TAIL / D) | mean | delta |
|---|---|---|
| baseline 3 / 4 / 6 | 3,844.44 | 0 |
| two ports aliased (single write grant) | 3,844.44 | 0.00 |
| LAT 4 only | 3,856.44 | +12 |
| TAIL 5 only | 3,849.44 | +5 |
| D 8 only | 3,908.44 | +64 (32 per D) |
| **S-a** 4 / 4 / 6 | 3,856.44 | **+12 (+0.31 %)** |
| **S-b** 4 / 4 / 7 (4 / 5 / 7) | 3,892.44 (3,895.44) | **+48 (+1.25 %)** (+51) |
| S-c 4 / 4 / 8 | 3,928.44 | +84 (+2.18 %) |
| conservative 5 / 5 / 9 | 3,970.44 | +126 (+3.28 %) |
Cost per +1 D: +32 at LAT 3 (D 6 -> 8 = +64), +36 at LAT 4 (S-a -> S-b +36, S-b -> S-c +36). LAT and D are slightly super-additive: LAT 4 (+12) + D 8 (+64) = +76, measured together +84 (+8 interaction). Gate <= +60: S-a, S-b pass, S-c not. Free list schedule; the -148 static order of m2 is a separate lever, not combined.

## 4. Fan-out (finding 4) [R, M]
`fan.py` on `gen_act2_s2m.build()`: 1,470 terms over 320 words; each BRAM output bit feeds one S1 term per register reading its word: **mean 4.59, median 5, p90 8, max 11** (slot 0: 7.5, slot 4: 1.0). m2 reconciliation: 46,368 / 32,768 = 1.41 per stored FF and 46,368 / 16,384 = 2.83 per ctx-merged position count all 8 slots; only 5 of 8 slots are read, so per read word 4.59 (x 8/5 of 2.83 = 4.53). The 4.53 differs from 4.59 only because the netlist has 1,449 terms (46,368 / 32) and the generator tables 1,470 (47,040 / 10,240); the generator figure 4.59 is used here. The old "~19 per bit" (copies per slice of the rejected layout) is withdrawn. The fanout FF drives mean 4.6 / max 11 LUT inputs; write data fans out to 5 copies.

## 5. Placement [M] (finding 7, step 0)
Tile grid of the routed design (slices and BRAM tiles share X / Y; a B36 spans 5 rows). 2,112 RAMB36 sites = 16 columns x 132; used 287 (286 RAMB36E2 + 1 RAMB18E2).
| col | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| tile X | 2 | 23 | 26 | 32 | 40 | 47 | 50 | 56 | 64 | 71 | 74 | 80 | 88 | 95 | 102 | 106 |
| used / 132 | 16 | 24 | 20 | 29 | 40 | 31 | 35 | 19 | 15 | 16 | 13 | 4 | 8 | 8 | 3 | 6 |
Site Y 0..131 (tile Y 0..655) in every column. Free sites per column = 132 - used (92..129).
- Line-buffer FFs (10,234 occupied slices): tile X min / p5 / p50 / p95 / max 1 / 5 / 33 / 66 / 70, tile Y 469 / 482 / 563 / 614 / 623. S1 regs (3,087 slices): X 5 / 9 / 35 / 57 / 67, Y 230 / 420 / 520 / 580 / 598. Box LB+S1 (13,321 slices, percentiles per occupied slice): X 1..70 (p5-p95 6..65), Y 230..623 (p5-p95 475..612 = 28 B36 rows; the wider S1 p5 .. LB p95 span 420..614 = site rows 84..123 = 40 rows, 640 sites over 16 columns).
- Free RAMB36 sites [M]: **LB+S1 p5-p95 box: 224 sites, 180 free** (8 columns, cols 1..8); LB+S1 min-max box: 711 sites, 584 free; LB p5-p95 box 167 free; S1 p5-p95 box 130 free. Clock regions (60 tile rows): rows 7..10 (p5-p95), X p5-p95: **277 free** of 384; +-1 CR rows: 358 of 480; +-2: 454 of 576 (all X: 614 / 787 / 979).
- 160 B36 = 89 % of the free sites of the p5-p95 box (45 % of the CR 7..10 window): each copy needs 32 B36 = ~1.2 columns of the 28-row band, 5 copies ~6 columns of the 8: placeable without die-wide wires only if the placer packs them nearly column-wise; per-context copies (320) do not fit the tight box (180) at all. The earlier "~260 free band sites" was an estimate from percentiles and is replaced by these counts.

## 6. Net resources [E]
| item | LUT cells | FF | B36 |
|---|---|---|---|
| removed load / shift / write mux + ctx pre-mux | -48,846 | -32,768 | |
| removed ctx control copies | -300 | -960 | |
| removed LBD = 2 delay line (exists in 41da222, qb_act2.sv:118-124: 2 x (512 + 2,048)) | | -5,120 | |
| added ws mux (2,048 LUT3), 5 address gens, enables, single-grant gate | +3,048 | | |
| added write-word FF (2,048 x 2 replicas) + address / WE FF | | +4,096 + 300 | |
| added BRAM 5 x 32 | | | +160 |
| added fanout FF: S-a 0 / S-b 10,240 / S-c 20,480 | | 0 / +10,240 / +20,480 | |
| **net** (S-b) | **-46,098 = -44.6 k packed** | **-24.2 k** (S-a -34.4 k, S-c -14.0 k) | **+160 (13.6 -> 21.1 % of 2,112)** |
LUT 608,561 -> ~564 k (-7.3 %), CLB fill 86.9 -> ~80.6 %. S1 AND-OR (24.9 k), S2, ctx control unchanged. FPS/kLUT (3,844.44 cycles, 608.56 kLUT = 1): S-a x1.0758 (**+7.6 %**), S-b x1.0659 (**+6.6 %**; TAIL 5: +6.5 %), S-c x1.0561 (+5.6 %), conservative x1.0450 (+4.5 %).

## 7. Risk 3.5 / 5; decision
Risks: BRAM -> S1 route (94.8 % route today); the single-grant guard has only model evidence; 89 % of the free tight-band sites.
Plan: (1) [model, no RTL] extend `gen_act2_s2m.check` to 5 copies x (ctx, row mod 8) vs `qba2_lb` lbm, all cfg / lines; (2) opt-in `QB_ACT_BRAM` RTL, mutant bench + directed two-port test, GLS `cycle_mismatch 0`; (3) over-provision (S-c) at 7 ns, then drop the fanout FFs.
**Pre-committed rule: GO to RTL only if >= 200 free band sites AND the model passes (<= +60 cycles).** Model: S-a +12, S-b +48 pass (step 1 equivalence check still to run). Sites: LB+S1 p5-p95 box **180 < 200 -> rule NOT met** (min-max box 584 and CR rows 7..10 277 meet it, but they are not the tight band). Decision: **NO-GO to RTL under the rule as measured**; the saving (-44.6 k LUT, +6.6 % FPS/kLUT at S-b) stays on the shelf until the PI widens the band definition or a smaller layout (e.g. A3, 3 copies = 96 B36) is costed.
