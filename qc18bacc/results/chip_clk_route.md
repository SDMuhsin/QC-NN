# chip2: rd_chip at 6.3 / 6.0 ns, e5fc088 (RTL = c659252 + launch.sh -p), explore, rd_cfg.sv md5 2ca14ab7: PASS at both periods

Period applied: VERSION "clock period 6.3 / 6.0 ns (-p)", run.cfg CFG(period), status period 6.300 / 6.000, timing_summary clock clk 6.300 (158.730 MHz) / 6.000 (166.667 MHz).
| run (host) | verdict | WNS | WHS | unrouted/err/35-447 | CLB | LUT | FF | B36 | URAM | DSP | hb_warn | min synth/opt/place/physopt/route/post | P_vectorless |
| chip2_p63_explore (tau16) | PASS | +0.889 | +0.003 | 0/0/0 | 54.11 % | 336,119 | 395,831 | 1250 | 81 | 585 | 28 | 21/2/24/1/44/2 | 21.9 W |
| chip2_p60_explore (tau17) | PASS | +0.824 | +0.003 | 0/0/0 | 54.08 % | 336,214 | 396,210 | 1250 | 81 | 585 | 41 | 21/2/25/2/47/2 | 22.8 W |
Fmax: both met; 1/(period - WNS) = 184.8 MHz (6.3) / 193.2 MHz (6.0) is an estimate of the critical-path delay only (Vivado stops optimising once met).
WNS ~ +0.8 at 7.0, 6.3 and 6.0 ns: slack is not saturating -> the limit is below 6.0 ns.
Worst 200: 6.3: 198 u_stem->u_stem (sv_reg replica -> lane DSP A), route 2.62 / logic 2.17 ns, 5.3 LUTs, fo med 99; 1 run_reg->px_rdy; 1 b6 RAMB36 addr (+1.201).
6.0: 157 u_stem->u_stem (worst +0.824, 5.1 LUTs, fo 59, DSP A) + 43 u_b1 bcast->lane LUTRAM write address (+1.106, route 4.50 / logic 0.08 ns, 0 LUTs, fanout 2503).
hardblock_warn: 3 RAMB36 without DOx_REG (b2/b4 sc pbuf) + 22 (6.3) / 35 (6.0) DSPs not fully registered (u_stem m1*).
Hold worst +0.003 both (LUTRAM write ports in b4.sc lane and b0 regrp), met.
Next for < 6.0 ns (ranked, no RTL edits done): 1) pipeline stem m1 multipliers (fill DSP A/B/M/P regs) + replicate sv_reg;
2) replicate / add a stage in the b1 eng_bcast -> lane LUTRAM address fan-out (fo 2503, all route); 3) DOB_REG on the 3 sc pbuf RAMs.
Mirrors with routed dcp: chipE/chip2_p63_explore/, chipE/chip2_p60_explore/.

## Independent check notes (2026-12-29)
- All numbers verified against the routed reports (mirrors md5-identical to the build-host originals). Routed timing summary: single clock clk at 6.300 ns (158.730 MHz) / 6.000 ns (166.667 MHz). The only timing exceptions are 40 datapath-only max delays at half a period on the stream ports and a false path on rst_n (into the synchroniser); check_timing: 0 unconstrained internal endpoints, 0 multiple-clock.
- Code e5fc088 (RTL identical to chip-v1 c659252), no uncommitted overlays, rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93.
- WNS stays about +0.8 ns at 7.0 / 6.3 / 6.0 ns; Fmax above 166.7 MHz is not measured (1/(period - WNS) is a critical-path extrapolation only).
- I/O: datapath-only max delays with no input/output delays (59 partial_input_delay ports in check_timing): the half-period I/O budget is an out-of-context assumption.
- Power vectorless only; SAIF pending.
