# P3 program order: functional netlist GLS on the unchanged signed-off routed netlist

Result: PASS 15/15 images (val 60 0 61 100 101 102 103 + CIFAR-100 test 0..7), logits exact, cycle_mismatch 0, rtl_end = model + 3 on every
image, every interval exactly 15 cycles below the P2 GLS on the same image.

## Netlist provenance (unchanged, no RTL change)
RTL 41da222, tau09 `~/qb_xfer/g23/r7/route.dcp` md5 2402a5eddec0f9ac7e854dfdbf244638 (printed in job.log; same file as P1/P2);
`md5sum -c` of synth.dcp / srcs.tcl / route.dcp (+ .src) all OK inside the job for both batches. Tree for run.sh: g23.tgz at
`/tmp/ckp908/qc18bacc/fpga/g23/tree` (same as P1/P2). Method as P2: VCS on the Vivado functional (zero-delay, no SDF) netlist, `run.sh sim`.

## Program provenance
`git archive 82e3c4e` (qc18bacc qc18 qc18b qc nn); `export_top3.py E6_s0/best.pt --fc 128 --prm-col --lat-d 6 --order qc18bacc/results/p3_order.txt`
(order md5 567ed941edd3cd03d59609f1ff0a937c, = prog/order.txt of the export; d_ds.txt md5 75b738cf, P2 604e6e65). Val batch `--n 200`
(images 100..103 outside the order-search val[:100]); test batch `--n 100`, CIFAR-100 test split substituted for val by a small driver
(data.split patched, export_top3 otherwise unchanged; P1/P2 driver not in the repo). Engine emulation 0 mismatches, order gates passed.
Vectors md5: d6_v.tgz 36682d60, test_v.tgz 1c9a232f. Staged `~/qb_xfer/p3_gls/` (tau09), run dir `/tmp/ckp908/qc18bacc/p3_gls/{gwp3d6,gwp3t}`,
logs `job.log`, `gw*/vcs/sim.log`; local export `/tmp/claude-0/s/234660785637/scratchpad/p3/`.

## Per-image PASS lines (verbatim, cut at `cycle_mismatch 0`)
batch val: `QB_CHIP_TB GLS images 7 done 7 err 0 timeout 0 extra_logits 0 distinct 7 (logits, intervals; no internal taps) PASS`
```
img60  go 0     end +3637 (rtl_end 3636 model 3633 delta 3) interval 3637 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img0   go 3637  end +3605 (rtl_end 3604 model 3601 delta 3) interval 3605 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img61  go 7242  end +3605 (rtl_end 3604 model 3601 delta 3) interval 3605 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img100 go 10847 end +3669 (rtl_end 3668 model 3665 delta 3) interval 3669 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img101 go 14516 end +3677 (rtl_end 3676 model 3673 delta 3) interval 3677 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img102 go 18193 end +3693 (rtl_end 3692 model 3689 delta 3) interval 3693 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img103 go 21886 end +3677 (rtl_end 3676 model 3673 delta 3) interval -    logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
```
batch test: `QB_CHIP_TB GLS images 8 done 8 err 0 timeout 0 extra_logits 0 distinct 8 (logits, intervals; no internal taps) PASS`
```
test0 go 0     end +3669 (rtl_end 3668 model 3665 delta 3) interval 3669 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test1 go 3669  end +3581 (rtl_end 3580 model 3577 delta 3) interval 3581 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test2 go 7250  end +3677 (rtl_end 3676 model 3673 delta 3) interval 3677 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test3 go 10927 end +3621 (rtl_end 3620 model 3617 delta 3) interval 3621 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test4 go 14548 end +3501 (rtl_end 3500 model 3497 delta 3) interval 3501 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test5 go 18049 end +3645 (rtl_end 3644 model 3641 delta 3) interval 3645 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test6 go 21694 end +3629 (rtl_end 3628 model 3625 delta 3) interval 3629 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test7 go 25323 end +3605 (rtl_end 3604 model 3601 delta 3) interval -    logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
```
(the first column is the image label; last image of a batch has no following go, its interval = rtl_end + 1.)

## Intervals P3 vs P2 GLS (cycles; P2 from p2_gls.md)
| image | P2 | P3 | delta |
|---|---|---|---|
| val 60 / 0 / 61 | 3652 / 3620 / 3620 | 3637 / 3605 / 3605 | -15 each |
| val 100 / 101 / 102 / 103 | 3684 / 3692 / 3708 / 3692 | 3669 / 3677 / 3693 / 3677 | -15 each |
| test 0..7 | 3684 3596 3692 3636 3516 3660 3644 3620 | 3669 3581 3677 3621 3501 3645 3629 3605 | -15 each |

| set | P2 GLS mean | P3 GLS mean | delta |
|---|---|---|---|
| val 60 0 61 | 3,630.67 | 3,615.67 | -15.00 |
| val 100..103 | 3,694.0 | 3,679.0 | -15.00 |
| test 0..7 | 3,631.0 | 3,616.0 | -15.00 |
| 11 P1/P2-shared images | 3,630.9 | 3,615.9 | -15.0 (sign-off 3,830: -5.6 %) |
| **all 15 images** | 3,647.7 | **3,632.7** | -15.0 (-0.41 %) |

Model values (E6_s0, val[:100]) 3,630.44 vs P2 3,645.44: the GLS delta matches the model exactly. FPS at 7 ns ~ 142.857 MHz / 3,616 = 39.5k (test/shared set).

## Caveats
Zero-delay functional sim (as sign-off GLS, P1, P2): no timing claim; timing is the unchanged 7 ns route. 15 images, not the 125 of the sign-off
list. The P3 test-batch vectors come from a patched-split driver (see provenance). val 100..103 have no P1 GLS reference. Nothing left running on tau09.


Checker note (PI): independent check PASS (netlist md5 and md5sum -c in both batches, program order md5 567ed941 = p3_order.txt at 82e3c4e, 15 lines verbatim, every interval P2 - 15, input img.txt md5s identical to P2 for all 15 images). Minor: the test-split wrapper lives outside the repo (as did P2's driver), so the test vectors are reproducible only by identical inputs, not by a committed script; the harness tree is the 41da222 g23 tree (fpga/ scripts at HEAD differ, RTL identical); the stats cache key does not include split or order (fresh caches used here).
