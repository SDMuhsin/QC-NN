# P2 program order: functional netlist GLS on the unchanged signed-off routed netlist

Result: PASS 15/15 images (val 60 0 61 100 101 102 103 + CIFAR-100 test 0..7), logits exact, rtl_end = model + 3 on every image,
every interval exactly 30 cycles below P1 GLS on the same images.

## Netlist provenance (unchanged, no RTL change)
RTL 41da222, tau09 `~/qb_xfer/g23/r7/route.dcp` md5 2402a5eddec0f9ac7e854dfdbf244638 (= i7/sim7 of the sign-off MANIFEST, same file P1 used);
`md5sum -c` of synth.dcp / srcs.tcl / route.dcp (+ .src) all OK inside the job. Tree for run.sh: g23.tgz at
`/tmp/ckp908/qc18bacc/fpga/g23/tree` (same as P1). Method as P1: VCS on the Vivado functional (zero-delay, no SDF) netlist, `run.sh sim`.

## Program provenance
`git archive 8b82de4`; `export_top3.py E6_s0/best.pt --fc 128 --prm-col --lat-d 6 --order qc18bacc/results/p2_order.txt` (md5 a36b3d76...).
Val batch `--n 200` (images 100..103 lie outside the order search val[:100] and the gate fit set); test batch `--n 100`, CIFAR-100 test split
substituted for val (same driver as P1). Engine emulation 0 mismatches, order gates passed (incl. prm_fetch). Staged `~/qb_xfer/p2_gls/`,
run dir `/tmp/ckp908/qc18bacc/p2_gls/{gwp2d6,gwp2t}`, logs `job.log`, `gw*/vcs/sim.log` (tau09).

## Per-image PASS lines (verbatim, cut at `cycle_mismatch 0`)
batch val: `QB_CHIP_TB GLS images 7 done 7 err 0 timeout 0 extra_logits 0 distinct 7 PASS`
```
img60  go 0     end +3652 (rtl_end 3651 model 3648 delta 3) interval 3652 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img0   go 3652  end +3620 (rtl_end 3619 model 3616 delta 3) interval 3620 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img61  go 7272  end +3620 (rtl_end 3619 model 3616 delta 3) interval 3620 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img100 go 10892 end +3684 (rtl_end 3683 model 3680 delta 3) interval 3684 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img101 go 14576 end +3692 (rtl_end 3691 model 3688 delta 3) interval 3692 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img102 go 18268 end +3708 (rtl_end 3707 model 3704 delta 3) interval 3708 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
img103 go 21976 end +3692 (rtl_end 3691 model 3688 delta 3) interval -    logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
```
batch test: `QB_CHIP_TB GLS images 8 done 8 err 0 timeout 0 extra_logits 0 distinct 8 PASS`
```
test0 go 0     end +3684 (rtl_end 3683 model 3680 delta 3) interval 3684 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test1 go 3684  end +3596 (rtl_end 3595 model 3592 delta 3) interval 3596 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test2 go 7280  end +3692 (rtl_end 3691 model 3688 delta 3) interval 3692 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test3 go 10972 end +3636 (rtl_end 3635 model 3632 delta 3) interval 3636 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test4 go 14608 end +3516 (rtl_end 3515 model 3512 delta 3) interval 3516 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test5 go 18124 end +3660 (rtl_end 3659 model 3656 delta 3) interval 3660 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test6 go 21784 end +3644 (rtl_end 3643 model 3640 delta 3) interval 3644 logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
test7 go 25428 end +3620 (rtl_end 3619 model 3616 delta 3) interval -    logits 100/100 err 0 idx_err 0 tiles 600 cycle_mismatch 0 PASS
```
(last image of a batch has no following go; its interval = rtl_end + 1.)

## Intervals vs P1 GLS (cycles)
| set | P1 GLS mean | P2 GLS mean | delta |
|---|---|---|---|
| val 60 0 61 | 3,660.67 (3682 3650 3650) | 3,630.67 (3652 3620 3620) | -30.00 |
| test 0..7 | 3,661.0 | 3,631.0 | -30.00 (each image -30) |
| val 100..103 (new, outside search) | - | 3,694.0 (3684 3692 3708 3692) | model - 30 as predicted by p2_order.md |
| 11 P1 images | 3,660.9 | 3,630.9 | -30.0 (-0.82 %; sign-off 3,830 -> P2 3,631 = -5.2 %) |

Model values (E6_s0, val[:100]) 3,645.44 vs P1 3,675.44: GLS delta matches the model exactly; FPS at 7 ns ~ 142.857 MHz / 3,631 = 39.3k.

## Caveats
Zero-delay functional sim (as the sign-off GLS and P1): no timing claim; timing is the unchanged 7 ns route. 15 images, not the 125 of the
sign-off list. Nothing left running on tau09.

Checker notes (12-22): qb_chip_funcsim.v is regenerated per batch from the MANIFEST-checked route.dcp (its own md5 differs per batch and is not pinned); P2 d_ds.txt md5 604e6e65 (P1 85c01fbe); order file md5 a36b3d76 = results/p2_order.txt at 8b82de4; batch PASS lines end "(logits, intervals; no internal taps) PASS"; the exact -30 vs P1 holds for the 11 shared images only (val 100..103 have no P1 GLS reference); val 100..103 = xv[i] of the export (unshuffled-split assumption not separately checked).
