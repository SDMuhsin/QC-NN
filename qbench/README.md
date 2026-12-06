# qbench: binary / ternary / QC quantization benchmark

Image classification on MNIST, CIFAR-10, CIFAR-100 and ImageNet-1k with ResNet-18, BNext-Tiny and FasterNet-T0.
Every quantization method plugs in through one interface (`qbench.methods.Method`).  The fairness knobs are shared
by all methods: data, splits, augmentation, epochs, model, init checkpoint, the first/last-layer policy and
distillation.  Implemented so far: `fp` (full precision; baseline and KD teacher).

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
| `models/` | model registry (`resnet18`, `bnext_tiny`, `fasternet_t0`) and thin wrappers around the sources |
| `third_party/` | vendored source files, verbatim, with origin / commit / license headers |
| `methods/` | `Method` interface (`base.py`), layer policy (`layers.py`), registry, `fp.py` |
| `distill/` | KD loss, frozen teacher loading, `Distiller` (with a feature-term hook) |
| `engine/` | trainer, evaluation, optimizers / schedules, AMP, seeding, checkpoints, final evaluation |
| `results/` | run directory layout, provenance (git, environment) |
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
| `stages()` | list of `Stage(name, epochs, optim, sched)`; each stage gets a fresh optimizer / schedule |
| `prepare(model, stage)` | structural change when entering a stage (swap `target_layers(model)` for quantized layers); must be replayable (resume / eval) |
| `load_init(model, state)` | how `model.init` weights are loaded (default: strict, into the unprepared FP model) |
| `on_stage_start(ctx)` | weight- or data-dependent set-up when a stage really starts (e.g. thresholds from FP weights) |
| `param_groups(model, optim)`, `build_optimizer(...)` | the method's own optimizer / parameter groups (e.g. separate LR for scales) |
| `on_epoch_start`, `on_step_start`, `after_backward`, `on_step_end`, `on_epoch_end` | per-epoch / per-step hooks (precision schedules, gradient rewriting, threshold updates, clamps) |
| `loss_terms(ctx, out)` | extra loss terms, logged as `loss_<name>` |
| `stats(model)` | per-epoch statistics (sparsity, bit-widths, ...) in `metrics.jsonl` |
| `state_dict()` / `load_state_dict()`, `self.modules` | method state in checkpoints; method-owned networks (e.g. a meta-network) |

The method's recipe (optimizer, LR, schedule, epochs) goes in `configs/method/<name>.yaml`.

**`fp` recipe.**
* SGD with momentum 0.9, LR 0.1 and a cosine schedule.  Weight decay is 5e-4 (1e-4 on ImageNet).
* Real-valued BNext diverges under SGD at LR 0.1 (NaN within 15 steps, also in fp32).  It therefore uses the BNext
  source optimizer instead: AdamW, LR 1e-3, weight decay 0.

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
