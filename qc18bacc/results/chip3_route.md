# chip3 (8f8dc0b, chip-v2) and chip4 (cb307f4, opt-hard1): explore, rd_cfg.sv md5 2ca14ab7 (regenerated at cb307f4: identical); all 5 runs PASS
Period applied = status `period` and the routed timing_summary clock line (6.000 / 5.500 / 5.000 ns = 166.7 / 181.8 / 200.0 MHz).
| run (host) | verdict | WNS | WHS | unr/err/35-447 | CLB | LUT | FF | B36 | DSP | stem LUT / DSP | hb_warn | P_vectorless |
| chip3_p60 (tau14) | PASS | +0.702 | +0.005 | 0/0/0 | 54.79 % | 326,202 | 400,702 | 1444 | 585 | 14,044 / 46 | 41 | 24.1 W |
| chip3_p55 (tau16) | PASS | +0.723 | +0.005 | 0/0/0 | 54.76 % | 326,375 | 400,881 | 1444 | 585 | 14,225 / 46 | 47 | 26.1 W |
| chip3_p50 (tau17) | PASS | +0.451 | +0.005 | 0/0/0 | 55.32 % | 326,517 | 400,899 | 1444 | 585 | 14,337 / 46 | 50 | 28.8 W |
| chip4_p55 (tau16) | PASS | +0.740 | +0.007 | 0/0/0 | 53.39 % | 314,923 | 398,379 | 1441 | 563 | 5,712 / 24 | 0 | 25.5 W |
| chip4_p50 (tau11) | PASS | +0.453 | +0.009 | 0/0/0 | 53.16 % | 314,918 | 398,366 | 1441 | 563 | 5,713 / 24 | 0 | 27.9 W |
chip4 vs chip3 at the same period: WNS +0.017 (5.5) / +0.002 (5.0); LUT -11.5k / -11.6k; DSP -22; B36 -3; stem LUT -8.5k (-60 %), DSP 46 -> 24; hardblock_warn -> 0.
Worst families: chip3 all periods = u_stem->u_stem (sv_reg replica -> lane DSP, 5.3 LUTs, logic ~2.2 ns) + run_reg->px_rdy.
chip4 = route-only, fanout-driven: 5.0: u_b6->u_b6 93 (worst +0.453, b6.c2 u_win wg_addr_reg -> pbuf BRAM ADDR, route 3.50 / logic 0.14, fo med 152; CE pins),
u_stem->u_stem 92 (CE, fo 408, +1.005), b5 bcast->pe BRAM addr 6, b1 URAM CE 4.  5.5: u_b6 60 (+0.740, same wg_addr -> pbuf), u_b1 CE/URAM 34, u_rst -> stem/b0/b1 resets 44 (fo 442).
Next for < 5.0 ns (not run): 1) replicate u_win wg_addr_reg per PE group in b6.c2 (and the b5 bcast address); 2) replicate the stem / b1 CE enables (fo 300-950);
3) more rd_rst replicas (fo 442). All three are pure-wire families: 0-1 LUT levels, 3.4-4.0 ns route.
Routed dcps kept: chipE/chip3_p{60,55,50}_explore/postroute.dcp, chipE/chip4_p{55,50}_explore/postroute.dcp.

## Independent check notes (2026-12-29)
- chip4_p50 (cb307f4, 5.000 ns, 200 MHz): all numbers verified against status / route_util / route_util_hier / route_status / timing summary and the build-host copy; all 125 non-generated shipped files identical to cb307f4; rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; single clock at 5.000 ns, exceptions only the 2.5 ns datapath-only stream I/O max delays and the rst_n false path; 0 unconstrained endpoints; 0 critical warnings; 753,729 / 753,729 routable nets routed; hardblock_warn 0.
- chip4 vs chip3 per block LUT: stem -8,624 (14,337 -> 5,713), b2 -1,716, b4 -785, all others within +-260. The two runs also differ in flow scripts (8340a49 lies between them), not only RTL.
- Open, as in earlier runs: one net with explicit gaps / DRC RTSTAT-10 (no routable loads); 59 partial_input_delay ports (out-of-context I/O budget is the datapath-only max delay only).
- Whole-network bench on cb307f4: 64 images exact, 3,345.2 cycles/image -> 59.8k img/s at 200 MHz; 59.8k / 314.9k LUT = 189.9 img/s per kLUT. Vector-based power on this netlist pending.
