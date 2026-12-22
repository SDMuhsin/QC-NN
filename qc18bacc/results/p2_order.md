# P2: longer / wider static-order search (program only, RTL = 41da222 unchanged)

Order file `results/p2_order.txt` (E6_s0, lat-d 6, prog/order.txt format). Start: `results/p1_order.txt`.

## Model cycles / image (E6_s0, D = 6, supply C, 2 contexts)

| order | fit val[:100] | held-out val[100:200] | FPS @ 142.857 MHz (fit) |
|---|---|---|---|
| signed-off | 3,844.44 | 3,841.00 | 37,160 |
| P1 | 3,675.44 | 3,672.00 | 38,868 |
| **P2** | **3,645.44** | **3,642.00** | **39,188** |

P2 - P1 = -30.0 cycles (-0.82 %) on fit and held-out (the gain is again a data-independent shift, as for P1; bench = model + 3).
The search saw val[:100] only (candidates scored on val[:12], each new best confirmed on val[:100]); val[100:200] never.

## Method (`compile/order_opt.py`, tested)
Moves: a block of 1..`--maxblock` consecutive tiles jumps <= 14 positions, never across a tile of a pass it contains.
Acceptance: first improvement (P1) or simulated annealing (`--temp`, cycles / image, linear to 0). `--screen N` scores on
val[:N] (0.5 s instead of 2.4 s / candidate); every new screen best must lower the val[:100] mean (> 0.004) and pass the
gates before it becomes the result. P1 hill climbs from the P1 order (3 seeds, 20 min): stuck at 3,669.44 (-6). Annealing
(T = 1-3, block 2-3) found the gains; a gated 50 min round (12 seeds from P1, 198,818 candidates in the best seed, 16
accepted) gave 3,645.44 (seed config T 1, block 4); other seeds 3,651 / 3,654 / 3,655 / ... / 3,675.

## Levers
| lever | result |
|---|---|
| order search, block moves + annealing + screen | -30.0 (adopted) |
| order search, hill climb only, 3 seeds x 20 min from P1 | -6.0, then stuck |
| ctx assignment (qb_act context of a pass; model = earlier-free context) | flipping the choice of each of the 10 passes with a free choice: 0.0 (pass 0, 16, 17, 19, 20) or +16 .. +25 (8, 9, 11, 13, 14): greedy is optimal, not adopted |
| fetch-list order / sc placement / raslat | not independent levers: fetch lists, load-permission entries (raslat) and tile -> sc placement are derived from the commit order (tables.py); no free parameter left |

## A bug the model did not have: params fetch (new gate `compile/prm_fetch.py`)
A 3,637.44-cycle annealed order passed every P1 gate (hazards, capacities, engine emulation 0 mismatches) but the chip bench
printed `QB_CHIP_TB images 1 ... err 1 ... FAIL` (logits exact, cycle_mismatch 0). Bisecting prefixes of the order on the bench
(order = new[:K] + P1 order of the rest, 15 benches) located it at K = 358 (K = 356 passes): b2.sc tiles (one 4-row fused
parameter set per 4 cycles) interleaved with b2.c1 tiles (one 1-row T2 set per 2 cycles) starve the single qb_prm bank port
(one row / cycle, priority T2 > fused > wide): a set is not valid at its first use, qb_prm sets err (a debug build of the
bench monitored `err_i`: `prm_err` only, first at cycle 881). The model has no bank port. `prm_fetch.check` emulates the port
cycle by cycle on the model's use times (fused / wide set used at ds + 1, T2 set at ce - 2, offsets calibrated on that err
cycle), and classifies every benched order correctly (the 15 passing ones: 0 violations; k358, k360, k480, the annealed order: > 0).
Used in climb (calibrated offsets, val[:12] screen + 20 fit images) and in `order_opt.gate` (all 9 neighbouring offset pairs,
every image of the exporter / CLI run). `results/p2_prm_fail.txt` = the k358 order, kept as the test fixture. Unmodelled,
so not gated: anything else that only the bench would show; the offsets rest on one err cycle, hence the margin pairs.

## Gates of `results/p2_order.txt`
permutation, per-pass order, all RAW / WAR / WAW predecessors earlier, list_schedule(check=True) on 200 images, capacities
616 / 286 / 156,24,106 / 10,10 (= LIMIT), engine emulation `static_seq.check` 0 mismatches, 0 late events, prm_fetch clean at all 9 offsets.

## Bench (Verilator, signed-off FPGA defines of `run.sh rtlsim`, LAT_D = 6; `hw/tb/run_chip_bench.sh` restored from 3f658be, run with explicit LAT_D)
Control, P1 order, d6 (val 60 0 61): rtl_end 3681 / 3649 / 3649 = model 3678 / 3646 / 3646 + 3:
```
QB_CHIP_TB images 3 done 3 err 0 img_read_err 0 timeout 0 extra_logits 0 head_err 0 distinct 3 PASS
```
P2, d6 (val 60 0 61), `ORDER=results/p2_order.txt LAT_D=6 run_chip_bench.sh CK OUT 60 0 61`:
```
QB_CHIP img 0 img60 go 0 img_free +285 end +3652 (rtl_end 3651 model 3648 delta 3) interval 3652 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
QB_CHIP img 1 img0 go 3652 img_free +285 end +3620 (rtl_end 3619 model 3616 delta 3) interval 3620 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
QB_CHIP img 2 img61 go 7272 img_free +285 end +3620 (rtl_end 3619 model 3616 delta 3) interval - logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
QB_CHIP_TB images 3 done 3 err 0 img_read_err 0 timeout 0 extra_logits 0 head_err 0 distinct 3 PASS
run_chip_bench: 1 batch(es) PASS
```
P2, d6w (18 images 3 7 11 19 23 29 31 37 41 47 53 59 67 71 79 83 89 97, 3 batches of 6):
```
QB_CHIP_TB images 6 done 6 err 0 img_read_err 0 timeout 0 extra_logits 0 head_err 0 distinct 6 PASS   (x3)
run_chip_bench: 3 batch(es) PASS
```
All 18: logits 100/100, err 0, cycle_mismatch 0, rtl_end = model + 3 (e.g. 3675 / 3672, 3635 / 3632, 3691 / 3688, ... 3611 / 3608).
`compile.test_compile` (E6_s0 + E6_s1, n 500, `--order-cache`): ALL PASS (order_opt test now also: block moves, screened
annealing, params-fetch fixture refused). Not run: routed-netlist GLS of the new order (as P1's section); program memory contents only.

## Open
Annealing was still improving at the end of the 50 min round (cooling-limited); a longer gated round (the 7,000 s ungated
round reached 3,629 before its orders were found infeasible) may add ~10-20 more cycles. Change list: order_opt.py (move, Fit, climb
with annealing / screen, gate with tim), prm_fetch.py (new), export_top2.py (gate call), test_compile.py, run_chip_bench.sh (restored).

Checker note (12-22): p2_prm_fail.txt is refused by the exporter gate before RTL runs; with the gate bypassed the bench FAILs (batch line err 1, per-image lines err 0). The exporter gate and the bench cover val[:100] / 21 images; images >= 100 are covered by the GLS run only.
