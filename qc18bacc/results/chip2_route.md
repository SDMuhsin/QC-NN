# chip2: full-chip route with lane-parameter RAMs in block RAM (2026-12-29)

Code: branch opt-lanebram commit a0beaac (chip-v1 RTL + binary-engine and head lane-parameter / TP RAMs in block RAM: rq_pkg RQ_LP_DIST = 0, eng_bl LP_DIST). Generated rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93 (gen_chip.py, E6_s0), constraints chip_ooc.xdc (then named chip_7ns.xdc) at 7.000 ns, top rd_chip, out of context on xcvu23p-vsva1365-2-e, Vivado 2024.2, strategy explore. Run tau14:/tmp/ckp908/qc18bacc/chip1_lb_explore.

| | chip-v1 (c659252, explore) | chip-v2 (a0beaac, explore) |
|---|---|---|
| verdict | PASS | PASS |
| WNS / WHS (ns) | +0.815 / +0.009 | +1.117 / +0.006 |
| unrouted / routing errors / Route 35-447 | 0 / 0 / 0 | 0 / 0 / 0 |
| CLB | 54.21 % | 54.90 % |
| LUT (LUTRAM) | 336,097 (42,572) | 326,208 (32,636) |
| FF | 395,859 | 400,327 |
| B36 / URAM / DSP | 1,250 / 81 / 585 | 1,444 / 81 / 585 |
| vectorless power | 20.0 W | 21.1 W |

- LUT -9,889, all LUTRAM (logic +47): b0 -2,632, b1 -2,641, b2 -1,534, b3 -838, b4 -1,190, b5 -437, b6 -638. B36 +194 (b0 +54, b1 +54, b2 +33, b3 +15, b4 +19, b5 +10, b6 +9).
- Whole-network bench unchanged: 64 test images exact, 3,345.2 cycles/image -> 42,705 img/s at 7 ns; 42.7k / 326.2k = 130.9 img/s per kLUT (chip-v1 127.1; P3 baseline 64.7).
- Worst 200: worst +1.117, route 58 % of delay, 199 with a hard block on the path (stem DSP family). hardblock_warn 28 (advisory; same as chip-v1).
- Independent check: all numbers verified against the run reports; 0 critical warnings; all unconstrained-endpoint checks 0; 56 RTL files in the run identical to a0beaac. Power is vectorless; vector-based (SAIF) power pending.
