# chip-v13: timing rounds 9 + 10 (e663251) routed at 2.15 ns (465.1 MHz)

RTL e663251 = chip-v12 RTL (298d8ff) + round 9 (85fb34f) + round 10.  Same flow, constraint file and package layout as chip-v10..v12 (launch -c e663251 from a clean worktree, explore); rd_cfg.sv md5 2ca14ab7; run.cfg differs from chip-v12 only in the period.


| run (host) | strategy | period / clock | verdict | WNS | WHS | TNS | THS | unrouted | route err | 35-447 | DRC err | CLB | LUT | FF | SRL | B36 | B18 | URAM | DSP | hb_warn | P_vectorless |
| chip14_p22 (tau14) | explore | 2.200 / 454.5 MHz | PASS | +0.055 | +0.009 | 0 | 0 | 0 | 0 | 0 | 0 (warnings: DPOP-3 x27, RTSTAT-10) | 65.14 % | 329,458 | 595,731 | 3,629 | 1441 | 76 | 81 | 595 | 75 | 67.7 W |
| chip13_p22 (tau10) | explore | 2.200 / 454.5 MHz | PASS | +0.035 | +0.007 | 0 | 0 | 0 | 0 | 0 | 0 (warning: RTSTAT-10) | 64.96 % | 332,512 | 593,253 | 3,629 | 1441 | 76 | 81 | 563 | 4 | 66.9 W |
| chip13_p215 (tau11) | explore | 2.150 / 465.1 MHz | PASS | +0.070 | +0.009 | 0 | 0 | 0 | 0 | 0 | 0 (warning: RTSTAT-10) | 64.49 % | 332,632 | 593,635 | 3,629 | 1441 | 76 | 81 | 563 | 16 | 68.7 W |

(chip13_* = round 9 alone, 85fb34f; round 8 alone failed at 2.15 ns, WNS -0.075.)

chip-v13 = chip14_p215: WNS +0.054, WHS +0.007, TNS / THS 0, 929,911 of 929,911 nets routed, 0 route errors, 0 Route 35-447,
0 critical warnings, DRC 0 errors; CLB 63.90 %, LUT 329,896, FF 594,407, RAMB36 1,441, RAMB18 76, URAM 81, DSP 595 (the 32
classifier int8 x 7-bit products moved to DSP48E2: u_cls 34 DSP; classifier LUT 3.4k vs 7.3k); dcp md5 edca80641c7d72cae2f9fd85daaae7ae.
465.116 MHz / 3,345.2 cycles per image = 139.0k img/s; 139.0k / 329.9k LUT = 421 img/s per kLUT (chip-v12 409, P3 64.7).

## Independent check notes (2026-12-31)
- Shipped package identical to git archive e663251; 2.150 ns applied; no_clock 0, unconstrained internal endpoints 0; dcp md5
  equal in fetch and backup.
- Synthesis: the per-channel classifier pool read register (8 disjoint slices) is accepted with no multi-driver message; the
  32 products infer DSP48E2 (use_dsp); no trimming beyond the same messages as chip-v12.
- The placer (Physopt 32-665) moved the output register of 7 code-memory RAMB36 (504 FF) and the P register of 18 of the new
  classifier DSPs (288 FF, DRC DPOP-3 x 18 warnings) into fabric; latency unchanged.
- Latent: WHS +0.007 ns (50 worst hold paths +0.007 to +0.010); out-of-context clock with no uncertainty; one placement and route
  sample.  The worst paths are spread (stem window control, PE chains, wire-only hops into BRAM write ports); round 9 and round
  10 each still had positive slack at 2.15 ns.
