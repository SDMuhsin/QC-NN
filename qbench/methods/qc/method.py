"""QC (ours): quasi-cyclic structured ternary weights, then {0, 1} binary activations, trained with distillation.

Source: this repository, imported (never copied): ``qc/structure.py`` (QC format and decomposition),
``qc18/qcconv.py`` (``QCConv2d``), ``qc18/train.py`` (optimisers, LR schedules, tau schedule, KD loss, BN
recalibration protocol), ``qc18b/binact.py`` (``BinAct``, pre-activation wiring), ``qc18b/bnopt.py``.  Final recipe
(``qc18b/final.sh`` stage ``s8kd`` then ``qc18b/final_bin.sh`` stage ``bin``, 200 + 200 epochs):

1. ``s8kd``: every target conv -> ``QCConv2d`` (signed, b 8, <= 2 shifts per 8x8 block, STE), FP activations, KD.
2. ``bin``: initialised from stage 1; every QC-conv input binary, ``BinAct`` (clip STE, K 0.6, learnable thresholds
   from 0), source pre-activation wiring (``wiring.py``), the same optimiser recipe and KD, fresh schedule.

Per step: CE / KD loss (the shared ``Distiller``: ``(1 - 0.5) CE + 0.5 * 16 KL``, as ``qc18.train.train_loss``), the
source optimisers (``optim.py``).  Per epoch, as ``qc18.train.main``: tau set from the tau schedule (Gibbs estimator
only), hard coefficients refreshed into ``v`` at the end, flip rate, BatchNorm statistics recalibrated on 10k
unaugmented training images before validation; eval mode uses the stored ``v`` (the checkpoint holds the network that
was evaluated).

Deviations (forced by the benchmark; also in ``qbench/README.md``):
* stage lengths are fractions of ``train.epochs`` (source 1:1, ``stage1_fraction``); stage 2 continues from the last
  stage-1 weights (the source loads the best-validation stage-1 checkpoint);
* first conv and classifier stay full precision (the shared policy; the source's stem conv is QC too);
* the QC latents start from the FP checkpoint's weights (``model.init``) with the source's projection, not from a fresh
  Kaiming draw; the KD teacher is the FP run of the same model (source: its own dense ResNet-18);
* models other than the source's ResNet-18: output-channel padding and a BatchNorm after QC convs that had none (the
  source's ConvBN unit, ``layer.py``), the closest wiring of the binary activations (``wiring.py``);
* eager PyTorch (the source uses ``torch.compile``); the shared data pipeline / batch size / AMP.
Not supported (unused by the final recipe): ``--relax``, ``--homotopy``, ``--freeze-v-epoch``, ``--qopt sgd / sgdeq /
sphere``, ``--qinit-k``, ``--bn-sign``, unsigned mode, ``--prog``, multi-bit / thermometer / cross-feedback activations.
"""
from __future__ import annotations

import math
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from types import SimpleNamespace
from typing import Any, ClassVar

import torch
from torch import Tensor, nn
from torch.utils.data import DataLoader
from torch.utils.hooks import RemovableHandle

from qc18.train import tau_at

from ...config import Config, OptimConfig
from ...data import unaugmented_train_loader
from ...models.registry import ModelSpec
from ..base import Method, Stage, TrainContext
from ..layers import replace_layers
from ..registry import register
from .diagnostics import cosine, main_weights, theta_norm
from .layer import QCConv, convs_read_by_batchnorm, qc_layers, qc_proof, qc_unit
from .optim import build_qc_optimizer, carry_optimizer_state, qc_lr_lambdas
from .wiring import make_binact, wire_binary_inputs


@dataclass
class QCParams:
    """QC method parameters; defaults = the final recipe (``qc18b/final.sh s8kd``, ``qc18b/final_bin.sh bin``)."""

    b: int = 8  # --b: block size
    estimator: str = "ste"  # --estimator: ste | gibbs
    tau0: float = 1.0  # --tau0 / --tau1 / --tau-sched: Gibbs temperature per epoch (unused by ste)
    tau1: float = 0.1
    tau_sched: str = "geometric"
    qlr: float = 1.0e-2  # --qlr: AdamW lr of theta
    qwd: float = 0.1  # --qwd: AdamW decoupled weight decay of theta
    stage1_fraction: float = 0.5  # share of train.epochs for stage 1 (source 200 + 200); 1.0 = stage 1 only
    ste: str = "clip"  # --ste: BinAct straight-through shape (clip | approx | bussgang | stein)
    ste_width: float = 1.0  # --ste-w: window half-width w
    ste_scale: float = 0.6  # --ste-scale: K
    train_thresholds: bool = True  # --t-train
    fp_blocks: list[int] = field(default_factory=list)  # --fp-blocks: residual blocks whose QC convs keep FP inputs
    bn_opt: str = "sgd"  # --bn-opt: sgd | adam (BatchNorm + thresholds in a separate Adam, qc18b.bnopt)
    bn_lr: float = 1.0e-3  # --bn-lr
    bn_recal_images: int = 10_000  # --recal: unaugmented training images for BatchNorm recalibration (0: off)
    bn_recal_batch: int = 500  # qc18.train.recal_bn batch size
    # Opt-in experiment knobs (defaults = the source recipe, runs unchanged):
    theta_warmup_epochs: float = 0.0  # linear warmup of theta's AdamW over this many epochs at the start of every stage
    carry_state: bool = False  # stage switch: keep optimiser state and continue the LR schedules (one cosine over all stages)
    freeze_theta_bin: bool = False  # theta's LR is 0 during stage 2 (``bin``)
    bin_qlr_mult: float = 1.0  # factor on qlr during stage 2 (``bin``)
    diagnostics: bool = False  # log diag/cos_to_init and diag/theta_norm per epoch, and an epoch -1 evaluation

    def __post_init__(self) -> None:
        checks = {"estimator": self.estimator in ("ste", "gibbs"),
                  "tau_sched": self.tau_sched in ("geometric", "cosine"),
                  "stage1_fraction": 0 < self.stage1_fraction <= 1, "bn_opt": self.bn_opt in ("sgd", "adam"),
                  "ste": self.ste in ("clip", "approx", "bussgang", "stein"), "b": self.b >= 2,
                  "bn_recal": self.bn_recal_images >= 0 and self.bn_recal_batch > 0,
                  "theta_warmup_epochs": self.theta_warmup_epochs >= 0, "bin_qlr_mult": self.bin_qlr_mult >= 0}
        bad = [k for k, ok in checks.items() if not ok]
        if bad:
            raise ValueError(f"invalid QC parameter(s) {bad}: {self}")


@torch.no_grad()
def recalibrate_bn(model: nn.Module, batches: Iterable[Tensor]) -> None:
    """``qc18.train.recal_bn`` over ``batches``: BatchNorm running statistics = the exact average over the batches
    (momentum None), fp32, BatchNorm in train mode.  Every other module runs in eval mode (stochastic layers such as
    FasterNet's DropPath off; the source network has none, so it is the same there)."""
    bns = [m for m in model.modules() if isinstance(m, nn.modules.batchnorm._BatchNorm)]
    momenta = [m.momentum for m in bns]
    was_training = model.training
    for m in bns:
        m.reset_running_stats()
        m.momentum = None
    model.eval()
    for m in bns:
        m.train()
    for x in batches:
        model(x)
    for m, momentum in zip(bns, momenta):
        m.momentum = momentum
    model.train(was_training)


class InputMonitor:
    """Per QC conv, over the eval-mode forwards since the last reset (the deployed network on the validation images):
    fraction of ones and of non-{0, 1} entries of its input."""

    def __init__(self) -> None:
        self.handles: list[RemovableHandle] = []
        self.sums: dict[str, list[Tensor]] = {}
        self.counts: dict[str, int] = {}

    def attach(self, layers: list[tuple[str, QCConv]]) -> None:
        """Watch the inputs of ``layers`` (replaces any previous watch)."""
        for handle in self.handles:
            handle.remove()
        self.handles = [layer.register_forward_pre_hook(self._hook(name)) for name, layer in layers]
        self.reset()

    def _hook(self, name: str) -> Callable[[nn.Module, tuple[Tensor, ...]], None]:
        def hook(module: nn.Module, inputs: tuple[Tensor, ...]) -> None:
            if not module.training:
                x = inputs[0].detach()
                ones, other = self.sums.setdefault(name, [x.new_zeros((), dtype=torch.float64)] * 2)
                self.sums[name] = [ones + (x == 1).sum(), other + ((x != 0) & (x != 1)).sum()]
                self.counts[name] = self.counts.get(name, 0) + x.numel()
        return hook

    def reset(self) -> None:
        self.sums.clear()
        self.counts.clear()

    def fractions(self) -> dict[str, tuple[float, float]]:
        """``name -> (fraction of ones, fraction of entries not in {0, 1})`` since the last reset."""
        return {n: (float(s[0]) / self.counts[n], float(s[1]) / self.counts[n]) for n, s in self.sums.items()}


@register
class QCMethod(Method):
    """QC weights (stage ``s8kd``), then binary activations (stage ``bin``); see the module docstring."""

    name: ClassVar[str] = "qc"
    Params: ClassVar[type] = QCParams

    def __init__(self, cfg: Config, model_spec: ModelSpec) -> None:
        super().__init__(cfg, model_spec)
        self.monitor = InputMonitor()
        self.positions: list[str] = []  # names of the replaced convs (set by stage 0's ``prepare``)
        self._binary: list[str] = []  # QC convs whose inputs must be binary (stage 2)
        self._snapshot: list[Tensor] = []
        self._flip_rate = math.nan
        self._recal_loader: DataLoader | None = None
        self._stage = 0  # stage of the latest ``prepare`` (precedes that stage's optimiser / scheduler)
        self._previous_optimizer: torch.optim.Optimizer | None = None  # stage 1's, kept for ``carry_state``
        self._init_weights: Tensor | None = None  # ``diagnostics``: main weights when training starts

    # ------------------------------------------------------------------------------------------- structure
    def stages(self) -> list[Stage]:
        c, frac = self.cfg, self.params.stage1_fraction
        if frac == 1:
            return [Stage("s8kd", c.train.epochs, c.optim, c.sched)]
        if c.train.epochs < 2:
            raise ValueError("QC's two stages need train.epochs >= 2 (or method.params.stage1_fraction=1)")
        first = min(max(1, math.floor(frac * c.train.epochs)), c.train.epochs - 1)
        return [Stage("s8kd", first, c.optim, c.sched, select_best=False),
                Stage("bin", c.train.epochs - first, c.optim, c.sched)]

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        p = self.params
        self._stage = stage
        if stage == 0:
            names = self.target_layers(model)
            convs = [n for n in names if isinstance(model.get_submodule(n), nn.Conv2d)]
            if convs != names:
                raise ValueError(f"QC replaces convs only; linear targets {sorted(set(names) - set(convs))}")
            in_chans = model.get_submodule(self.model_spec.first_layer).in_channels
            with_bn = convs_read_by_batchnorm(model, names, in_chans)
            self.positions = names
            return replace_layers(model, names, lambda name, conv: qc_unit(conv, p.b, p.estimator, p.tau0,
                                                                           has_bn=name in with_bn))
        blocks = self.model_spec.blocks(model)  # before the wiring may replace the block modules
        wire_binary_inputs(model, self.positions, blocks, p.fp_blocks,
                           make_binact(p.ste, p.ste_width, p.ste_scale, p.train_thresholds))
        layers = qc_layers(model)
        fp = tuple(blocks[i] + "." for i in p.fp_blocks)
        self._binary = [n for n, _ in layers if not (fp and (n + ".").startswith(fp))]
        self.monitor.attach(layers)
        return model

    # ------------------------------------------------------------------------------------------- optimisation
    def build_optimizer(self, model: nn.Module, optim: OptimConfig) -> torch.optim.Optimizer:
        p = self.params
        optimizer = build_qc_optimizer(model, optim, p.qlr, p.qwd, p.bn_opt, p.bn_lr)
        if self._previous_optimizer is not None and self._stage > 0:
            carry_optimizer_state(self._previous_optimizer, optimizer)
        self._previous_optimizer = None
        return optimizer

    def build_scheduler(self, optimizer: torch.optim.Optimizer, stage: Stage,
                        steps_per_epoch: int) -> torch.optim.lr_scheduler.LRScheduler:
        if stage.sched.name != "cosine" or stage.sched.min_lr != 0:
            raise ValueError("QC uses the source's warmup + cosine-to-0 schedule (sched.name=cosine, min_lr=0)")
        p, stages = self.params, self.stages()
        binary = self._stage > 0  # stage 2 (``bin``)
        scale = 0.0 if binary and p.freeze_theta_bin else p.bin_qlr_mult if binary else 1.0
        kwargs = {"theta_warmup_epochs": p.theta_warmup_epochs, "theta_scale": scale}
        if p.carry_state:  # one schedule over all stages
            kwargs |= {"offset": sum(s.epochs for s in stages[: self._stage]) * steps_per_epoch,
                       "total_epochs": sum(s.epochs for s in stages)}
        return torch.optim.lr_scheduler.LambdaLR(
            optimizer, qc_lr_lambdas(optimizer, stage.epochs, steps_per_epoch, stage.sched.warmup_epochs, **kwargs))

    # ------------------------------------------------------------------------------------------- hooks
    def on_stage_start(self, ctx: TrainContext) -> None:
        if self.params.diagnostics and ctx.stage_index == 0:
            self._init_weights = main_weights(ctx.model)

    def on_epoch_start(self, ctx: TrainContext) -> None:
        p, layers = self.params, qc_layers(ctx.model)
        first = sum(s.epochs for s in self.stages()[: ctx.stage_index])
        schedule = SimpleNamespace(epochs=ctx.stage.epochs, tau_sched=p.tau_sched, tau0=p.tau0, tau1=p.tau1)
        tau = tau_at(schedule, ctx.epoch - first)
        for _, layer in layers:
            layer.tau.fill_(tau)
        self._snapshot = [layer.v.clone() for _, layer in layers]

    def on_epoch_end(self, ctx: TrainContext) -> None:
        if self.params.carry_state and ctx.stage_index == 0:
            self._previous_optimizer = ctx.optimizer
        layers = [layer for _, layer in qc_layers(ctx.model)]
        for layer in layers:
            layer.refresh()
        changed = sum(int((layer.v != prev).any(-1).sum()) for layer, prev in zip(layers, self._snapshot))
        self._flip_rate = changed / sum(prev.shape[0] * prev.shape[1] for prev in self._snapshot)
        if self.params.bn_recal_images:
            recalibrate_bn(ctx.model, (ctx.to_device(batch)[0] for batch in self._recal_batches(ctx)))
        self.monitor.reset()  # the validation pass that follows (eval mode) is what ``stats`` reports

    def _recal_batches(self, ctx: TrainContext) -> DataLoader:
        if self._recal_loader is None:
            p = self.params
            self._recal_loader = unaugmented_train_loader(ctx.data, ctx.cfg.data, p.bn_recal_images, p.bn_recal_batch)
        return self._recal_loader

    # ------------------------------------------------------------------------------------------- reporting
    def evaluates_initial_state(self) -> bool:
        return self.params.diagnostics

    def state_dict(self) -> dict[str, Any]:
        state = super().state_dict()
        if self._init_weights is not None:
            state["init_weights"] = self._init_weights
        return state

    def load_state_dict(self, state: dict[str, Any]) -> None:
        super().load_state_dict(state)
        self._init_weights = state.get("init_weights")

    @torch.no_grad()
    def stats(self, model: nn.Module) -> dict[str, float]:
        """QC coefficient / block occupancy, flip rate of ``v``, QC proof; stage 2: ones fraction per QC-conv input
        and the fraction of entries outside {0, 1} (must be 0 for every binary input), measured in eval mode over the
        epoch's validation pass (the deployed network, clean data)."""
        out: dict[str, float] = {"flip_rate": self._flip_rate}
        coefs = nonzero = blocks = used_blocks = 0
        for name, layer in qc_layers(model):
            proof = qc_proof(layer)  # raises if the layer is not QC
            coefs, nonzero = coefs + proof["coefs"], nonzero + proof["nonzero_coefs"]
            blocks, used_blocks = blocks + proof["blocks"], used_blocks + proof["nonzero_blocks"]
            out[f"coef_nonzero/{name}"] = proof["nonzero_coefs"] / proof["coefs"]
        out.update({"coef_nonzero": nonzero / coefs, "coef_zero": 1 - nonzero / coefs,
                    "block_nonzero": used_blocks / blocks, "shifts_per_block": nonzero / blocks, "qc_proof": 1.0})
        if self.params.diagnostics and self._init_weights is not None:
            out["diag/cos_to_init"] = cosine(main_weights(model), self._init_weights)
            out["diag/theta_norm"] = theta_norm(model)
        fractions = self.monitor.fractions()
        if fractions:
            for name, (ones, _) in fractions.items():
                out[f"ones/{name}"] = ones
            binary = [fractions[n] for n in self._binary if n in fractions]
            out["ones"] = sum(f[0] for f in binary) / max(1, len(binary))
            out["nonbinary_input_frac"] = max((f[1] for f in binary), default=0.0)
            out["binary_inputs"] = float(len(binary))
        return out
