# chip-v12: chip-v10 RTL (298d8ff) routed at 2.2 ns (454.5 MHz)

Same flow, constraint file and package as chip-v10 / v11 (chip10_route.md, chip11_route.md); explore; run.cfg differs only in the period.

| run (host) | strategy | period / clock | verdict | WNS | WHS | TNS | THS | unrouted | route err | 35-447 | DRC err | CLB | LUT | FF | SRL | B36 | B18 | URAM | DSP | hb_warn | P_vectorless |
| chip12_p225 (tau13) | explore | 2.250 / 444.4 MHz | PASS | +0.057 | +0.003 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 63.76 % | 332,227 | 590,597 | 3,645 | 1441 | 76 | 81 | 563 | 16 | 63.7 W |
| chip12_p22 (tau14) | explore | 2.200 / 454.5 MHz | PASS | +0.028 | +0.008 | 0 | 0 | 0 | 0 | 0 | 0 (1 warning: RTSTAT-10) | 63.56 % | 332,424 | 590,175 | 3,645 | 1441 | 76 | 81 | 563 | 4 | 65.0 W |

chip-v12 = chip12_p22: WNS +0.028, WHS +0.008, TNS / THS 0, 930,710 of 930,710 nets routed, 0 route errors, 0 Route 35-447, DRC only
RTSTAT-10, 0 critical warnings; CLB 63.56 %, LUT 332,424, FF 590,175, RAMB36 1,441, RAMB18 76, URAM 81, DSP 563; dcp md5
ee0e83bd816e0e49e10a46f7bef35faa.  454.545 MHz / 3,345.2 cycles per image = 135.9k img/s; 135.9k / 332.4k LUT = 409 img/s per kLUT
(chip-v11 395, chip-v10 381, P3 64.7).  Also at 2.25 ns: WNS +0.057, LUT 332.2k.

## Independent check notes (2026-12-31)
- Shipped package identical to git archive 298d8ff; rd_cfg.sv md5 2ca14ab7f28d2daab5e9b7c6ba2e4a93; 2.200 ns applied; no_clock 0,
  unconstrained internal endpoints 0; no trimming beyond the same synthesis trims as chip-v11; dcp md5 equal in fetch and backup.
- The placer moved the output register of 2 code-memory RAMB36 into fabric (Physopt 32-665, 144 FF); no DSP register moved.
- Synthesis LUT 338.9k vs 334.8k at 2.3 ns (the clock period is a synthesis input).
- phys_opt spent 49 of its 56 minutes in single-cell placement (74 cells), with no failure; one slow engine step on this placement.
- Latent: one placement and route sample with WNS +0.028 ns; WHS +0.008 ns (50 worst hold paths +0.008 to +0.010); out-of-context
  clock with no uncertainty and I/O budgeted at half a period.  Worst-200 paths: the stem window control register (fanout 463,
  4 LUT levels) to the window registers' reset and enable dominates.
