# P1: program-order optimisation of the static commit order (no RTL change)

Code: `compile/order_opt.py` (new; hill climb + gates), `compile/tables.py` (new; load-permission / fetch-list tables and
capacity counts moved from export_top2, single producer), opt-in `--order FILE|search [--order-seconds S --order-seed N]` in
`hw/tb/export_top2.py` / `export_top3.py`, `static_seq.static_order(..., order=None)` (default unchanged), test
`compile/test_compile.py --order-cache DIR`. Order file: `results/p1_order.txt` (E6_s0, prog/order.txt format).

```
python3 -m qc18bacc.compile.order_opt RUN/best.pt --cache DIR --lat-d 6 --start baseline|FILE --seconds S --seed N --out FILE
python3 qc18bacc/hw/tb/export_top3.py RUN/best.pt <vec> --cache DIR --images 60 0 61 --fc 128 --prm-col --lat-d 6 --order qc18bacc/results/p1_order.txt
```

## Model (E6_s0, D = 6, supply C, 2 contexts; cycles per image, model value)

| order | fit val[:100] | held-out val[100:200] | FPS @ 7 ns (fit / held-out) |
|---|---|---|---|
| signed-off (static_seq) | 3,844.44 | 3,841.00 | 37,160 / 37,193 |
| P1 (seed 24 of 4, best on fit) | 3,675.44 | 3,672.00 | 38,868 / 38,905 |

Gain 169.0 cycles (4.4 %) on fit and held-out. It is a fixed -169 on every image (per-image delta min = max = -169 on
val[:100], model.txt), so the held-out agreement is by construction (the order shifts a data-independent amount), not an
independent generalisation test. The CLI search saw val[:100] only; `--order search` in an exporter fits on all its --n
images (no held-out split there). Start = the earlier 3,696.44 climb, + 4 seeds x 20 min first-improvement (move one tile <= 14 positions,
never across a tile of its own pass); 5-8 accepted moves per seed (3,679.44 / 3,682.44 / 3,686.44 / 3,675.44): still
improving slowly, **not converged** (budget stopped). Per-image bench cycles = model + 3 (rtl_end), as for the signed-off program.
FPS = 142.857 MHz / mean cycles (model; bench end cycle is 3 higher).
Capacities unchanged: 616 tiles, 286 load-permission entries, fetch lists 156/24/106, pass lists 10 + 10 (all gates in
`order_opt.gate`: permutation, per-pass order, every RAW/WAR/WAW predecessor earlier, `list_schedule(check=True)` hazards
on every fit image, capacity <= LIMIT, engine emulation `static_seq.check` 0 mismatches, 0 late events).
A search move the supply cannot schedule (no free act-supply context) is refused as OrderError.

## Program diff vs the signed-off export (same flags, E6_s0, lat-d 6)

Identical: d_pt, d_p0, d_p1, d_fw, d_ft, w_rows, p_rows, fc_rows, head, lat. Differing (order-dependent only):

| file | lines changed / total | content |
|---|---|---|
| d_ds.txt | 185 / 617 | tile descriptors in commit order (tile id, next pointers, rasdep / rdsdep positions) |
| d_lt.txt | 61 / 287 | load-permission entries (rasdep position, raslat, seq) |
| d_ff.txt | 24 / 157 | fused fetch list (tag runs follow the order) |
| order.txt, model.txt | all | order, per-image model cycles |
| imgN/sched.txt | `M` line (+ `X` rows order) | per-image reference cycles |

## RTL bench (Verilator, signed-off FPGA defines of `run.sh srcs` + `fpga/mem/qb_mem_fpga.sv`, QBT_TECH=0)

- d6 (val 60, 0, 61): `QB_CHIP_TB images 3 done 3 err 0 img_read_err 0 timeout 0 extra_logits 0 head_err 0 distinct 3 PASS`;
  logits 100/100 err 0 vs golden, cycle_mismatch 0 on all; rtl_end / model: 3681 / 3678 (img60), 3649 / 3646 (img0, img61).
- d6w (18 val: 3 7 11 19 23 29 | 31 37 41 47 53 59 | 67 71 79 83 89 97; the bench takes <= 8 images, run as 3 x 6):
  3 x `QB_CHIP_TB images 6 done 6 err 0 ... distinct 6 PASS`; all 18 logits 100/100 err 0, cycle_mismatch 0, rtl_end = model + 3 on each.
- The unverified 'f' fetch-list caveat did not materialise: no prefetch / staging error, no cycle mismatch.
  (The earlier 3,696.44 order passed the same d6 bench: 3702 / 3670 / 3670.)

## Tests

`compile.test_compile` (E6_s0 + E6_s1, n 500, `--order-cache`): ALL PASS, 0 failed (codes, 2 program builds + dataflow,
sensitivity, p2 sensitivity, 2 v1.1 builds + schedules, v1.1 sensitivity, order_opt). order_opt test: baseline order
reproduced (3,844.44) and accepted; hazard (consumer before predecessor), pass-order swap, non-permutation orders refused by
`validate`, the scheduler rejects the hazard order too; over-capacity (tiles limit - 1) refused by `gate`; a 20 s climb 3,844.44 -> 3,838.44 within capacity.

## Open

Not converged (see above); the RTL benches cover 21 images (3 + 18), not the 125 of the signed-off GLS list; a new
GLS / synthesis run is not part of P1 (program memory contents only, no RTL change).
