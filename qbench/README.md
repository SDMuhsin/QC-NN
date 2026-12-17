# qbench: binary / ternary / QC quantization benchmark

Image classification on MNIST, CIFAR-10, CIFAR-100 and ImageNet-1k with ResNet-18, BNext-Tiny and FasterNet-T0.
Every quantization method plugs in through one interface (`qbench.methods.Method`).  The fairness knobs are shared
by all methods: data, splits, augmentation, epochs, model, init checkpoint, the first/last-layer policy and
distillation.  Implemented so far: `fp` (full precision; baseline and KD teacher), the ternary methods `ttq`, `pttq`,
`ema_pttq` (and the source-faithful `ema_pttq_global`), `attq`, the binary methods `cyclebnn`, `esbnn`, `fsg`, and ours, `qc`.

## Usage

```bash
# train (dataset preset + method recipe + your YAML files + dotted overrides)
python -m qbench train data.name=cifar10 model.name=resnet18 train.epochs=200
python -m qbench train -c my_exp.yaml optim.lr=0.05 run.name=lr005
# distillation from the FP run of the same (dataset, model) (default teacher: <out_root>/<data>/<model>/fp_s0)
python -m qbench train data.name=cifar10 model.name=resnet18 distill.enabled=true model.init=<fp best.pt>
# continue an interrupted run from checkpoints/last.pt
python -m qbench train --resume runs/qbench/cifar10/resnet18/fp_s0
# evaluate: held-out validation split, or the official test set (final evaluation only)
python -m qbench eval runs/qbench/cifar10/resnet18/fp_s0 --split test --ckpt best
# throughput: loader alone, training step alone, end to end -> estimated epoch time
python -m qbench bench data.name=imagenet model.name=resnet18 --iters 300
# a whole grid of runs over the GPUs (finished runs are skipped, interrupted ones resume), then its summary + anomaly checks
python -m qbench grid qbench/configs/grid/smoke5.yaml
python -m qbench report qbench/configs/grid/smoke5.yaml
# tests
python -m pytest qbench/tests
```

Use `CUDA_VISIBLE_DEVICES` to pick the GPU; one run uses one GPU.

## Layout

| path | contents |
|---|---|
| `cli.py`, `__main__.py` | `python -m qbench train / eval / bench` |
| `config.py` | typed dataclasses, YAML presets, dotted overrides, resolution order |
| `configs/data/<dataset>.yaml` | dataset preset: root, batch size, workers, validation holdout size |
| `configs/method/<method>.yaml` | the method's own recipe (`common`, per-dataset `datasets.<name>`, per-model `models.<name>`) |
| `data/` | dataset registry (`mnist`, `cifar10`, `cifar100`, `imagenet`), transforms, holdout split, loaders |
| `models/` | model registry (`resnet18`, `bnext_tiny`, `fasternet_t0`, `fasternet_t0_bn`) and thin wrappers around the sources |
| `third_party/` | vendored source files, verbatim, with origin / commit / license headers |
| `methods/` | `Method` interface (`base.py`), layer policy (`layers.py`), registry, `fp.py`, `ternary/` (TTQ family), `binary/` (CycleBNN, ES-BNN, FSG), `qc/` (ours) |
| `distill/` | KD loss, frozen teacher loading, `Distiller` (with a feature-term hook), block-level feature / attention terms |
| `engine/` | trainer, evaluation, optimizers / schedules, AMP, seeding, checkpoints, final evaluation |
| `results/` | run directory layout, provenance (git, environment) |
| `grid/` | grid spec (`spec.py`), expansion into runs (`jobs.py`), scheduler over the GPUs (`scheduler.py`) |
| `report/` | per-run summaries (`collect.py`), anomaly checks (`anomalies.py`), Markdown / CSV tables (`render.py`) |
| `configs/grid/<name>.yaml` | grid specs; `smoke5.yaml`: 4 datasets x 3 models x (fp + 8 methods x KD off / on), 5 epochs |
| `bench.py` | throughput measurement |
| `tests/` | pytest suite (synthetic dataset for the engine tests; real data / ./temp sources when present) |

## Configuration

Resolution order, later wins: dataclass defaults (`config.py`), then `configs/data/<data.name>.yaml`, then
`configs/method/<method.name>.yaml` (`common`, then `datasets.<data.name>`, then `models.<model.name>`), then the `-c` files in order, then the
dotted overrides in order.  Unknown keys and wrong types are errors.  The resolved config is written to the run
directory as `config.yaml`; `--resume` and `eval` read it back from there.

## Data

| dataset | location (preset `data.root`) | train / held-out val | official test (`eval --split test`) |
|---|---|---|---|
| MNIST | `/workspace/PulseGrad/data` (`MNIST/raw`) | 55k / 5k (500 per class) | 10k test |
| CIFAR-10 | `/workspace/PulseGrad/data` | 45k / 5k (500 per class) | 10k test |
| CIFAR-100 | `/workspace/PulseGrad/data` | 45k / 5k (50 per class) | 10k test |
| ImageNet-1k | `/workspace/EMA-pTTQ/data/ImageNet/{train,val}` | 1,271,167 / 10k (10 per class) | 50k val |

* Nothing is downloaded.  The validation images are a class-stratified random draw from the official training set
  (`data.split_seed`, default 0, independent of the training seed).  The draw's digest is recorded in `meta.json`.
* `data.train_per_class` (default 0 = all) trains on a fixed random subset of that many images per class, drawn from
  the train split after the holdout (the validation images are unchanged; the draw depends on `data.split_seed` only).
  Its digest is recorded in `meta.json` (`split.train_digest`).
* Training reads only the train / validation split.  The official test set is built only by `eval --split test`.
* Augmentation (`data/transforms.py`):
  * MNIST: zero-pad to 32x32, no augmentation.
  * CIFAR: random crop 32 with 4-pixel padding, plus horizontal flip.
  * ImageNet: RandomResizedCrop(224) and flip for training; Resize(256) and CenterCrop(224) for evaluation.
  * MNIST is padded so that every model sees the same 32x32 input.  BNext needs it: a 28x28 input reaches 7x7,
    where its pooled shortcut (3x3) and its stride-2 conv (4x4) no longer match.
* ImageNet class indices follow the sorted class-folder names.
* **Loading.**  The transforms end in uint8 CHW arrays, and workers return uint8 numpy batches through their pipe.
  Batches avoid `/dev/shm` on purpose: only torch tensors use it, and this container's 64 MB is smaller than one
  float ImageNet batch.  `data/device.py` then normalises on the GPU with the same fp32 operations, in the same order,
  as torchvision's `ToTensor` + `Normalize`.  The result equals torchvision's CPU result to 1 ulp.

## Models

Every model is built from plain `nn.Conv2d` / `nn.Linear`.  `ModelSpec` names the first conv and the final
classifier.  These two stay full precision by default for every method (`method.quantize_first`,
`method.quantize_last`).  It also names the quantizable body.  The small-input form is used when the input is at
most 64 pixels (MNIST / CIFAR); the ImageNet form is used for ImageNet.

| model | source | ImageNet form | small-input form | body |
|---|---|---|---|---|
| `resnet18` | torchvision `resnet18` | unchanged (11.69 M) | 3x3/1 stem, no max-pool: the standard CIFAR ResNet-18 (11.17 M) | all convs except the stem (19) |
| `bnext_tiny` | hpi-xnor/BNext `BNext(size="tiny")` @ dfcf347 | real-valued, stem stride 2 (30.86 M) | stem stride 1 (source's CIFAR geometry) | the 31 binary-conv positions |
| `fasternet_t0` | JierunChen/FasterNet `FasterNet` + `cfg/fasternet_t0.yaml` @ 25b5dc7 | unchanged (3.91 M) | 4x4/4 patch embed -> 3x3/1 conv | all convs except the stem |
| `fasternet_t0_bn` | `fasternet_t0` + a BatchNorm after each of the 27 convs no BatchNorm reads | 3.91 M (+7,860 BatchNorm parameters, foldable into the convs) | as `fasternet_t0` | as `fasternet_t0` |

Changes to the sources (also in each wrapper's docstring):

* **BNext real-valued form.**
  * `HardBinaryConv` becomes `nn.Conv2d` with the same shape, stride, padding and groups.  It gets the default
    init.  The binarizer's `randn*0.001` init, weight clamp and temperature buffer are dropped.
  * `HardSign(range=[-1.5, 1.5])` becomes `nn.Hardtanh(-1.5, 1.5)`.  This is the clipped identity whose gradient the
    source's straight-through estimator uses.  `nn.Identity` cannot be used: the Attention blocks multiply the conv
    branch by the unbounded residual, so activations then grow quadratically per block.  After one epoch, 8 of 5000
    CIFAR-10 validation images reached logits up to 6e7.
  * The stem stride is set by the form, not by `num_classes`.
  * The parameter names, shapes and count equal the source's (tested).
* **Small-input stems.**  The ResNet-18 and FasterNet stems are rebuilt as described above.  Each new stem uses the
  source's init for that layer.  `in_chans=1` is used for MNIST.
* **FasterNet's pre-head 1x1 conv.**  `avgpool_pre_head` (num_features -> 1280) belongs to the body, not to the
  "last layer".
* **`fasternet_t0_bn`: a BatchNorm after every conv.**  FasterNet-T0 has 27 convs whose output no BatchNorm reads
  (13 partial convs, 13 second MLP convs, the pre-head conv).  The binary / ternary methods assume conv + BatchNorm
  units: their kernels are {-1, 0, 1} times at most a per-layer scale (TTQ renormalises its kernel to max |w| = 1
  every step; ES-BNN's and CycleBNN's are plain signs), and the BatchNorm supplies the per-channel scale.  In
  `fasternet_t0` the second MLP conv adds the unscaled quantized sum to the residual stream: at the TTQ / pTTQ / aTTQ /
  FSG initialisation from the FP checkpoint the residual stream is 10-150x the FP one after the last block (train
  mode; in eval mode, with the FP BatchNorm statistics, the error compounds to logits ~1e9), and every method except
  QC (which inserts these BatchNorms itself) collapses to chance.  `fasternet_t0_bn` is the shared model for every
  method, FP included.  The BatchNorms that end a residual branch start with weight 0 (`zero_init_residual`), the
  pre-head one with 0.1, the partial-conv ones with 1; with weight 1 everywhere the FP network trains far worse
  (CIFAR-10, 5 epochs: 47.8 % vs 65.8 %; source network 61.4 %; details in `models/fasternet.py`).

`tests/test_source_parity.py` imports the original modules from `./temp` and checks four things:
* The vendored files are byte-identical to the sources below their header.
* The parameter counts and output shapes of the wrapped ImageNet models equal the originals.
* The BNext parameter names and shapes equal the source's.
* FasterNet-T0 and ResNet-18 give identical outputs from an identical seed.

## Methods

`methods/base.py` documents the lifecycle.  A method can override:

| hook | purpose |
|---|---|
| `Params` (dataclass) | method-specific `method.params`, validated (unknown keys are errors) |
| `stages()` | list of `Stage(name, epochs, optim, sched, select_best)`; each stage gets a fresh optimizer / schedule; epochs of a `select_best=False` stage (an intermediate network) are never the run's best checkpoint |
| `deployable(model)` | whether the network is the deployed one (ES-BNN: every quantized kernel exactly +-1); only deployable epochs of a `select_best` stage can be the best checkpoint (default: always) |
| `prepare(model, stage)` | structural change when entering a stage (swap `target_layers(model)` for quantized layers); must be replayable (resume / eval) |
| `load_init(model, state)` | how `model.init` weights are loaded (default: strict, into the unprepared FP model) |
| `on_stage_start(ctx)` | weight- or data-dependent set-up when a stage really starts (e.g. thresholds from FP weights) |
| `param_groups(model, optim)`, `build_optimizer(...)` | the method's own optimizer / parameter groups (e.g. separate LR for scales) |
| `build_scheduler(optimizer, stage, steps_per_epoch)` | the stage's per-step LR schedule (default `stage.sched` for every group; QC: per-group source schedules) |
| `on_epoch_start`, `on_step_start`, `after_backward`, `on_step_end`, `on_epoch_end` | per-epoch / per-step hooks (precision schedules, gradient rewriting, threshold updates, clamps) |
| `loss_terms(ctx, out)` | extra loss terms, logged as `loss_<name>` |
| `stats(model)` | per-epoch statistics (sparsity, bit-widths, ...) in `metrics.jsonl` |
| `state_dict()` / `load_state_dict()`, `self.modules` | method state in checkpoints; method-owned networks (e.g. a meta-network) |

The method's recipe (optimizer, LR, schedule, epochs) goes in `configs/method/<name>.yaml`.

**`fp` recipe.**
* SGD with momentum 0.9, LR 0.1 and a cosine schedule.  Weight decay is 5e-4 (1e-4 on ImageNet).
* Real-valued BNext diverges under SGD at LR 0.1 (NaN within 15 steps, also in fp32).  It therefore uses the BNext
  source optimizer instead: AdamW, LR 1e-3, weight decay 0.

### Ternary methods (`ttq`, `pttq`, `ema_pttq`, `ema_pttq_global`, `attq`)

Sources: TTQ, pTTQ and EMA-pTTQ from the EMA-pTTQ repository (`third_party/ema_pttq`, commit 1603187); aTTQ from the
aTTQ repository (`third_party/attq`, commit 36e3f4f).  Vendored verbatim: the quantizer / gradient / initial-scale
methods of each source `Experiment` class (`rules.py`: `TTQRules`, `PTTQRules`, `EmaPTTQRules`, `ATTQRules`) and the
pruning functions (`model_compression.py`).  `methods/ternary/` holds the glue: `TernaryLayer` (the conv / linear with
its full-precision latent weights, the learned scales and, for pTTQ / EMA-pTTQ, the learned threshold factors) and
`TernaryMethod` (parameter groups, the per-step hooks, statistics).  The quantized kernel is the layer's own weight, as
in the sources; `after_backward` turns its gradient into the gradients of the latent weights, scales and thresholds,
`on_step_end` recomputes the kernel from the updated latent weights.  `stats()` logs per-layer and overall sparsity,
scale and threshold summaries and a ternary check (at most 3 distinct values per kernel) every epoch.

| method | recipe (`configs/method/<name>.yaml`) | source |
|---|---|---|
| `ttq` | Adamax lr 1e-4, `t` 0.05, quantized weights divided by their max magnitude before every forward | `parameters_files/*/*_TTQ.json` |
| `pttq` | Adamax lr 5e-6 (weights, scales, thresholds), alpha 1e4, init_x = init_y = 1, k 1 | `*_pTTQ.json` (ResNet entries) |
| `ema_pttq` | as `pttq`, k 1, beta 0.9; EMA state per layer (buffers, own statistics), `ema_granularity=layer`, `ema_once=true` (one EMA update per step), `ema_grad=false`; `k` is the per-task sparsity knob (bnext_tiny, 10 epochs: k 0.7 beat pTTQ by +0.35 pp on CIFAR-100 at sparsity 0.485 vs 0.429) | `*_experimental.json`, `--k_override 1 --beta 0.9` |
| `ema_pttq_global` | source-faithful EMA-pTTQ (global function-attribute EMA, two updates per step); reference for the equivalence tests | `*_experimental.json` |
| `attq` | Adamax lr 1e-3, t_min -1, t_max 0.5 | `parameters_files/MNIST/mnist_aTTQ.json` |

All four: no weight decay, constant LR (the sources' `ReduceLROnPlateau` is stepped only when a separate validation set
is configured, which no recipe does), scales initialised to (1, 1), initialised from the FP checkpoint (`model.init`).
The equivalence tests (`tests/test_ternary_equivalence.py`) run the source `createOptimizer` / `optimize_step` and ours
for 4 steps on a tiny network and require exact equality (CPU and CUDA) of logits, loss, kernels, latent weights,
scales, thresholds, their gradients, EMA states and the remaining parameters.

Deviations from the sources, each forced by the benchmark:

* **Layers.** The sources quantize every `conv`-named weight (first conv included, `fc` not); here the shared policy
  applies (first conv and classifier full precision, every other conv / linear quantized).
* **Batch size, data, augmentation, epochs, AMP.** Shared by all methods (`data.batch_size`, the dataset transforms,
  `train.epochs`, bf16 autocast); the sources use batch 32, no augmentation, 50 / 200 epochs, fp32.  The quantizers
  and the gradient conversion run in fp32 outside autocast.
* **Constant LR.** See above; equal to the sources' behaviour.
* **One optimizer.** The sources use four Adamax optimizers (main parameters, latent weights, scales, thresholds); one
  Adamax with four parameter groups is identical because Adamax updates every tensor independently.  The quantized
  kernels stay in the main group with zero gradient, as in the sources, so that the GradScaler unscales them.
* **Not supported (unused by every recipe).** `optimize_alpha` (alpha is fixed), `optimizer_pruning_params` other than
  Adamax, `quantize_fc`, the unused `experimental_*` pruning functions, grid / random search.
* **pTTQ on ImageNet.** The ConvNeXt entries use lr 1e-4 and `smart_initial_scales` because ConvNeXt has no BatchNorm;
  the BatchNorm models here use the ResNet recipe for every dataset (`method.params.smart_initial_scales` and the
  learning rates are available as parameters).
* **aTTQ recipe.** Only MNIST and ESR (signal) parameter files exist; the MNIST (image) one is used for all datasets.
  TTQ's weight normalization of all parameters in the aTTQ repository (`do_normalization_weights`, off in its aTTQ
  files) is not supported.

* **`method.params.fix_scale_sign` (default true = the papers' method; false = the source code exactly).** In TTQ, pTTQ and EMA-pTTQ the quantizer uses
  `-w_n` but `get_grads` returns `+sum(b * grad)` for `w_n` (the TropComplique sign bug), so `w_n` moves the wrong way.
  aTTQ's quantizer is `w_p*a + w_n*b`, so negatives map to `+w_n` (its docstring and paper say `-w_n`).  With the flag
  on, the `w_n` gradient is negated (all four) and aTTQ's quantizer becomes `w_p*a - w_n*b`; nothing else changes.
  A test checks the hand-written scale gradients against autograd of the quantizer with the flag on.

Source behaviour kept (faithful reproduction, noted for the paper): EMA-pTTQ's initial quantization uses layer id 0
for every layer (layer 0's EMA state starts as a blend of all layers' statistics).  TTQ with weight normalization
stores the kernels divided by their max magnitude (still 3 values per layer), so training, checkpoints and evaluation
use the same weight; loading a state dict normalises the kernels again (a no-op for a normalised checkpoint).

### Binary methods (`cyclebnn`, `esbnn`, `fsg`)

| method | source (vendored in `third_party/`) | bits | recipe (`configs/method/<name>.yaml`, method parameters) | init |
|---|---|---|---|---|
| `cyclebnn` | fedeloper/CycleBNN @ 24bea3c: `bin_recu.py` (whole file), `cyclic_adjust_precision` of `main.py` | W1A1 | AdamW lr 1e-3, wd 1e-5, cosine to 0, no warm-up; precision 2..6 bits, gradients 8 bits, 8 cycles per run | scratch |
| `esbnn` | imfinethanks/ESBNN @ 972eecd: `bnext_rep_ops.py` (whole file) | W1A1 | AdamW lr 1e-3, wd 1e-3 / 1e-8 (4-D and `binary_conv` parameters), warm-up 5/512 of the run then cosine to 1e-7, grad-norm clip 5; `rep_beta` 2 | scratch |
| `fsg` | two-tiger/FSG @ 9559b30: `MetaQuantConv` / `MetaQuantLinear`, `MetaMultiFC` / `MetaMambaHistory`, `meta_fast_slow_gradient_generation`, `update_parameters`, `Adam`, `Function_STE` | W1A32 | the source Adam (`get_refine_gradient` + `update_parameters`) lr 1e-3, x0.1 at 0.3 / 0.6 / 0.9 of the run; meta Adam 1e-2 (fast) / 1e-3 (slow); `-meta MetaFastAndSlow -hidden 100`, history 5, Mamba d_state 16, d_conv 8, expand 100 | FP (`model.init`) |

Each method's module docstring (`methods/binary/*.py`) describes the forward / backward / update in detail.
`stats()` logs: CycleBNN the precision in effect (current, and min / mean / max over the epoch), the fraction of +1
weights per layer and the mean `alpha`; ES-BNN the temperature and, per layer, the fraction of +1 entries and of exactly
binary entries of the kernel the forward pass uses; FSG the fraction of +1 weights per layer and the epoch means of the
fast / slow meta-gradients and of the natural gradient, plus the meta-network parameter norms.

**Model mapping.**  Each method is applied to the shared target layers (first conv and classifier full precision).
* **ResNet-18 activations.**  `sign` of a ReLU output is never -1 (`torch.sign(0) = 0`), so for the two W1A1 methods
  ResNet-18's ReLUs become the source's activation: `nn.Hardtanh` (CycleBNN's ResNets) for `cyclebnn`, per-channel
  `nn.PReLU` (BNext's activation; `channels * rep_beta` wide) for `esbnn`.  torchvision applies one activation module
  twice per BasicBlock, so its two positions share the PReLU parameters.  BNext-Tiny (Hardtanh(-1.5, 1.5) in the real
  form) and FasterNet-T0 (GELU) keep theirs.  FSG binarizes weights only and keeps every activation.
* **ES-BNN network** (`methods/binary/es_mapping.py`).  `bnext_tiny`: the source's own `BNext(size="tiny",
  rep_beta=2)` (identical parameter names / shapes, checked), with the benchmark stem stride / input channels.
  ResNet-18 and FasterNet-T0: the ES rules of the source applied to the model: every target conv `C_in -> C_out`
  becomes `LearnableBias(C_in*b) -> HardSign -> HardBinaryConv(C_in*b, C_out/b) -> repeat(b^2)` (the source block
  sequence, same number of binary weights), every BatchNorm (and ResNet's PReLU) is `b` times wider, the stem output is
  repeated `b` times and the classifier reads the first `C` channels; FasterNet's partial-conv channel split is
  widened too.  The 2x2 / stride-2 patch-merging conv keeps padding 0 (`HardBinaryConv` computes `kernel // 2`).
* **CycleBNN / FSG** replace the target convs in place (same shapes); FSG's slow network gets one layer embedding per
  target layer, in module order (the source orders its embeddings conv1, fc, then the blocks).

**Deviations from the sources** (besides the shared data, batch size, epochs, AMP and layer policy):
* **Run-length proportions.**  Schedules defined in epochs or iterations follow the same fractions of `train.epochs`:
  CycleBNN's 8 precision cycles per run, ES-BNN's 5-of-512 warm-up, FSG's x0.1 at epochs 30 / 60 / 90 of 100.  The
  per-epoch schedules of ES-BNN (timm `CosineLRScheduler`, warm-up from 1e-5) and FSG become per-step schedules here
  (warm-up from 0; FSG's milestones at `ceil(fraction * epochs)`); CycleBNN steps its cosine before the optimizer step
  (step `i` uses position `i + 1`), here step `i` uses position `i`.
* **Backbones.**  The sources' own ResNets (CycleBNN: option-A shortcuts, BatchNorm1d before the classifier; FSG:
  ResNet-20/56; ES-BNN: BNext) are not used; the shared models are, mapped as above.
* **Initialisation.**  CycleBNN and ES-BNN train from scratch as their sources; ES-BNN rejects `model.init` (every body
  tensor changes shape).  The new layers use the source initialisation, the rest the shared model's.
* **Distillation.**  ES-BNN's README run distils from EfficientNet teachers with a hard-knowledge curriculum; here the
  shared KD toggle (FP teacher of the same architecture) applies to every method.  CycleBNN and FSG use plain cross
  entropy.
* **Not supported (unused by the README commands).**  CycleBNN `--clamping_tau yes`, `--warmup`; FSG's other
  meta-networks, quantizers (`BWN`) and LoRA; ES-BNN's `bnext_quant_rep_ops.py` (the multi-bit `QuantizeConv` variant,
  not used by its training script); fp16 AMP for FSG (the loss scale would reach the meta-networks; bf16 / off only).
* **FSG memory.**  `checkpoint_meta` (default on) recomputes each layer's meta-network outputs in the backward pass
  (identical values, tested).  `meta_amp` (default off) runs the meta-networks under the run's autocast.

**Source bugs** (source behaviour kept by default, opt-in fix where it changes the stated method):
* **ES-BNN temperature curriculum is a no-op.**  `train_assistant_group_amp_rep_ops.py`'s `adjust_temperature`
  checks `isinstance` against `bnext.py`'s `HardSign` / `HardBinaryConv` while the model comes from
  `bnext_rep_ops.py` (tested against the source).  The temperature stays 1, so every binary conv convolves with
  `w.clamp(-1, 1)`: real-valued weights for the whole run (the reported ES-BNext-T would be W32A1, unless trained with
  another script).  **Corrected by default:** `method.params.fix_temperature_curriculum=true` (false = the source) applies x0.9 per source epoch, scaled to the run
  (`0.9 ** (epoch * 512 / epochs)`), which reaches sign kernels below 1e-7.
* **CycleBNN weight clamping is inverted.**  `BinarizeConv2d` clamps the weights at `-EW log(2 - 2 tau)` only when
  `tau == 1`, where that bound is infinite; with `--clamping_tau yes` (`tau < 1`) it skips the clamp.  The ReCU clamp
  therefore never acts.  The README commands use `--clamping_tau no`, so the paper recipe is unaffected; not
  supported here.
* **CycleBNN train / eval activation path differs.**  Training normalises the activations per sample before the
  `num_bits` quantization (with batch ranges), evaluation quantizes the raw activations with the running ranges of the
  normalised ones.  Kept (source).  Evaluation uses the precision of the last training step: 2 bits when the run length
  is not a multiple of the 8 cycles (the source's CIFAR-10 command ends at 2 bits too).
* **FSG's ImageNet slow network** (`MambaForImageNet`, 200 weights per token) cannot run with the released gradient
  generation (its reshaping is commented out); the CIFAR one (`MetaMambaHistory`, one weight per token) is used for
  every dataset.

**FSG cost.**  The slow network is a Mamba over the flattened gradient history of each layer (`length * numel`
tokens, d_inner 100; `mamba_ssm` without the `causal_conv1d` fast path, which does not support the source's
`d_conv` 8): about 4.4 GB of fp32 activations per million tokens and step.  With per-layer checkpointing the peak is
set by the largest layer: ResNet-18 (2.36 M weights) needs `length` <= 2 on a 46 GB A40 (`length` 5 runs out of
memory), BNext-Tiny (9.4 M) only fits with `length` 1 and `meta_amp`; FasterNet-T0 (0.41 M) fits the source's 5.

**Installing `mamba_ssm`** (FSG only; the rest of the package does not need it): the source pins mamba-ssm
1.2.0.post1, whose PyPI archive has no CUDA sources.  Build it from the tag:
`git clone --branch v1.2.0.post1 https://github.com/state-spaces/mamba && cd mamba &&
MAMBA_FORCE_BUILD=TRUE pip install --no-build-isolation --no-deps .` (about 10 minutes; restricting `setup.py`'s
`-gencode` list to the local GPU, e.g. `compute_86`, shortens it).  `causal_conv1d` is not needed.

The equivalence tests (`tests/test_{cyclebnn,esbnn,fsg}_equivalence.py`) import the original modules from `./temp`:
* CycleBNN: 4 steps through 2, 3, 4 and 5 bits; exact equality of the precision, logits, the binary activations and
  weights entering each conv, all gradients (same seed for the stochastic gradient rounding) and the parameters /
  buffers after AdamW.
* ES-BNN: 3 steps of BNext-Tiny (CPU and CUDA) with the source's AdamW groups and clipping; exact equality of logits,
  all 31 binary activations, gradients, parameters, buffers.  The generic ES layer equals the source block sequence.
* FSG: 6 steps of the source training-loop body vs the method (with and without checkpointing); exact equality of the
  meta-gradients, binary / pre-quantized weights, natural gradients and parameters for the first two steps.  The
  source's own slow-network gradients differ between two identical runs (the selective-scan backward accumulates with
  atomics; checked), so its gradients and every later step are compared with rtol 1e-5.

### QC (`qc`, ours)

Source: this repository, **imported, not vendored**: `qc/structure.py` (QC format, `decompose` / `expand`),
`qc18/qcconv.py` (`QCConv2d`), `qc18/train.py` (`make_optimizers`, `lr_lambdas`, `train_loss`, `tau_at`; the first
three were extracted from `main()` by pure code motion, proven by a test that trains the pre-extraction file from git
9422175 and the current one and compares checkpoints / histories bit for bit), `qc18b/binact.py` (`BinAct`),
`qc18b/bnopt.py` (`bn_params`), `qc18b/distill.py` (`att`).  `methods/qc/`: `layer.py` (`QCConv`, the QC proof),
`wiring.py` (binary activations per model), `optim.py` (the source optimisers as one `ChainedOptimizer`),
`method.py` (stages, hooks, BatchNorm recalibration, statistics).

| stage | network | recipe (`configs/method/qc.yaml`, `QCParams`) | source |
|---|---|---|---|
| `s8kd` (`stage1_fraction` 0.5 of `train.epochs`) | every target conv -> signed QC conv (b 8, <= 2 shifts per 8x8 block, STE), FP activations | nesterov SGD lr 0.1, momentum 0.9, wd 5e-4 on FP conv / linear weights only; warmup `int(min(2, E/10) * spe)` steps then cosine over the stage (unshifted); theta: AdamW lr 1e-2, wd 0.1, cosine; KD alpha 0.5, T 4 | `qc18b/final.sh s8kd`, `qc18/train.py` |
| `bin` (the rest) | + every QC-conv input `BinAct` {0, 1} (clip STE, K 0.6, w 1, learnable thresholds from 0), pre-activation wiring | the same, fresh optimisers / schedule, continues from stage 1 | `qc18b/final_bin.sh bin` |

Every epoch, as `qc18.train.main`: tau from the tau schedule (Gibbs estimator only), hard coefficients refreshed into
`v` at the end (eval mode and checkpoints use `v`), flip rate, BatchNorm statistics recalibrated on 10k
unaugmented training images (`bn_recal_images`; a class-balanced random subset fixed by `data.split_seed`; batches of 500,
exact average) before validation.  The best
checkpoint is chosen among stage-2 epochs only.  Options (off in the final recipe): `fp_blocks` (`--fp-blocks`),
`bn_opt=adam` (`--bn-opt`), `estimator=gibbs`, `ste` shapes, `stage1_fraction=1` (QC weights only).  Experiment knobs
(defaults = the final recipe, runs unchanged): `theta_warmup_epochs` (linear warmup of theta's AdamW at the start of every
stage), `carry_state` (stage switch keeps the optimiser state and continues one cosine over all stages; a resume exactly at
the stage boundary restarts the moments), `freeze_theta_bin` / `bin_qlr_mult` (theta's LR in stage 2: 0 / x mult),
`diagnostics` (per-epoch `diag/cos_to_init`, `diag/theta_norm`, and an `epoch: -1` record, the validation of the
network before the first step, in `metrics.jsonl`; `RunDir.records()` skips it).  `stats()`:
coefficient / block occupancy (`coef_nonzero`, `coef_zero`, `block_nonzero`, `shifts_per_block`, per layer),
`flip_rate` of `v` per epoch, `qc_proof` (every layer proven QC every epoch, else the run fails), stage 2: fraction of
ones of every QC-conv input (`ones/<layer>`, mean `ones`; eval mode over the epoch's validation pass), `nonbinary_input_frac` (max over binary inputs; 0) and
`binary_inputs` (count).

**Model mapping** (`wiring.py`).  ResNet-18: the source wiring exactly (each block's binarizer `b1` reads the pre-ReLU
block input and feeds `conv1` and the shortcut conv, `b2` replaces the inner ReLU, identity path `relu(s)`, stem ReLU
moved to the first block, a ReLU before the pool).  BNext-Tiny: `BinAct` replaces the `binary_activation` (Hardtanh,
BNext's sign position) in front of every `binary_conv`, reading `move(x)`.  FasterNet-T0 (any other model): an
activation directly before a QC conv in an `nn.Sequential` (MLP GELU) is replaced by `BinAct`, otherwise `BinAct` is
inserted in front of the conv (partial conv, first MLP conv, patch merging, pre-head conv).  Every QC-conv input is
binary in all three.  `QCConv` additionally pads output channels to a multiple of b (FasterNet's 10 / 20-channel
partial convs; padded rows unused), and a QC conv whose output no BatchNorm reads (27 `fasternet_t0` convs: partial
convs, second MLP convs, pre-head conv; none in `fasternet_t0_bn`; detected by one dummy forward) becomes the
source's ConvBN unit `(QCConv, BatchNorm2d)`: the BatchNorm is the per-channel scale of the QC weight
`{-1, 0, 1} x scale`.  A bare learnable scale instead diverged in stage 2 (MNIST FasterNet-T0, SGD lr 0.1: one scale 0.74 -> 229 in 160 steps, residual stream
~100x, val 36-47 %).

**Equivalence tests** (`tests/test_qc_equivalence.py`, against `qc18` / `qc18b` on ResNet-18 with `quantize_first`,
deterministic cuDNN, exact equality): QC conv init / hard coefficients / forward / input and theta gradients
(incl. padded output channels); the stage-2 network vs `qc18b.binact.binarize(preact=1)` (logits, all 16 binary
activations, every gradient); 4 steps of the full update (KD loss, backward, SGD + AdamW, both schedules across the
warmup) in stage 1 and stage 2, fp32 and bf16, vs `qc18.train.make_optimizers` / `train_loss`; BatchNorm
recalibration vs `qc18.train.recal_bn`.  `tests/test_qc_method.py`: QC proof of every layer on all models (and
rejection of a 3-shift block), binary inputs (train and eval), `fp_blocks`, the pre-activation wiring with ReLU =
the stage-1 function, a trained network on all models, exact resume across the stage boundary.

**Deviations from the source** (besides the shared data, batch size, AMP, eager instead of `torch.compile`):
* Stage lengths are fractions of `train.epochs` (source 200 + 200); stage 2 continues from the last stage-1 weights
  (the source initialises it from the best-validation stage-1 checkpoint).
* First conv and classifier stay full precision (shared policy; the source's stem conv is QC, its input the FP image).
* The QC latents start from the FP checkpoint (`model.init`) through the source's own projection
  (`circulant_projection / std`), not from a fresh Kaiming draw; the KD teacher is the FP run of the same model.
* Non-ResNet models: the wiring, padding and added BatchNorms above.  BNext-Tiny's main optimiser is the BNext
  source's AdamW lr 1e-3, weight decay 0 (`models.bnext_tiny` in `qc.yaml`, as in `fp.yaml`): under SGD lr 0.1 its
  real-valued SE / PReLU / scale parameters diverge with QC weights too (MNIST: NaN at warmup step 25, lr 0.06).
* Not supported (unused by the final recipe): `--relax`, `--homotopy`, `--freeze-v-epoch`, `--qopt sgd/sgdeq/sphere`,
  `--qinit-k`, `--bn-sign`, unsigned mode, `--prog`, multi-bit / thermometer / cross-feedback activations, the
  QC-teacher logit term `--tkd`.

**Adding a method `foo`:**
1. Clone its source to `./temp`.
2. Vendor the quantizer / layer code verbatim into `third_party/<repo>/`, with a header.
3. Write `methods/foo.py`: a `@register`ed `Method` subclass whose `prepare` uses `replace_layers(model,
   self.target_layers(model), factory)` with the vendored layer.
4. Import it in `methods/__init__.py`.
5. Add `configs/method/foo.yaml` with the source recipe.
6. Add an equivalence test against the original module in `./temp`.

## Distillation

`distill.enabled=true` works with every method.  The training loss becomes:

`(1 - alpha) CE + alpha T^2 KL(softmax(teacher/T) || softmax(student/T))`

* The defaults are alpha 0.5 and T 4, as in this repository's QC recipe.
* The teacher is the FP checkpoint `distill.teacher`.  By default it is `<out_root>/<data>/<model>/fp_s0/checkpoints/best.pt`.
* The teacher is frozen and in eval mode, and it is not part of the student.
* Feature-level terms implement `distill.FeatureTerm` (`attach` hooks, then return a loss) and are passed to
  `Distiller`.
* Two block-level terms from this repository's QC experiments (`qc18b/distill.py`, `--fkd` / `--atkd`) are available
  to every method (`distill/features.py`; off by default, and off in QC's final recipe): `distill.feature_weight`
  (`mean_k MSE(s_k / r_k, t_k / r_k)`, `r_k = rms(t_k)`) and `distill.attention_weight` (larq_zoo attention-map
  matching), over the residual blocks `ModelSpec.blocks` (ResNet-18: 8 BasicBlocks, BNext-Tiny: 13 blocks,
  FasterNet-T0: 13 MLP blocks).  Each network's blocks are compared as they are (QC's stage-2 ResNet blocks emit
  pre-ReLU sums, the torchvision teacher's post-ReLU ones; the source compares two pre-activation networks).

## Runs

Each run writes to `<run.out_root>/<dataset>/<model>/<run.name>`.  The default `run.out_root` is `runs/qbench/` at
the repository root (git-ignored).  The default `run.name` is `<method>[_kd]_s<seed>`.  A run directory holds:

* `config.yaml`
* `meta.json`: command, git commit and dirty flag, package / CUDA / GPU versions, split sizes and digest, parameter
  count, target layers, stages, teacher
* `metrics.jsonl`: per epoch, the train loss terms and accuracy, the val loss and top-1 / top-5, the LR, the method
  stats and the throughput
* `summary.json`
* `checkpoints/{best,last}.pt`
* `eval_<split>_<ckpt>.json`

An existing directory is never overwritten.

**Resume and determinism.**
* A run resumes from the last finished epoch.
* Each epoch's sample order and augmentation depend only on (`train.seed`, epoch).
* Resume restores the model, optimizer, scheduler, scaler, method and RNG states.
* With `train.deterministic=true` (cuDNN deterministic), a resumed run reproduces the uninterrupted run bit for bit.
  This is tested, including a resume across a stage boundary.

**Mixed precision.**
* `train.amp`: `bf16` (default), `fp16` (with a GradScaler) or `off`.
* `train.channels_last` is on in the ImageNet preset.

## ImageNet throughput on this server

These numbers are for ResNet-18 FP training on one A40, batch 256, from `python -m qbench bench`.  The ImageNet copy
sits on a SATA SSD and the server has 48 logical CPUs.

| stage | setting | img/s |
|---|---|---|
| training step, data already on the GPU | channels_last, bf16 | 3,040 |
| | channels_last, fp16 | 3,530 |
| | no channels_last, bf16 | 2,290 |
| | channels_last, fp32 | 1,580 |
| data loader, files in page cache | 16 to 46 workers, pinned or not | 2,350 to 2,720 (CPU JPEG decode; within noise) |
| data loader, cold files | 32 workers | about 1,000 (random reads measured at 116 MB/s, 1,260 files/s) |
| end to end | default preset (32 workers, pinned, channels_last, bf16) | 1,450 |

The loader limits training: the dataset (113 GB) does not fit in the page cache, so most reads are cold.  One
ImageNet epoch therefore takes about 15 to 21 minutes on one GPU.  A second concurrent ImageNet run shares the same
disk and CPUs.

## Grids

`python -m qbench grid SPEC.yaml` expands a spec (`grid/spec.py`) into runs `runs/qbench/<dataset>/<model>/<method>[_kd]_s<seed>`
and schedules them (`grid/scheduler.py`):

* The FP run of every (dataset, model) goes first.  It is the KD teacher and, for the methods in `init_from_fp`, `model.init`;
  those jobs start only when it has finished.
* Each job belongs to a cost class (`rules`: the first matching rule that names one wins; the rules' `set` overrides are added to the run) that takes `slots` of a GPU (`gpu_slots` each) and
  `workers` of the global dataloader budget (`worker_budget`); it goes to the GPU with the most free slots.
* Finished runs are skipped, runs with a checkpoint resume (`train --resume`), runs without one start over, a failed run
  blocks its dependants (state in `grid_<name>_state.json`, one log per run in `grid_<name>_logs/`).  Running the command
  again retries failed runs.  The scheduler stops its jobs on SIGTERM; start it detached with `setsid nohup`.
* `python -m qbench report SPEC.yaml` writes `grid_<name>_summary.md / .csv` (best / last validation accuracy, epochs, s / epoch,
  method statistics at the best epoch; best = the trainer's `summary.json` best) and an ANOMALIES section (`report/anomalies.py`: missing / failed / non-finite runs, accuracy at chance + 2,
  a finished run without any selectable / deployable epoch, a quantized run above its FP run by more than 1 point, KD vs no KD differing by more than 15 points, an accuracy fall of more
  than 20 points between epochs of one stage, train - validation accuracy above 30 points, a ternary layer with more than 3
  values, a binary input outside {0, 1}, a failed QC proof, s / epoch above 3x the median of the same dataset and model).
