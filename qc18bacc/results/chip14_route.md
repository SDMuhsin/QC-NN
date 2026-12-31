# chip-v14: timing round 11 (dc03e8e) routed at 2.05 ns (487.8 MHz)

RTL dc03e8e = chip-v13 RTL (e663251) + round 11.  Same flow, constraint file and package layout as chip-v10..v13 (launch -c dc03e8e,
explore); rd_cfg.sv md5 2ca14ab7; run.cfg differs from chip-v13 only in the period.

| run (host) | RTL | strategy | period / clock | verdict | WNS | WHS | unrouted / route err | CLB | LUT | FF | DSP | hb_warn | P_vectorless |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| chip15_p205 (tau16) | dc03e8e | explore | 2.050 / 487.8 MHz | PASS | +0.057 | +0.007 | 0 / 0 | 65.11 % | 331,004 | 599,529 | 595 | 44 | 76.1 W |
| chip15_p21 (tau13) | dc03e8e | explore | 2.100 / 476.2 MHz | FAIL | 0.000 | +0.007 | 69 / 69 | 65.93 % | 330,336 | 599,515 | 595 | 40 | 73.9 W |
| chip15_p20 (tau14) | dc03e8e | explore | 2.000 / 500.0 MHz | FAIL | -0.003 | +0.009 | 81 / 75 | 64.69 % | 332,497 | 599,172 | 595 | 21 | 78.0 W |
| chip14_p205 (tau16) | e663251 | explore | 2.050 / 487.8 MHz | PASS | +0.020 | +0.009 | 0 / 0 | 63.99 % | 332,269 | 594,890 | 595 | 53 | 73.4 W |
| chip14_p21 (tau14) | e663251 | explore | 2.100 / 476.2 MHz | PASS | +0.025 | +0.009 | 0 / 0 | 64.63 % | 330,195 | 595,064 | 595 | 56 | 71.8 W |
| chip14_p21s (tau11) | e663251 | spread | 2.100 / 476.2 MHz | PASS | +0.035 | +0.010 | 0 / 0 | 70.17 % | 331,686 | 597,902 | 595 | 134 | 72.0 W |
| chip13_p21 (tau10) | 85fb34f | explore | 2.100 / 476.2 MHz | PASS | +0.045 | +0.006 | 0 / 0 | 64.42 % | 333,435 | 594,050 | 563 | 24 | 70.6 W |

All runs: 0 Route 35-447, 0 DRC errors.  The two failed runs end with "Router Completed Successfully" and 0 node overlaps in the
log, yet the saved checkpoint has nets with routing conflicts and post-route phys_opt skips; in both, the first route pass missed
timing and the router re-placed cells.  Every run whose first pass met timing is legal.  Under investigation as a flow issue.

chip-v14 = chip15_p205: WNS +0.057, WHS +0.007, TNS / THS 0, 934,347 of 934,347 nets routed, 0 route errors, 0 Route 35-447,
0 critical warnings, DRC 0 errors (warnings DPOP-3 x27, DPOP-4 x1, RTSTAT-10); CLB 65.11 %, LUT 331,004, FF 599,529, RAMB36 1,441,
RAMB18 76, URAM 81, DSP 595; dcp md5 d0183dbb6f7803de9f07ba47fddeeb21.
487.805 MHz / 3,345.2 cycles per image = 145.8k img/s; 145.8k / 331.0k LUT = 440 img/s per kLUT (chip-v13 421, P3 64.7).
Power above is Vivado's vectorless estimate; the SAIF power is in chip14_power.md.

## Independent check notes (2026-12-31)
- Shipped package identical to git archive dc03e8e; 2.050 ns applied; no_clock 0, unconstrained internal endpoints 0; dcp md5
  equal in fetch and backup.
- Synthesis: the three stem window copies (one always_ff each, one driver per element) are accepted with no multi-driver message;
  trimming messages identical to chip-v13.
- Classifier: synthesis absorbed the new fabric register pf into the DSP48E2 (as its P register), so the "PREG kept" intent of
  round 11 is not met; the placer moved the P register of 28 classifier DSPs (448 FF, DPOP-3 x27, DPOP-4 x1) and the output
  register of 8 code-memory RAMB36 (576 FF) into fabric; latency and function unchanged (the RTL comment in rd_cls.sv describing pf
  is wrong).
- Latent: WHS +0.007 ns (50 worst hold paths +0.007 to +0.010; router hold repair from -0.261 estimated); out-of-context clock with
  no uncertainty; one placement and route sample; copy 0 of the stem window registers not seen by name in the reports (its
  function is covered by the netlist simulation in chip14_power.md).  Worst paths at 2.05 ns: classifier broadcast (fanout 112,
  wire only), then code-memory BRAM reads and wire-only hops into BRAM / LUTRAM enables.
