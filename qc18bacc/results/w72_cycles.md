# W72 wide-PE array (KB 72, 8 x 8 PEs): cycles / image after order search (model only, no RTL)

Labels: [M] model run (command given), [E] arithmetic / estimate, [assumption] RTL choice not made yet. Checkpoint E6_s0: `CK`
= /workspace/archive/tmp_root/qc18b/exc200/E6_s0/best.pt, golden p2, supply config C, 2 contexts, D = 6, NL 256 / NW 32, fit val[:100], held-out val[100:200]
(never seen by the search). `O` = `CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.order_opt CK --cache DIR --lat-d 6`.

## 1. Answer
| | val[:100] | val[100:200] | command |
|---|---|---|---|
| base array, P3 order (reference) | 3,630.44 | 3,627.00 | `O --start qc18bacc/results/p3_order.txt` [M] |
| W72, static order of the free list schedule | 4,024.13 | 4,022.86 | `O --array w72` [M] |
| **W72, P3 order mapped (before search)** | **3,771.68** | 3,770.48 | `O --array w72 --start scale:qc18bacc/results/p3_order.txt` [M] (not fetch-gate clean: 1 violation) |
| **W72, after search (`results/w72_order.txt`)** | **3,646.68** | **3,645.48** | `O --array w72 --start qc18bacc/results/w72_order.txt --per-pass` [M], all gates PASS on 200 images |
W72 after search = P3 + 16.2 cycles (+0.45 %), search -125.0 (-3.3 %) from the mapped start. **Gate (<= 3,781): MET, margin 134 cycles**, under the
assumptions of section 3 (two of them are each large enough to break it alone). FOM [E, LUT -41.3 k from a2_arch]: 142.857 MHz / 3,646.68 / 567.3 kLUT = 69.1 vs 64.66: +6.8 %.
Not converged: 12 seeds from the round-1 best ran 1,800 s, 15 accepts in the best seed, accepts still arriving at the end.

## 2. What the model now covers (opt-in `program.use_array("w72")` / `--array w72`; default "base" byte-identical)
| item | W72 modelling | label |
|---|---|---|
| tile shape | ROWS 8, KB 72 (CH 64 = 9 taps x 8 groups), NCH 64, 1,232 tiles (base 600); tiles_px x2, chunk items of a 3x3 pass /2, 1x1 pass 1 item per tile | [M] dataflow logits == golden on val[:200] |
| array occupancy | executed array items 3,154.2 / image (base 2,909.4: stem +128, 1x1 passes +90, block-6 chunk rounding +27); items / cycles 0.865 (base 0.801); executed-MAC utilisation 0.4459 (base 0.4478) | [M] `O ...` last line |
| stem | **4 packed groups, 2 items per tile, no extra LUT** (36 of 72 bytes used): 128 tiles x 2 = 256 array cycles (base 128) = +92 cycles attributed | [M] |
| drain | TILE_OUT = 512 outputs: fused 2 cycles (NL 256), hm 16 (NW 32), per-PE c1 comparators 0; static_seq emulation uses the same | [M] |
| write-back | c1 b2 lines per tile: 1 (as built 2; 4-wide maps 2 vs 4): lat = D + 5 + lines | [assumption: one 512-b line per cycle, same engine] |
| activation supply | binary maps: line loads unchanged (512 b / cycle, rows of 2048 b, pad rows loaded), more tiles share a window; block 6: per tile the whole (plane, 64-ch chunk) slice from S: c1 4,096 b, c2 1,024 b, sc 2,048 b (tile copy) | [M] supply.py |
| S read port (block 6) | **4,096 b / cycle** (a dedicated map bank, ~57 B36 [E: 4,096 / 72]) so one slice = one word | [assumption] |
| line buffer | 32 kb = 8 words of 4,096 b in flight (as built 16 kb = 8 words) | [assumption] |
| params / code fetch | bank port 2 rows / cycle (width x2), T2 staging registers 2 (as built 1), sequencer tables x2 (tiles 1,232, lt 572, f 312, w 48, t 212); weight / code banks 2x wide (4,608 b / cycle) and 64 broadcast sinks: no cycle effect | [assumption] |
| pipeline | no extra PE stage (KB 72 PE: 11 LUT levels, 2.97 ns [M a2]) | [assumption] |
Code: `program.Array / ARRAYS / use_array / wb_lines`, `cycles.TILE_OUT`, `supply.slice_bits` + per-tile block-6 masks, `tables.limits`, `prm_fetch` (port, nb_t),
`static_seq.dr`, `dataflow` stem packing for CH 64, `order_opt` (`--array`, `scale:FILE`, `--per-pass`, start-not-clean handling), `export_top.make_lat`.

## 3. Assumptions with the largest cycle impact (same order `w72_order.txt`, `O --array SPEC --start qc18bacc/results/w72_order.txt`)
| variant (SPEC) | val[:100] | delta | gate 3,781 |
|---|---|---|---|
| model as above (`w72`) | 3,646.68 | 0 | met |
| S port stays 2,048 b, whole slices (`w72:s_port=2048`) | 3,936.45 | **+289.8** | **fails** |
| line buffer 16 kb = 4 words (`w72:lb_bits=16384`) | 3,746.15 | +99.5 | met (35 left) |
| one more pipeline stage, D = 7 (`--lat-d 7`) | 3,649.68 | +3.0 | met |
| 8-group stem, 1 item (`w72:stem_items=1`, needs +16.6 k LUT [E a2]) | 3,593.68 | -53.0 | met |
| bank port 1 row / cycle (`w72:prm_port=1`) or T2 staging 1 (`w72:nb_t=1`) | n/a | the searched order violates the fetch gate (`set not valid at its first use`); needs a re-search or stalls | unknown |
Not covered (no cycle effect assumed): line-buffer array-side read width (3,264 b / item vs 3,168 b), weight / code bank width, PE adder-tree retiming.
The sequencer fetch-list table is at its x2 limit (f 312 / 312): a larger table could allow better orders.

## 4. Where W72 loses / gains (val[:100] attributed cycles, base P3 -> W72 final) [M `--per-pass`]
stem 180 -> 272, b0.c2 157 -> 174, b1.c2 185 -> 193, b2.sc 107 -> 123, b4.sc 40 -> 48, b5.c2 128 -> 142, b6.c1 424 -> 412, b6.sc 174 -> 172, b6.c2 763 -> 765, b6.hm 103 -> 0.
Losses = the 4-group stem (+92) and the 1x1 shortcut passes (twice the tiles for one item each); gains = finer tiles overlap drains and hazards (b6, b2.c2, b4.c1).

## 5. Search and checks
Round 1: 14 anneal seeds (T 0.5-2.0, block 2-6, screen 12, 6,600 s) from the mapped P3 order; the mapped start fails the fetch gate at one margin offset, so 11 seeds
never confirmed a clean state and wrote nothing (a 5-minute repair experiment also failed and was removed again); 3 seeds produced orders (3,691.68 / 3,747.68 / 3,769.68).
Round 2: 12 seeds (T 0.3-0.9, block 2-6, 1,800 s) from the round-1 best: 3,646.68 (seed 106, T 0.4, block 6) .. 3,691.68. The held-out set moves with the fit set (-125.0 both), gates on all 200 images: permutation, pass order, hazards, capacities, prm_fetch at 9 offsets, `list_schedule(check=True)`.
Unchanged: base P1 / P2 / P3 = 3,675.44 / 3,645.44 / 3,630.44 (held-out 3,672.00 / 3,642.00 / 3,627.00) [M `O --start qc18bacc/results/pN_order.txt`, `array base`].
Tests: `CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.test_compile CK_s0 CK_s1 --order-cache DIR`: ALL PASS (new: toy-pass hand computation base 30 / W72 29 cycles, W72 program on E6_s0).
Open before RTL: the S 4,096-b bank and the 32 kb line buffer are the two choices the gate depends on; the 16 kb / 2,048-b variants above are what the model says if they are not built.


Checker note (PI): W72 numbers reproduce (3,646.68 / 3,645.48 after search, 3,771.68 mapped start; P1/P2/P3 defaults reproduce), but the model code is NOT merged: it changes the default search path (fetch check on all 9 margin offsets), the s_port sensitivity is not isolated (line-buffer word count follows s_port), the result also needs a 2-row parameter port and 2 T2 staging registers, block-6 maps are not modelled for W72, and the W72 test does not assert dataflow logits. Resource cost not in the -41k LUT estimate: a 4,096-b S port (~57 BRAM36 wide) plus a 4,096-b-wide line buffer, i.e. new wide BRAM structures of the kind whose wire demand failed the L1 / L1R routes. Decision: W72 not attempted (3-4 coupled RTL changes, against one component per step; route odds about 20 % before these additions; cycle gain +0.45 % worse than P3). Model code stays on branch worktree-agent-ab884df925e1c9e22.
