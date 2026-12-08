# qcacc65: can training alone lift the FPGA's integer QC network from 63.38 % to 65 % on CIFAR-100?

Task: raise the test accuracy of the integer network the signed-off FPGA runs (qc18bacc, commit 41da222, 63.38 %, seed 0)
to >= 65 % by changing only the training method. Fixed: the hardware and its compile / export flow (new weights only: 129
QC states, 1-bit activations except the int8 stem and block 6, integer thresholds, accumulator widths, requant / saturation
formats, host per-class scale) and every hyper-parameter of the qc18b E6 recipe (200 epochs, optimisers, LRs, schedules,
batch, augmentation, KD weights, split). Every number is [M] measured or [E] estimated; val = the 5000 held-out images;
the test set was evaluated once per final model, after everything else.

## Result: +0.9 pt on test, the 65 % goal is not met

| model | seed | float val (best.pt) | integer golden val | integer golden TEST | unchanged flow |
|---|---|---|---|---|---|
| signed-off E6 (41da222) | 0 | 63.96 [M] | 64.04 [M] | **63.38** (given) | signed off |
| E6 | 1 | 63.72 [M] | 63.90 [M] | 63.44 (Nov record, IntBin) | compile PASS [M] |
| qcacc65_s0 (final) | 0 | 64.62 [M] (before projection) | 64.72 [M] | **64.35** (6435 / 10000) [M] | `QCACC65_ACCEPT PASS` [M] |
| qcacc65_s1 (final) | 1 | 64.54 [M] | 64.02 [M] | **64.19** (6419 / 10000) [M] | `QCACC65_ACCEPT PASS` [M] |

Acceptance (`qcacc65/accept.sh`, unchanged qc18bacc flow) for both final models [M]: verify PASS, compile PASS, export OK,
Verilator RTL sim of the FPGA configuration on val images 60 / 0 / 61: 3 done, 0 errors, RTL logits x per-class scale equal
to the integer golden (torch.equal) on all 3. Test: `python3 -m qc18bacc.golden_p2_test`, run once per final model.

Reading of the gain: +0.97 (seed 0) and +0.75 (seed 1, against a Nov record of the older integer golden). One paired
difference on 10 000 test images has a standard error of ~0.55 pt [E], so each seed is 1.4-1.8 se and the mean of the two,
+0.86, about 2 se. On val the same models are +0.42 / +0.55 (dither-averaged, each within its interval of zero), and other
ramp lengths show no effect (section 2). The sign is consistent in all four measurements of the final setting; the size
is +0.4 to +1.0 pt and not firmly established. Nothing measured in this task comes near the +1.6 pt the goal needs:
65 % on test needs ~65.3-65.7 % on val (val minus test of the four models above: 0.66, 0.46, 0.37, -0.17), the best
in-scope val is ~64.5-64.7, and the run-to-run sd of one recipe is 0.3-0.4 pt (a paired comparison of two checkpoints on
the 5000 val images resolves ~0.8 pt).

## What changed in the final models

1. Training: the E6 recipe with the trainer's existing gain homotopy, `--homotopy ramp --h-frac 0.97`: the forward weight
   of a QC block is (1 - lam) x real top-2 values + lam x QC, lam rising linearly from 0 to 1 over the first 97 % of the
   steps; the last 6 epochs train and select the plain QC network. No recipe hyper-parameter differs (args diff = `homotopy`,
   `h_frac`, `out`).
2. Container projection (`qcacc65/container.py`): a freshly trained network is not guaranteed to fit the hardware's bounds
   (section 4); channels above a bound get the BN weight and bias of their shortcut scaled. Seed 0: 4 scalars change
   (block-6 shortcut channel 368 x 0.853, block-2 shortcut channel 5 x 0.772); integer val 64.62 -> 64.72. The block-2 edit
   alone changes ~10 % of the val argmaxes, as many gained as lost (475 of 5000 at factor 0.75: 120 / 114; the network is
   chaotic, section 3). Seed 1: nothing to project (bit-identical to the trained checkpoint).

Selection was on val only, as required: these are the runs with the highest dither-averaged val per seed among all in-scope
200-epoch runs (chosen before any test evaluation).

## Evidence

### 1. Where the 2 pt would have to come from (seed 0, 200 epochs, same recipe, best val) [M]
| activations | weights | val | fit (train slice, eval mode) |
|---|---|---|---|
| FP | real block-circulant | 68.50 | 92.2 |
| FP | QC | 68.64 | 90.0 |
| 1-bit | real block-circulant | 67.70 | 91.8 |
| 1-bit | real values on the top-2 shifts | 66.30 | 83.4 |
| 1-bit | QC (the FPGA format) | 64.28 (re-run; Nov 63.96) | 80.4 |

With FP activations QC rounding costs nothing: the "8 pt of QC weights" (dense 75.7 -> 67.4) is the block-circulant
structure, i.e. the container. The loss specific to this network is the product 1-bit x QC: 3.4-3.7 pt, of which ~2 pt
is the missing per-block gain (`diag/gains.py` on the top-2 real net: as trained 66.28, gains set to 1: 33.80, one gain
per block: 64.94; the same 3-level gain code applied as a true scale 53.8 / 59.8 / 61.5, as an entry count 0/1/2, the only
gain code the 129 states offer, 50.0 / 53.0 / 44.7). With 1-bit inputs the weight is the only place for a relative gain
between input groups, and QC has none.

### 2. Every training route ends at the same place (val best / final unless noted) [M]
| lever | measurement | result | verdict |
|---|---|---|---|
| reference | E6 recipe re-run, seed 0 | 64.28 / 63.92, train 81.1 | attractor ~64 |
| structure churn | `diag/consensus.py`: in one hot epoch 92 % of blocks change (7.0 times each); time-average net 55.8 vs sample 49.0 | gap closes by itself: +5.3 @100, +1.9 @150, 0 @170 | the anneal already removes it |
| consensus rounding | duty-cycle consensus network, epochs 170-200 | 63.86-64.16 (mean-field peak 65.1 is not QC) | no headroom |
| hysteresis on the top-2 selection | `qcacc65.train --live sticky --delta 0.3 / 1.0 / 3.0` | 64.04 / 63.38 / 63.52; seed 1: 62.60 | +2 mid-run vanishes |
| frozen FP-act structure | float parameters only | 52.2 @133 (reference 58.5) | structure must be learned |
| restart from the trained 1-bit net | E6 recipe again | 64.46 / 63.80 | same attractor |
| float-only refit of the final structure | 200 epochs | 63.46 final, flat ~64 | no float slack |
| fp32 instead of bf16 forward | `--amp 0` | 64.40 / 64.06 | no effect |
| discrete polish | `diag/polish.py` (gradient-ranked moves), `diag/tail.py` (exact moves, last conv) | no band improves; exact: selection fit 77.7 -> 80.2, held-out train 78.3 -> 78.8, val 64.28 -> 64.32 | fit bought does not generalise |
| entry count as block gain | blind review + surgery (section 1) | a 1-entry block is a deleted input, not a half gain | rejected before GPU |
| gain homotopy (ramp) | h-frac 0.97 / 0.90 / 0.80, 2 seeds | below | small gain at 0.97 only; the final models |
| margin term on block 7 | `diag/noise.py` + blind review | section 3 | rejected before GPU |

Ramp scan, dither-averaged single-pass val (`diag/variance.py`) minus the same-seed reference (64.10 / 63.76) [M]:
h 0.97: +0.42 / +0.55; h 0.90: -0.43 / +0.47; h 0.80: 0.00 / +0.03; mean of the 6 runs +0.12. Paired bootstrap for 0.97
(`diag/paired.py`, K 16): seed 0 +0.40 [-0.43, +1.23], seed 1 +0.62 [-0.18, +1.42]; null (two reference runs) +0.03
[-0.75, +0.81]. A blind review of the claim "+0.5 on both seeds" returned "undecided" (pooled +0.44 [-0.09, +0.98]; no gain
in the mean over the 6 selectable epochs; implementation verified). No dose response in the ramp length and a sign change
inside one setting: val alone does not establish a method gain; the test result of the two 0.97 models (+0.97 / +0.75) is
the stronger evidence, for that setting only. The ramp nets are sparser (non-zero weights 21.3-21.6 % vs 22.9 %).

### 3. The network is chaotic, and the noise is not trainable away [M]
- Sub-LSB input noise changes 14-18 % of the predictions (`diag/variance.py`); the bf16 training forward and the fp32
  forward of the same weights disagree on 17.5 % of argmaxes. A single pass scores 64.2, the mean of 16 dithered passes
  66.1: ~1.7-1.9 pt of val error is self-generated noise. Same in the real-circulant 1-bit net; absent with FP activations.
- `diag/noise.py` (reference, K 16): averaging the stream over the passes after block 0..7 and continuing one pass gives
  64.1 / 63.6 / 64.6 / 64.8 / 65.4 / 65.3 / 65.3 / 66.1, logit-noise variance left 1.00 .94 .75 .66 .48 .41 .30 .06. Block 7
  rebuilds 30 % of the variance from a 16x-denoised stream; its bits made identical across passes: +0.7 (seed-1 final
  +1.1); its branch replaced by the pass mean: +1.3. Every binarisation amplifies injected flips x1.9-5.8; block 7 is the
  place where the noise reaches the logits, not a stronger amplifier.
- Oracle margin on the two block-7 binarisations (pre-activations within m std of the threshold moved to the band edge):
  m 0.1 / 0.2 / 0.4 -> +0.09 / +0.34 / +0.75 single pass, while the ensemble falls 66.1 -> 65.4: the ceiling of any
  margin method is ~65.0 val. Blind review of a hinge-margin loss term [M]: its cheapest minimiser shifts thresholds
  (band 17.4 -> 8.8 %, noise left .995, single pass -0.89); the band is Gaussian (sum of ~1080 +-1 taps); 81 % of the
  gradient-carrying elements of the first binarisation lie inside the band. Not run.
- Gradient noise of the QC latents per batch (`diag/gradnoise.py`): chaos 37 %, data 61 %, signal 1.8 % of the squared norm.

### 4. Container: a fresh network does not automatically load [M]
The hardware was sized on one network. Checked with the unchanged compile / export:
| checkpoint | block-6 shortcut worst-case r (limit 229 376) | fused record multiplier (limit 2^28) | flow |
|---|---|---|---|
| signed-off E6_s0 | 180 737 | 217.3 M | PASS |
| E6_s1 | 109 212 | - | compile PASS |
| reference re-run s0 | 185 669 | 187.0 M | PASS (compile + records) |
| ramp 0.97 s1 (= qcacc65_s1) | 117 841 | 224.0 M | accept PASS |
| ramp 0.97 s0 | 260 727 (1 channel) | 337.2 M (1 channel) | compile FAIL, export FAIL |
| the same after `qcacc65.container` (= qcacc65_s0) | 228 725 | 260.4 M | accept PASS |
| ramp 0.80 s0, ramp 0.90 s0 | - | - | compile FAIL: stream shift between blocks outside {0, -1} |
Both violated bounds are worst cases over inputs (observed r never exceeds 5.6 % of the limit), but the flow rejects the
network, so they are part of the method. Any future retraining for this FPGA needs this check in its selection loop.

## Outside the fixed constraints (measured on val only, not adopted; a decision for the owner of the constraints)
- Host runs every image twice (original + mirrored) and averages the logits; unchanged FPGA, unchanged signed-off weights,
  half the throughput (`diag/multipass.py`, integer golden): 64.04 -> 66.06 (seed 0), 63.90 -> 65.72 (seed 1) [M];
  4 passes 66.46 / 66.36; expected test ~65.2-65.5 [E]. The only measured route to 65 %.
- 400 epochs instead of 200: 65.16 best, 64.66 mean of the last 5 [M] (+0.8).
- Stem reading 8 host-computed channels instead of 3 + 5 zeros (`qcacc65.hoststem`): 64.60 / 64.42 [M], no gain.
- Format: real per-block gains +2.0, real block-circulant weights +3.4 (section 1).

## Reproduce
    # training (seed 0; seed 1: --seed 1 and the s8kd_s1 init), F = the qc18b final/ directory
    python3 -m qc18b.train_bin --mode signed --b 8 --estimator ste --qwd 0.1 --kd 0.5 --kd-t 4 --teacher F/dense_s0/best.pt \
        --epochs 200 --test 0 --binact 1 --preact 1 --arch qc18 --ste clip --ste-scale 0.6 --init F/s8kd_s0/best.pt \
        --fp-blocks 6 --homotopy ramp --h-frac 0.97 --out RUN
    python3 -m qcacc65.container RUN/best.pt FINAL/best.pt          # container projection
    qcacc65/accept.sh FINAL OUT                                     # verify, golden val, compile, export, RTL sim, bit-exact
    python3 -m qc18bacc.golden_p2_test FINAL/best.pt                # test, once
Final checkpoints: /tmp/root/qcacc65/final/qcacc65_s0/best.pt (md5 ad0fe69bcb69d67cae0df003d59bd9b5), qcacc65_s1/best.pt
(md5 21a4a1f373684f56538b49f9e99bcb4e), each with its training log (log.txt) and test output (test.txt); acceptance
outputs /tmp/root/qcacc65/accept/qcacc65_s0_final and qcacc65_s1; compile records qc18bacc/results/lane_*_qcacc65_s{0,1}_p2.txt.

## Files
`container.py` projection into the hardware bounds; `accept.sh` acceptance on the unchanged flow; `train.py`,
`consensus.py` (+ test) structure controller (hysteresis, consensus freezing; negative result); `hoststem.py` (+ test)
out-of-constraint control; `diag/` the measurements cited above (structure, variance, gradnoise, consensus, gains, polish,
tail, multipass, paired, noise).
