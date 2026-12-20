# M2 cycle bounds (model only, no RTL / code change): schedule, cross-image overlap, block 6

Labels: [M] model output, [E] estimate. Model runs used local scratch scripts, not in the repo (they import compile/cycles.py, supply.py, static_seq.py and hw/tb/export_top*.py unchanged).
Network: E6_s0 `/workspace/archive/tmp_root/qc18b/exc200/E6_s0/best.pt`, val[:100], RTL model = `list_schedule(ctx=2, sup=Supply(CFG_C), lat=SS.hooks(prog,6) lat, bub)`. Commands: `CUDA_VISIBLE_DEVICES=0 python3 <script>.py` in the scratch dir (base.py, ord0.py, win.py, lat.py, climb.py, heldout.py, overlap.py, b6.py).

## 0. Baseline [M, base.py]
mean **3,844.44** (min 3,719, max 3,935), image 0 = 3,815, same as m0 (3,844.4 / 3,815): E6_s0 is the signed-off network's schedule model (the 63.38 % golden test was not re-run here). One commit order for all 100 images; forced-order run = free run (delta 0). Program size 616 tiles, 286 load-permission entries, fetch lists 156 / 24 / 106, pass lists 10 + 10 (all = signed-off limits, qb_seq.sv header).

## 1. Program-only changes
Fields the RTL reads from host-loaded program memory [R, hw/rtl/qb_seq.sv 82-90, 72, 114-115]: the 80-b descriptor per tile (`dsc_t`: next array tile nxa, rds dep rdk / rdl, ras dep rak / ral, C, i8, first / hm / bc2 / ctx, u, arr, ct, tp, pi), the per-context pass lists (h_sel 4/5), the load-permission table (pos, rasdep, raslat, seq; h_sel 10), the params fetch lists (h_sel 12-14). Fixed in RTL, NOT program: OVH = 12 (parameter), drain 4 / 32 (constants), wide / fused lane count, 2 contexts, the physical write-back latencies (D = 6; the ral / rdl values written to the descriptors only encode them).

| variant | mean cycles | delta | counts vs limit (tiles / LT / fetch f,w,t / pass lists) |
|---|---|---|---|
| baseline | 3,844.44 | 0 | 616 / 286 / 156,24,106 / 10,10 |
| list scheduler window 2..8 passes [M, win.py] | 3,844.44 | 0 (window 1: 3,961.44) | same |
| **static commit order from hill-climb** (climb.py, seed 1, 1,500 s, 11,446 tries, 38 accepted; adjacent-pass tile moves, in-pass order kept) | **3,696.44** | **-148.0 (-3.85 %)** | **616 / 286 / 156,24,106 / 10,10: all = limits, program-only** |
| same order on held-out val[100:200] [M, heldout.py] | 3,841.0 -> 3,693.0 | -148.0 | same |
| raslat -8 (slice-flag margin of hm / b6.c1 producers) | 3,860.65 | +16.2 (worse) | same |
| raslat -1 / -2 / -4 / all 0 (sensitivity) | 3,832.4 / 3,828.4 / 3,829.4 / 3,780.65 | -12 / -16 / -15 / -64 | NOT claimable |
| rdslat -1 (sensitivity) | 3,814.4 | -30 | NOT claimable |

- Order = 84 of 616 tiles moved (first / last tile of every pass shifts by <= 4 positions; first tile still an array tile). Gain by pass [M, attr.py]: b2.c2 -128, b4.c2 -17, b5.c1 -16, b1.c2 -6, b3.c1 / b4.c1 -4, b0.c1 / b0.c2 / b1.c1 -2; costs b2.sc +24, b4.sc +9: i.e. the m1 hypothesis (b2 / b4 c2 before the shortcut) is right, and it recovers the ctx stall of m0 (+81 b2.c2, +21 b4.c2) mostly.
- Checks [M]: hardware commit-engine emulation `static_seq.check` over 200 images: 0 time mismatches, 0 late events; hazard verification (`check=True`) passes. Context allocation by the supply model never needed a 3rd context. Gain is not an optimum: the climb was still accepting moves at the end (acceptance #37 at 3,697, #38 at 3,696 near the end), a longer / multi-start search may add a few cycles.
- raslat / rdslat: the descriptor values are the physical pipeline latencies (export_top.lats: D + 8 etc.); lowering them below the write-back pipe breaks the RAW rule (read at g >= write request + 1) and the bench would fail, so only the +8 slice-flag margin (hm, b6.c1 producers) is slack; removing it alone does not help (+16 worse, greedy anomaly), so raslat slack gives nothing program-only.
- Not verified here [E]: the parameter-fetch prefetch timing (qb_prm checks staging register valid / tag, errors otherwise) and the GLS bench for the new order (`cycle_mismatch 0`); fetch-list set counts are unchanged, which is necessary, not sufficient.

## 2. Cross-image overlap bound [M, overlap.py]
Model: 3 consecutive images in one list schedule (copy c = image i + c, its own stats and b6 masks), buffers renamed per copy, IMG shared (never written in an image, no hazards), HQ / Z shared (the next image reaches b6 only after the previous b6 is done). Interval = end(copy 2) - end(copy 1). Reference "shared" = same 3-copy model with no buffer duplication (everything serial except free IMG prefetch): 3,814.44 (30 cycles below 3,844: no OVH tail / go gap in a continuous model; deltas below are vs this reference, then applied to 3,844).

| contexts | duplicated buffers | window | interval | delta vs shared |
|---|---|---|---|---|
| 2 (as built) | none (shared) | 4 | 3,814.44 | 0 (reference) |
| 2 | S only (parity bit) | 12 | 3,778.44 | **-36.0** |
| 2 | B1 / B2 only | 12 | 3,814.44 | 0 |
| 2 | S + B1 + B2 | 4 / 12 | 3,778.44 / 3,778.44 | -36.0 |
| 3 | none | 12 | 3,649.44 | -165 (a 3rd context also removes the ctx stalls of 1., not overlap) |
| 3 | S + B1 + B2 | 12 | 3,584.44 | -230 total, -65 from overlap |
| 4 | S + B1 + B2 | 16 | 3,609.44 | -205 (greedy, no better than 3) |

- Bound with the hardware as built (2 contexts): **-36 cycles (-0.9 %)**, 3,844 -> ~3,808 [E]. Reason: next image's stem needs a line-buffer context, and b6.c1 / b6.sc / b6.c2 / b7 passes keep both contexts busy until the last pass; the 935 idle cycles of m0 are mostly shadow / wide-lane drain stalls inside b6 (array held), not free array time. m1's -150..-350 central estimate is not supported.
- Hardware state to duplicate (2 contexts case): S parity address bit: S is 256 of 512 words / lane in 128 B36 (m0 §2), so 0 extra B36; B1 / B2 not needed (0 gain); IMG parity 128 of 512 words: 0 B36 (host loading already hidden, img_free +279). Sequencer: no `go` reset between images (cyclic program), per-tile valid bits cleared per image and image parity in the descriptor (80-b word has 6 spare bits [79:74]); tile count stays 616 for a cyclic list, stamp / now counters wrap handling [E, ~+0.5 k LUT as m1]. 3rd context (for -165 / -230): qba2_ctx 52,121 LUT / 2 = +26 k LUT, +17.8 k FF (m0 §1) [E].
- Combination with the order of 1. is not additive-proven (overlap runs use the greedy order): [E] <= -148 - 36.

## 3. Block 6 array-bound [M, b6.py] (cycles attributed to b6.hm + c1 + sc + c2; array items 1,069.4)
| variant | image mean | b6 hm / c1 / sc / c2 | b6 sum | delta image |
|---|---|---|---|---|
| as built, NW 32 | 3,844.44 | 103.0 / 371.2 / 94.8 / 894.4 | 1,463.4 | 0 |
| NW 64 (option f) | 3,700.50 | 103.0 / 355.2 / 88.9 / 772.4 | 1,319.5 | -144 |
| NW 128 | 3,630.02 | 103.0 / 347.2 / 75.3 / 723.5 | 1,249.0 | -214 |
| drain 1 cycle (NW 1024), write-back lat kept | 3,624.76 | 103.0 / 345.0 / 89.6 / 706.2 | 1,243.8 | -220 |
| + wide write-back lat 0 and no hm bubble | 3,586.76 | 80.0 / 345.0 / 89.6 / 691.2 | 1,205.8 | -258 |
- Hard bound for (f): **-220 cycles (-5.7 %) with zero drain; -258 with zero write-back latency (not realisable)**; NW 64 gets -144 (65 % of the zero-drain bound; 11.5 k LUT +5.4 k FF +64 DSP per m1 -> net FPS/kLUT ~ -1.9 % + 3.75 % = +1.8 % [E]). Residual b6 = 1,206-1,244 vs 1,069 array items: hm wait for b5 results (80-103) + supply + slice flags. The bound is below m1's 300 (non-item cycles of one image).
