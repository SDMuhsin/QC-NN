# qc18bacc on FPGA: 7 ns (142.9 MHz) result and its evidence

Commit **41da222** (tag `fpga-7ns-signoff`). Part xcvu23p-vsva1365-2-e (speed -2, E grade), Vivado 2024.2, VCS S-2021.09.
Flow `qc18bacc/fpga/run.sh` (synth, impl, sim, power, verdict); done = `QB_FPGA_VERDICT PASS part xcvu23p-vsva1365-2-e period 7 io 0.5`.

## Claims (wording to use) and evidence

| # | Claim | Evidence |
|---|---|---|
| 1 | Timing closed **out of context** at 7.000 ns (142.9 MHz): WNS +0.010 ns, WHS +0.009 ns, slow and fast corners; 0 unrouted / routing / DRC errors; check_timing: 0 unclocked / unconstrained / loops (168 inputs have a max-only port delay by design). | g23 `i7/impl.log` (`QB_FPGA_*` gate lines; `QB_FPGA_IMPL_PASS` of the impl gate in the run's job log `synth7_job.log`). Reproduced bit-for-bit in its metrics by two re-runs: impl of the same synth.dcp on another host (WNS +0.010 / WHS +0.009) and synth + impl from scratch on a third host (synth WNS +2.516, route +0.010 / +0.009, CLB 86.93 %, identical). |
| 2 | Functional simulation of the **routed netlist** reproduces all 100 integer logits of the golden network exactly (4-state compare) on every tested image. | GLS of the 7 ns route.dcp: 3 sign-off images (val 60, 0, 61) + 18 val (3 7 11 19 23 29 31 37 41 47 53 59 67 71 79 83 89 97) + CIFAR-100 **test 0..103**: 125 distinct images (104 test + 21 val), all PASS (`QB_CHIP_TB GLS images N done N err 0 timeout 0 extra_logits 0 distinct N ... PASS`). RTL sim additionally on val 100..299 (8) and test 0..7. |
| 3 | The golden network (IntBin2, integer) scores **63.38 %** top-1 on the CIFAR-100 test set (10,000 images), with the host applying one fp scale per class to the chip's integer logits before argmax. | `python3 -m qc18bacc.golden_p2_test RUN/best.pt` -> 63.38 % (6338); raw integer argmax 58.34 %; val 64.04 %. |
| 4 | Steady-state throughput **37.2 k images/s** (mean 3,842 cycles per image over CIFAR-100 test[:1000], cycle model exact vs RTL); **239.7 M executed ops per image** (2 x 119,873,024 nonzero ternary MACs actually executed, weight-determined, image-independent); **8.91 TOPS**; slot peak 21.07 TOPS (2 x 73,728 MAC slots x 142.86 MHz). | `results/workload_E6_s0.txt` (MAC count); export `prog/model.txt` (cycles per image = model + 4, checked against RTL / GLS end cycles). |
| 5 | Power **14.315 W** (12.251 dynamic + 2.064 device static), Vivado report_power of the routed OOC design annotated with a SAIF from the routed-netlist simulation over one steady-state image interval (3,819 cycles, CIFAR val image 0), confidence High, 1,181,368 / 1,182,561 nets matched; typical process, 25 C ambient, 250 LFM, Tj 38.2 C. TOPS/W 0.62. | g23 `p7/power.log`, `rpt/`. |

## Caveats that must be stated

- **Out of context.** Clock source declared as a global buffer (HD.CLK_SRC) with an estimated clock tree; uncertainty is
  Vivado's default system jitter only (0.035 ns), no MMCM / PLL jitter or phase error. The worst setup path is a reset-release
  recovery check (0 LUT, 6.56 ns of wire). +0.05 ns of extra uncertainty gives WNS -0.040 ns; +0.1 ns gives -0.090 ns
  (~141 MHz). Not an in-system Fmax.
- **Margin.** +0.010 ns is far inside run-to-run placement variation of other periods (the 8 ns route of the same synth.dcp
  ended at -0.600 ns with router congestion); the result is deterministic for these inputs (claim 1) but not robust to
  design or tool changes.
- **Ports.** Inputs and outputs carry a 3.5 ns (0.5 x period) max-delay budget on the in-block path only; no I/O interface
  timing, no port hold check. No host interface (AXI / PCIe / DMA) is implemented: the bench streams 128-bit host writes
  (2.44 Gb/s average) and the image pre-processing (normalise, quantise, bit-plane layout) and the final per-class scale +
  argmax run on the host. Latency: start to last logit 7,094 cycles mean (3,842 + 3,252 head; 6,943..7,247 over test[:1000]), ~50 us, after a
  512-write image load; one-time program load 16,387 host writes (16,899 including the first image).
- **Power.** Whole-device static; I/O, clock generation, a routed clock tree and glitch power (zero-delay SAIF) are
  excluded. Process max: 15.8 W; process max at Tj 100 C: 31.0 W. One image window per
  SAIF; a second point (CIFAR-100 test image 1, window 3,795 cycles, same route.dcp) gives 14.388 W (12.321 dynamic, High,
  same nets matched): +0.5 % image to image.
- **Accuracy** is that of the integer golden (63.38 % test), not of the float checkpoint (63.33 % test, selected on val
  63.96 %); the two disagree on 1,776 / 10,000 test images (17.8 %). The chip outputs integer logits; it does not output a class.
- **Activations.** 1-bit except the stem (int8 image) and block 6 (int8, processed one bit-plane per cycle; all-zero planes
  are skipped, which is the only source of data-dependent cycles). About 14 % of the executed MACs (~16.4 M of 119.9 M, audit estimate)
  are 3x3 taps on zero padding (~7.7 TOPS without them).
- **Coverage.** The routed-netlist simulation covers the 125 images listed in claim 2 (CIFAR-100 test 0..103 + 21 val), not the full test set; the 63.38 % is the golden's accuracy on all 10,000. The read-side forward of the FPGA
  dual-copy memory (`fpga/mem/qb_mem_fpga.sv`, read in the cycle a delayed write lands) is never exercised by these
  programs (verified against the behavioural model by a separate random-stimulus bench, 200 K cycles, 0 errors).
- **Reset.** Verified after configuration (flip-flop INIT values). A warm reset (rst_n pulsed without reconfiguration) is
  not verified; with an illegal leftover value in the head config register `c_nrows` (no reset) the sticky error flag can
  rise falsely before the program is loaded (logits unaffected; RTL runs from random initial state give exact logits).
- **Tool workaround.** One legal RTL construct (a variable-indexed array read in combinational code, `hw/rtl/qb_top.sv`)
  is written in an explicit form because Vivado 2024.2 mis-synthesises the original silently; the routed-netlist
  simulation is the check.

## Reproduce

```
git archive 41da222 qc18bacc | tar x -C <tree>
python3 qc18bacc/hw/tb/export_top3.py RUN/best.pt <vec> --cache <cache> --images 60 0 61 --fc 128 --prm-col --lat-d 6
run.sh synth <s> xcvu23p-vsva1365-2-e 7; run.sh impl <i> 7 (copy of <s>); run.sh sim <g> <vec>/prog <vec>/img60 <vec>/img0 <vec>/img61
  (QB_FPGA_SAIF=<g>/win.saif; <g> holds synth.dcp + route.dcp); run.sh power <p> <i>/route.dcp 7 <g>/win.saif; run.sh verdict <s> <i> <g> <p>
```

## Evidence locations (lab compute hosts, home dir of the run account)

- `~/qb_evidence/fpga_7ns_41da222/g23.tar.gz` + `MANIFEST.md5`: the sign-off run dirs (s, i7, sim7, p7, vectors, tree, job logs).
- `~/qb_evidence/fpga_7ns_41da222/gls_extra/tau{09,10,17,18}/`: sim logs of the 122 further routed-netlist images, the impl
  re-run (r7) and the job logs; `rerun_g26_tau17/`: the from-scratch synth + impl re-run.
