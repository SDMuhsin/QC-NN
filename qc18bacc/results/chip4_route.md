# chip5: opt-hard2 484c8df (chip-v3 + round-2 DONT_TOUCH replication), explore, rd_cfg.sv regenerated at 484c8df md5 2ca14ab7: PASS at 5.0 / 4.7 / 4.5 ns
| run (host) | period (status / routed clock) | verdict | WNS | WHS | unr/err/35-447 | CLB | LUT | FF | B36 | DSP | hb_warn | P_vectorless |
| chip5_p50 (tau11) | 5.000 / 200.0 MHz | PASS | +0.364 | +0.003 | 0/0/0 | 53.47 % | 314,937 | 401,796 | 1441 | 563 | 0 | 27.9 W |
| chip5_p47 (tau16) | 4.700 / 212.8 MHz | PASS | +0.436 | +0.006 | 0/0/0 | 53.11 % | 314,943 | 401,791 | 1441 | 563 | 0 | 29.6 W |
| chip5_p45 (tau17) | 4.500 / 222.2 MHz | PASS | +0.399 | +0.005 | 0/0/0 | 53.37 % | 314,954 | 401,799 | 1441 | 563 | 0 | 30.9 W |
A/B at 5.0 ns vs chip4_p50: WNS +0.364 vs +0.453 (-0.09, within the +/-0.5 ns noise band), LUT +19, FF +3.4k, B36/DSP equal, CLB 53.47 vs 53.16 %.
Replicas survive (chip5_p50 synth.dcp vs place.dcp, identical counts): win w_we 115, w_addr 897, win_fmt wen 62, stem e2g 8 / ce 24 / ye 24,
int8 cap_p/cap_o 672, go_q/mk_we/mk_addr 42/45/218, u_rst 163, eng_bcast r 32,562.  Equivalent Driver Rewiring (place phys_opt):
chip4_p50 added 12 / removed 76 / Dont Touch 0; chip5 added 14-18 / removed 73-83 / Dont Touch 141-143 -> ~142 merges now blocked; the removals left are of other registers.
Worst families (all route-dominated, 0-2 LUTs, fanout 60-160): 5.0: u_b6->u_b6 120 (+0.364, b6.c2 u_pg ad_reg -> u_bc_bus broadcast replica r_reg, D);
4.7: u_b6 83 (+0.436, u_pg ad_reg -> u_bc_cwa r_reg), b0 32, cls 20 (URAM), stem 17; 4.5: u_b6 78 (+0.399, win_fmt e_ox_reg -> g_pe[8].w_addr_reg),
cls 73 (URAM D, +0.610), b2 35 (+0.412).  WNS stays ~+0.4 from 5.0 to 4.5 ns: the limit is below 4.5 ns.
Next for < 4.5 ns (not run): 1) b6.c2 program-address fan-in: add a stage / replicate u_pg ad_reg before the eng_bcast replicas; 2) replicate win_fmt e_ox
per PE group (b6.c2); 3) URAM output pipeline in rd_cls (OREG + 1 stage).
Routed dcps kept: chipE/chip5_p{50,47,45}_explore/postroute.dcp.  Probes (diagnostic only): tau11 chip5_p50_explore/repl/.

## Independent check notes (2026-12-30)
- chip5_p45 (484c8df, 4.500 ns, 222.2 MHz): shipped package identical to git archive 484c8df qc18bacc/hw/rd; rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; all numbers match status / route_util / route_status (757,299 routable nets fully routed); single clock 4.500 ns, exceptions only the rst_n false path and the 2.25 ns datapath-only stream I/O max delays; 0 unconstrained internal endpoints; 0 critical warnings; all 14 top-level blocks present, per block within ~20 LUT / 3k FF of chip-v3.
- Out-of-context caveats (as for earlier chips): stream I/O timing is not pin-validated (Route 35-198, no partition pin locations); 59 partial_input_delay ports and one net with explicit gaps, both pre-existing. Power quoted by the route run is vectorless only.
- Whole-network bench on 484c8df: 64 images exact, 3,345.2 cycles/image -> 66.4k img/s at 222.2 MHz; 66.4k / 315.0k LUT = 210.9 img/s per kLUT.
