# M1 options study: in-place optimisation candidates of the signed-off accelerator (RTL 41da222, 7 ns), rev 2 (step-0 measurements)

Options only, no RTL / code change. Labels: [M] measured (file cited), [E] estimate with arithmetic, [E-unsupported] estimate whose input has not been measured or modelled yet.
Files: C = results/m0_census.md, F = results/fpga_7ns.md; step-0 data on tau-09 /tmp/ckp908/qc18bacc/opt_m0/ (slane0.txt, slane16.txt, pe_sel.txt, pe_pack.txt, pe_l2sig.txt, pe_sel_timing.rpt, from i7/route.dcp, read-only).
Baseline [M, C/F]: LUT 608,561, FF 316,422, B36 286.5 (13.6 %), DSP 332 (25 %, 988 idle), CLB fill 86.93 %, 3,842 cycles, 142.86 MHz -> 37.2 k FPS, **61.1 FPS/kLUT** [E: 37,184 / 608.56].
ALL percentages below use the used-LUT denominator 608,561 (family LUTs in C add to 624,274, +2.6 %, so shares are slightly high). Gain = L0/L1 x C0/C1 - 1; 1 kLUT = 0.164 %, 1 cycle = 0.026 %, 100 cycles = 15.8 kLUT.
FPGA facts [M]: BRAM 86 % idle; a B36 is 512 x 72, so 128/256-deep memories can double depth for free. Program-only changes (descriptors, thresholds, bias; host-loaded) leave the netlist and route untouched.

## Step-0 result: where the S-store LUTs really are [M, route.dcp, per-cell cones of g_s[0].u_m and g_s[16].u_m]
| lane | LUT cells (report LUT) | memory glue (merge mw + read/forward mux rq + fw/rf compare + mask) | write-data mux (cells named pd*, inputs g_wbc.ha / htp / hs0, g_wbq.fyq / wyq, g_wbk.qstr / qr / qc2; lane 16 also g_wbc.zy / zb) | FF |
|---|---|---|---|---|
| g_s[0] | 1,036 (945) | 281 = 138 + 128 + 7 + 8 (27 %) | 755 LUT + 160 MUXF7 (73 %) | 523 = pd 128, pm 128, wl 128, qf 128, pa 8, 3 ctl |
| g_s[16] | 1,834 (1,614) | 300 = 149 + 128 + 7 + 16 (16 %) | 1,534 LUT + 240 MUXF7 + 16 MUXF8 (84 %) | 523 (same) |
- So ~73-84 % of the per-lane LUTs are NOT the RMW merge: they are the S write-back data network (source select / rotator AND-OR) that the tool filed under u_m because pd_reg is its first register. 5.9 LUT cells per data bit in lanes 0-15, 12 in lanes 16-31 (extra sources: HQD half-word, Z payload zy / zb, qc2 masks). That is why lanes 16-31 cost more. It stays in any native-memory design.
- po / qr are absorbed into the RAMB36 output (DOB_REG=0), mr / mo = 4 B36 per lane [M, ram_cells.txt].
- Chip total of the memory glue [E: 16 x 281 x 0.912 + 16 x 300 x 0.880, packing = report LUT / cells per lane] = 4.1 k + 4.2 k = **8.3 k LUT (1.4 % of used LUT)**; the write-back network = 16 x 755 + 16 x 1,534 = 36.6 k cells ~ **33 k LUT (5.4 %)** [E].

## Ranking (gain per unit risk; risk 1 = program only, 5 = new datapath / timing-tuned generated network)
| # | candidate | RTL / files | dLUT | dFF / B36 / DSP | dcycles | FPS/kLUT gain | risk | gain/risk |
|---|---|---|---|---|---|---|---|---|
| 1 | (e1) schedule, program-only: pass order / sc placement, raslat slack | compile/ (cycles, static_seq, supply) | 0 | 0 | -20..-80 [E-unsupported] | +0.5..+2.1 % (c. +1.3) | 1 | 1.3 |
| 2 | cross-image overlap (next stem / b0 in b6.hm / b6 / b7 array idle) | static_seq.py, qb_seq_rt.sv, qb_top.sv address bit | +0.5 k | B36 +~40 | -150..-350 [E-unsupported]; bound 935 | +4..+9 % (c. +7) | 4.5 | 1.6 |
| 3 | (b) line buffers in BRAM / circular | qb_act2.sv, qb_act2_net.sv (6,039 lines), gen_act2*.py | -30..-45 k [E-unsupported] | B36 +~60 | 0..+15 | +5..+8 % (c. +6.5) | 5 | 1.3 |
| 4 | (c2) acc plane shift by Horner instead of barrel | qb_core.sv qbc_pe_acc_u, sequencer, compile | -15..-25 k [E-unsupported] | 0 | 0..+10 | +2.5..+4 % (c. +3.4) | 4 | 0.85 |
| 5 | (f) block-6 wide lanes 32 -> 64 | qb_core.sv qbcw_lane, pbank_w, chain | +11.5 k | FF +5.4 k; DSP +64 | 0..-300 (bound, below) | -1.9 + (0..+8) % (c. +2) | 3 | 0.67 |
| 6 | (h) S write-back data network (new, 33 k LUT) | qb_top.sv write-back, layout_s.py swizzle | -10..-16 k [E-unsupported] | 0 | 0 | +1.6..+2.7 % | 4.5 | 0.55 |
| 7 | (c1) fold NNw subtraction out of the lanes | qb_core.sv, compile/program.py, qb_lane_f, qbcw_lane | -8 k [E-unsupported] | FF -1 k | 0 | +1.3 % | 2.5 | 0.5 |
| 8 | (e2) 1-cycle pad row (RTL loader part of e) | qb_act2.sv qba2_ctx, supply.py | 0 | 0 | -40 [E] | +1.05 % | 2.5 | 0.42 |
| 9 | (a) S store native byte write enables, Z staged in FFs | qb_mem_fpga.sv, qb_top.sv, export_top.py lat hook | -8.3 k [E from M] | FF -9.7 k net; B36 -64 | 0..+20 | +1.4 % (-0.5 if +20 cyc) | 3 | 0.4 |
| 10 | (d) PE select repack | qb_core.sv | 0 [M] | 0 | 0 | 0 | - | 0 |
| 11 | (f) DSP48 path for block 6 | new datapath | +10..+20 k | DSP +988 | -135 at best | ~0 | 5 | 0 |
| 12 | (g) weight-code memories | - | 0 | B36 only | 0 | 0 | - | 0 |
Rows 2, 3, 4, 6, 7 rest on [E-unsupported] inputs: each needs its measure-first step (last section) before an RTL brief. Row 9 was #1 in rev 1 (-38 k); step 0 cut it to -8.3 k.

## (a) S / skip store: native byte-enable memory (rev 2)
- Saves only the merge + forward glue: 8.3 k LUT [E], FF: wl 128 + qf 128 + pm 128 per lane -> 16 byte-WE regs = -368 x 32 = -11.8 k; Z staging 16 lanes x 128 FF = +2,048; net -9.7 k FF [E]; B36 128 -> 64. Gain +1.4 % (8.3 k / 608.56); with +10 cycles +1.0 %.
- Mask classes [M, qb_top.sv 1356-1520]: full word, 64-b half (HQD), 16-b group i0 (b6.c2) are byte-aligned; Z (bit i0 of every byte, 8 steps k, same address) is not: stage the 8 steps in FFs and write once. The Z last write lands +1 cycle later: needs the export_top.py latency hook and a cycle-model re-run before any claim (model not re-run here). Test: per-byte-mask random bench, GLS 125 images, `cycle_mismatch 0`. Effort ~150 lines. Routability: removes 32 x 128-b merge nets near the BRAM columns; BRAM output starts from a hard block (+~1 ns vs FF) [E].

## (e) the 471 cycles above ideal [M, C s.4]: ctx +102, supply +177, write-back / hm +193 (split by what must change)
- Program-only (risk 1, no re-route): b2 order c1 / c2 before sc, or sc inside the c1 context (+81 of the +102 is b2.c2, +21 b4.c2); raslat / rdslat slack per dependency (D = 6 costs ~32 cycles per stage = 193 / 6 [E]). Recovery -20..-80 [E-unsupported: run cycles.list_schedule with `order` / `ctx` on the signed-off program].
- RTL loader part (risk 2.5, qb_act2 is timing-tuned): pad row = one FDRE clear instead of 4 quarter lines (supply.py: "pad rows cost the same as read rows"): ~3 cycles x ~14 passes = -40 [E]. Re-run supply model + bench.
- Rejected: third context +26 k LUT [E: 52.1 k / 2] for <= -102 cycles (= 16 kLUT-equivalent); 1024-b map port +16 k LUT for ~-90.

## Cross-image overlap
- 2,914 of 3,849 cycles are array items; 935 idle / drain-bound [M, C s.4]; r3c.md records "no tail overlap between images" and costed only a last-commit start (~20 cycles), not an early stem. b6.hm (103, PPU only) and the b6 drains leave the array idle for the next image's stem + b0 (166 + 136 cycles).
- S (256 deep), B1 / B2 (128 deep) sit in 512-word granules: an image-parity address bit is free. Hurdles: go resets qb_seq / qb_prm, stamp table 600 -> 1,200 tiles. Central -250 is [E-unsupported]: first extend list_schedule to two images with renamed buffers (model only).

## (b) line buffers + loaders (52,121 LUT = 8.6 %, 35,598 FF) [C]
- [RTL qb_act2.sv 1073-1100, not measured] 32,768 FFs each behind a LUT6 (write, shift 1 / 2 / 4, 2 selects) ~ 32.8 k LUT [E-unsupported]; pre-mux 16,384 + S1 15.8 k [C] behind. S1 expects fixed slot positions (39 sel patterns), so a circular buffer multiplies S1 terms. Measure first: LUT per lb bit in u_act (same read-only method as step 0); test 7 slots (-1 slot ~ -8 k) in supply.py.

## (c) per-PE arithmetic after the popcount [M, C s.3]: weighted sum / -NNw 697 cells, shift + XOR 296, accumulate 56 per PE
- Popcount trees: 736 cells / 32 trees = 23 cells per 18-input tree [M, C] (not 17).
- NNw fold: binary passes: K per tile folds into the c1 threshold (T'' = T' + K, T' pre-clamped to +-16 k, true acc +-9.2 k) and the fused-lane bias (bias' = bias - sgn K); b6 / stem need a column accumulator + wide-lane corrector. Removed per lane one 10-b operand ~9 cells x 1,024 = -8 k LUT [E-unsupported: cells per operand not measured]. Exact integer identity; compile + RTL; bit-exact bench.
- Horner shift: skips are whole-map (b6_masks) so mostly leading planes; interior gaps cost +1 cycle [E-unsupported]. Measure interior zero planes first.

## (d) PE select [M, route.dcp, PE (r0, c0)]
- Select cone = 576 LUT6 (layer 1) + 576 LUT5 (layer 2) = 1,152 cells, all on 6LUT BELs, 1,152 distinct LUT sites among themselves (no two select cells share a site). All 576 layer-2 cells have distinct input-net sets (pe_l2sig.txt), so none can be packed with each other as LUT6_2: pairing headroom = 0 [M]. (rev 1 assumed i / i+4 pairs: wrong.) Whole PE hierarchy: 2,290 LUT cells on 1,909 LUT sites (381 shared, 478 on 5LUT BELs, ratio 0.834) [M]; select cells sharing a site with popcount cells not resolved (cells filed in u_br).
- Timing: worst path into u_q = 6 LUT levels (LUT3 1, LUT5 3, LUT6 2), 5.029 ns = logic 0.876 (17 %) + route 4.153 (83 %), slack +1.722, source c_q_reg (code broadcast), no hard block [M, pe_sel_timing.rpt]. Route, not logic, dominates: fewer levels would not help this path.

## (f) block 6 (8-bit, bit-plane) re-derived from the signed-off 3,842 schedule [M, C s.4]
- RTL img 0 b6 window 2,068 -> 3,443 = 1,375 cycles (hm + c1 439, sc 280, c2 656); array items there 348 + 46 + 680 = 1,074 [M, model]; non-item cycles = 1,375 - 1,074 = **301** is the hard upper bound of anything a faster drain / wide lanes can remove (hm, drain, stalls). NW 64 gain 0..-300 [E-unsupported: needs the b6 tile timeline of list_schedule with nw = 64]; cost 32 x qbcw_lane = 11,496 / 32 = 359 LUT each = +11.5 k LUT, +5.4 k FF, +64 DSP [C].
- Item cycles themselves (1,074) are bit-op bound (~95 % [E, from the old E6 NL 256 model in cycles.md, not the signed-off program]); only more compute helps. DSP48: 988 x 2 MAC = ~2 k MAC/cycle vs 13.9 k (73.7 k / 5.3) = +14 % at best = -135 cycles with a new weight stream + PPU path: reject.

## (g) other >= 3 % of used LUT [C, used-LUT denominator]
- Param memory + fetch 19,184 + core param banks 11,227 = 30.4 k = 5.0 % (36 k FF): needs a drill-down before a candidate. Distribution copies 24,898 = 4.1 %. Line buffers 8.6 %, fused lanes 51,038 = 8.4 % (+256 DSP). Decoders 8,064 = 1.3 %, act select / pipe 15,793 = 2.6 %. Weight-code memories 0.07 % LUT: nothing to gain. "qbc_br" 112.7 k is PE select logic filed under the wrong module [C s.3].
- New (h): the S write-back network above, 33 k LUT = 5.4 %.

## Measure-first list (read-only on route.dcp / cycle model; no netlist change)
1. cycles.list_schedule on the signed-off program: ctx order, sc placement, 2-image schedule, nw 64, 7 slots, pad = 1 cycle. 2. Cell attribution of qba2_ctx (LUT per lb bit) and of the PE sum / shift cone (cells for the -NNw operand). 3. Split the S write-back cone (pd cells) by source class (g_wbc / g_wbq / g_wbk) and by function (rotator vs select). 4. Interior zero planes per image in b6.
