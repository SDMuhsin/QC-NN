# chip-v11: chip-v10 RTL (298d8ff) routed at 2.3 ns (434.8 MHz)

# chip12: opt-hard8 298d8ff (timing round 8 on chip-v8 a2cafc6: 14 RTL files changed, no new file), explore, launch.sh -c 298d8ff from a clean worktree, chip_ooc.xdc + -p; gen/rd_cfg.sv md5 2ca14ab7 (same file as chip7-11); 58-file source list identical to chip10; shipped package 128 files
| run (host) | strategy | period / clock | verdict | WNS | WHS | TNS | THS | unrouted | route err | 35-447 | DRC err | CLB | LUT | FF | LUTRAM | SRL | B36 | B18 | URAM | DSP | hb_warn | P_vectorless |
| chip12_p235 (tau16) | explore | 2.350 / 425.5 MHz | PASS | +0.075 | +0.004 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 63.34 % | 327,909 | 590,242 | 3,645 | 1441 | 76 | 81 | 563 | 8 | 60.7 W |
| chip12_p23 (tau13) | explore | 2.300 / 434.8 MHz | PASS | +0.047 | +0.002 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 64.15 % | 328,709 | 591,276 | 3,645 | 1441 | 76 | 81 | 563 | 34 | 62.6 W |
| chip12_p23s (tau14) | spread | 2.300 / 434.8 MHz | PASS | +0.043 | +0.008 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 69.13 % | 329,408 | 590,601 | 3,645 | 1441 | 76 | 81 | 563 | 16 | 62.8 W |
dcp md5: chip12_p235 9e20c9d317545b82fa2f31188302e53c (280,990,000 B), chip12_p23 d7c22b69889b38e00ee4969b7a560e59 (284,301,617 B),
chip12_p23s 311177e735e48e2ce9559bd205b2e7f6 (284,262,865 B).

chip-v11 = chip12_p23 (explore): WNS +0.047, WHS +0.002, TNS / THS 0, 935,353 of 935,353 nets routed, 0 route errors, 0 Route
35-447, DRC only RTSTAT-10; CLB 64.15 %, LUT 328,709, FF 591,276, RAMB36 1,441, RAMB18 76, URAM 81, DSP 563.
434.78 MHz / 3,345.2 cycles per image = 130.0k img/s; 130.0k / 328.7k LUT = 395 img/s per kLUT (chip-v10 381, P3 64.7).

## Independent check notes (2026-12-31)
- Shipped package identical to git archive 298d8ff; rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; constraint file identical
  to chip-v10, run.cfg differs only in the period; 2.300 ns applied; no_clock 0, unconstrained internal endpoints 0; 0 critical
  warnings; dcp md5 equal in fetch and backup.
- LUT +2.1k vs chip-v10 from the same RTL: already +1.9k at synthesis (the clock period is a synthesis input), spread over
  b1..b7; not replication.
- Vivado's placer (physical synthesis, Physopt 32-665) moved the output register of 17 code-memory RAMB36 (34 advisories)
  and 16 P-register bits of 4 DSP48E2 (u_lq lane MACs in b2 / b5 / b7) into fabric; latency unchanged.  The flow's hard-block
  check reads DSP register attributes only and does not list the DSP moves.  The SAIF simulation of the routed netlist is
  class-equal on all 26 images (chip10_power.md).
- Latent: WHS +0.002 ns (50 worst hold paths all <= +0.010), out-of-context clock with no uncertainty; the worst setup path
  starts at a code-memory RAMB36 read without its output register.
