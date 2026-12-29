# chip1 full-chip route, c659252 (rd_chip, 7.000 ns OOC, impl/chip_7ns.xdc, no overlays): PASS on both strategies

rd_cfg.sv regenerated at c659252 (and at a0beaac): byte-identical to chipA/v64s/rd_cfg.sv; source list unchanged (57 files).
Synth checks: Synth 8-281 / 8-2908 = 0 on both runs; 0 critical warnings. NOT gone: 8 rd_cls Synth 8-3332 removals pr_reg[31][-1111111104..-1111111111]__0
(both runs; rd_cls.sv:183-187 pr[32] products; looks like Vivado naming of bits absorbed into pr[31]'s DSP/carry, but unverified -> RTL owner to confirm).
| run (host) | verdict | WNS | WHS | unrouted / route err / 35-447 | CLB | LUT | FF | B36 | URAM | DSP | hb_warn | min synth/opt/place/physopt/route/post | P_vectorless |
| chip1_r3_dflt (tau11)    | PASS | +0.828 | +0.002 | 0/0/0 | 55.85 % | 336,236 (32.7 %) | 398,637 | 1250 (+56 B18; 60.5 % tiles) | 81 | 585 (44.3 %) | 28 | 21/2/24/1/43/1 | 19.9 W |
| chip1_r3_explore (tau13) | PASS | +0.815 | +0.009 | 0/0/0 | 54.21 % | 336,097 | 395,859 | 1250 | 81 | 585 | 28 | 21/2/24/1/47/2 | 20.0 W |
Total ~1h35 each (synth to power). Hosts have 30 GB; Vivado peak ~11.4 GB.
LUT per top instance (dflt): b0 40.0k, b1 38.9k, b2 31.4k, b3 28.5k, b4 27.4k, b5 27.2k, b6 95.6k (519 B36), b7 26.3k, stem 14.1k, cls 3.8k (4 URAM),
pgd 1.3k, rc FIFO 1.4k, rst 32. (FIFOs regrp/wlink are inside each block: 1.8-2.4k / 60-120 LUT at synth.)
Worst 200 (fam.py): dflt 198 u_stem->u_stem (worst +1.201), route 2.82 / logic 2.19 ns (56 % route), 5.3 LUT levels, fanout med 82, DSP A-input on 198;
worst path run_reg -> px_rdy port +0.828 (I/O budget). explore: 199 u_stem->u_stem worst +0.815 (sv_reg rep -> lane DSP A), 5.5 LUTs, fo 59.
hardblock_warn 28 (advisory): 3 RAMB36 without DOA/DOB_REG (b2.sc, b4.sc window pbuf), 22 stem DSPs (u_stem/m1*) without A/B/M/P regs, rest DSP.
Hold: worst +0.002 dflt, u_b4/u_c2 PE2 lpe_acc tot_reg -> o_sum_reg (same-slice short path); met, no action.
Next-margin items (FPGA way, not needed for PASS): register stem m1 DSP A/B/M/P (pipeline, latency allowed) and replicate sv_reg -> lifts the only
in-design family; set DOB_REG on the 3 sc pbuf RAMs.
Local mirrors (with routed postroute.dcp): chipE/chip1_r3_dflt/, chipE/chip1_r3_explore/.
LB run chip1_lb_explore (a0beaac, explore, tau14; rd_cfg identical): STILL RUNNING - synth done, step place (since 09:27 CST), no metrics yet.
Rule slips: earlier rounds' slips (chip1_r1 bad file list; scratch-copy RTL patch in chip1_probe; redundant sleep pollers, several parallel sleep calls
that ran concurrently); dead dirs chip1_r1_*, chip1_r2_*, chip1_probe remain on tau11/13 (no rm). The 64 GB RAM guideline is unmet on every tau host.

## Provenance and independent check notes (2026-12-29)
- Code: commit c659252 (same qc18bacc/hw/rd content as main 8fadb7b), all 77 hw/rd files in the shipped package byte-identical to the commit. Generated configuration rd_cfg.sv is not tracked: produced by `qc18bacc/hw/rd/tb/gen_chip.py` from checkpoint E6_s0 (md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93); constraints qc18bacc/hw/rd/impl/chip_7ns.xdc (7.000 ns). Top = rd_chip.
- Verified: every number above against status.txt / route_util / route_util_hier / route_status / timing summary; 0 critical warnings; Synth 8-281/8-2908 absent; no engine trimmed (all 8 blocks, stem, cls present; outputs driven); check_timing: 0 unconstrained internal endpoints, rst_n the only port without input delay (false path into the synchroniser). I/O constrained datapath-only 3.5 ns.
- Chip worst path is run_reg -> px_rdy (+0.828); the next 198 are u_stem -> u_stem (worst +1.201). Hold margin is thin (+0.002 dflt, +0.009 explore) but met.
- Out-of-context run: no pin plan (Route 35-198 notes port timing is approximate). Power above is vectorless; vector-based (SAIF) power is pending.
- rd_cls Synth 8-3332 removals of pr_reg[31][...] sign-copy bits: probably benign, to be confirmed.
