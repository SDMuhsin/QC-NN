# P3: headroom of program-order work, longer SA (program only, RTL = 41da222 unchanged)

E6_s0, D = 6, supply C, 2 contexts, model cycles / image. New: `compile/bound.py`, `cycles.durations` (extracted from
`list_schedule`, behaviour unchanged), `bound` test in `test_compile --order-cache`, `results/p3_order.txt`.

## (a) Lower bound over every legal commit order
| | val[:100] | val[100:200] |
|---|---|---|
| executed array items | 2,909.44 | 2,906.00 |
| **lower bound, any order** | **3,070.12** | 3,067.56 |
| P2 / P3 order | 3,645.44 / 3,630.44 | 3,642.00 / 3,627.00 |
| gap P3 - bound | 560.3 cycles = **15.4 %** | |

**The gap is far above 1 %: the bound does NOT show that order work is exhausted** (it is only a floor; true optimum in [3,070, 3,630]).
Method (`bound.py`; each item is a constraint the model enforces for every order, in weaker form). Per image, nodes st / ce / ds / de
per tile; edges = every RAW / WAR / WAW hazard pair (+ D = 6 write-back latency on write-done), tiles of a pass issue in order,
ce >= st + items, ds >= ce, de = ds + drain, cold-window map-port load of a binary tile (ce >= data-ready + new row cycles + LAT +
items). Resources on hazard ancestors (always committed earlier) / descendants: one array (a tile starts after all ancestors'
items, all descendants' items follow its ce), shadow (a capture follows every earlier drain), PPU lane unit (a drain follows
earlier drains of its unit). Longest paths from the start (heads) and to the end (tails) = critical-path bound; Carlier
head-tail bounds on array / shadow / lanes / map port; + final pass overhead 12. Check (`bound.check`, baseline / P2 / P3
orders, 200 images, every tile): bound <= model and relaxed st / ce / ds / de <= model times (this caught an invalid draft:
row loads need data-ready, not array-ready). Dropped: order, 2 contexts, row-buffer slots, S port, hm bubbles, pass overhead
at boundaries, supply stretch beyond the cold window, qb_prm port. Plain items + path gave 2,925; ancestor-work and drain
terms lifted it to 3,070.
Where P2 loses (val[:100] mean): items 2,909 + supply stretch 72 + array idle between tiles 648 (b6.sc 210, b6.c1 103, b2.sc 88,
b1.c2 68, b7.c1 59, stem 36, b4.sc 33, b7.c2 27, b0.c2 24) + tail 16. The idle is pass-boundary lag (drain + write-back D + row
latency, 20-30 cycles per c1 -> c2 -> c1 hand-over, + OVH 12); the bound cannot separate the structural part from what a
better order could still hide. (m0's 3,378 ideal list schedule is a heuristic of a more relaxed model, not a bound.)

## (b) Longer SA from p2_order.txt (all gates incl. prm_fetch)
15 seeds in parallel, 6,600 s each, `--screen 12`, T 0.5-2, block 2-6, 250-590 k candidates per seed (5 more seeds hit a start-up
GPU OOM, not run). Best 3,630.44 (seed 13, T 1.2, block 4, 9 accepted); others 3,634 .. 3,645 (one no gain). Accepts continued
late: cooling-limited, not converged.

| order | fit val[:100] | held-out val[100:200] | FPS @142.857 MHz |
|---|---|---|---|
| P2 | 3,645.44 | 3,642.00 | 39,188 |
| **P3** | **3,630.44** | **3,627.00** | 39,350 |

-15.0 cycles (-0.41 %) on both (data-independent shift; held-out unused by the search). Gates: permutation, per-pass order,
hazards, capacities 616 / 286 / 156,24,106 / 10,10 within LIMIT, prm_fetch at all 9 offsets, `list_schedule(check=True)`.

## Chip bench of the unchanged RTL (Verilator, LAT_D = 6, ORDER = p3_order.txt)
d6 (60 0 61), rtl_end = model + 3:
```
QB_CHIP img 0 img60 go 0 img_free +284 end +3637 (rtl_end 3636 model 3633 delta 3) interval 3637 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
QB_CHIP img 1 img0 go 3637 img_free +284 end +3605 (rtl_end 3604 model 3601 delta 3) interval 3605 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
QB_CHIP img 2 img61 go 7242 img_free +284 end +3605 (rtl_end 3604 model 3601 delta 3) interval - logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
QB_CHIP_TB images 3 done 3 err 0 img_read_err 0 timeout 0 extra_logits 0 head_err 0 distinct 3 PASS
run_chip_bench: 1 batch(es) PASS
```
d6w (18 images, 3 batches of 6): 3 x `QB_CHIP_TB images 6 done 6 err 0 img_read_err 0 timeout 0 extra_logits 0 head_err 0 distinct 6 PASS`,
`run_chip_bench: 3 batch(es) PASS`; all 18 logits 100/100, err 0, cycle_mismatch 0, delta 3.
Images 100-103: `run_chip_bench.sh` cannot take them (no `--n`, exporter default 100); run by hand (`export_top3.py --n 200 --images
100 101 102 103 --order p3_order.txt`, `fpga/run.sh rtlsim`): rtl_end 3668 / 3676 / 3692 / 3676 = model + 3, logits 100/100, cycle_mismatch 0,
`QB_CHIP_TB images 4 done 4 err 0 img_read_err 0 timeout 0 extra_logits 0 head_err 0 distinct 4 PASS`.
`compile.test_compile --order-cache` (E6_s0 + E6_s1, n 500): ALL PASS (bound test 3,055.4 <= baseline 3,830.2, P2 3,631.2, val[:20]).
Not run: routed-netlist GLS of the P3 order.

## Verdict
Exhaustion not proven. Empirically the search is on a slow tail (P1 -169, P2 -30, P3 -15 for 2 h on 15 cores, still improving at
the end of cooling); another round would plausibly give -5 to -10 (< 0.3 %).


Checker note (PI): independent re-run PASS (model 3,630.44 / 3,627.00; gates incl prm_fetch; d6 3/3 and val 100..103 4/4 rtl_end = model + 3; test_compile ALL PASS; bound <= model on baseline/P1/P2/P3 and 10 random legal orders, 200 images). Minor: committed bound test covers baseline and P2 on 20 images only (the 200-image P3 check was manual); prm_fetch calibrated on one fixture; why five bound terms tie at 3,070.12 is unexplained. GLS on the signed-off routed netlist pending.
