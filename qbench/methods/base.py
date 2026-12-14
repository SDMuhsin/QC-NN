"""The :class:`Method` interface every quantization method implements.

Lifecycle, as driven by ``qbench.engine.trainer.Trainer``::

    method = MethodCls(cfg, model_spec)                  # params validated from cfg.method.params
    model = build_model(...); load model.init           # method.load_init (default: strict load, FP weights)
    for each stage s (method.stages(cfg)):
        model = method.prepare(model, s)                 # structural: swap layers for stage s
        method.on_stage_start(ctx)                       # data/weight-dependent set-up (not replayed on resume)
        optimizer = method.build_optimizer(model, stage.optim)    # from method.param_groups(...)
        scheduler = method.build_scheduler(optimizer, stage, steps_per_epoch)
        for each epoch:  on_epoch_start(ctx)
            for each step:  on_step_start(ctx); forward; loss = task loss (CE or KD) + sum(method.loss_terms(ctx, out))
                            backward; after_backward(ctx); [grad clip]; optimizer.step(); scheduler.step()
                            on_step_end(ctx)
            on_epoch_end(ctx); validation; best = a ``select_best`` stage and ``deployable(model)``;
            method.stats(model) logged; checkpoint with method.state_dict()

Methods own extra trainable modules (e.g. FSG's gradient meta-network) in ``self.modules``; the engine moves them to
the device and checkpoints them, and they can join the optimizer through :meth:`Method.param_groups`.
"""
from __future__ import annotations

import dataclasses
from dataclasses import dataclass
from typing import Any, ClassVar

import torch
from torch import nn

from ..config import Config, OptimConfig, SchedConfig, from_dict
from ..data import BatchToDevice, TrainData
from ..engine.optim import build_optimizer, build_scheduler
from ..models.registry import ModelSpec
from .layers import target_layers


@dataclass
class Stage:
    """One training stage: its own epochs, optimizer and LR schedule (a fresh optimizer starts every stage).

    ``select_best`` false: the stage trains an intermediate network (e.g. QC's FP-activation stage), whose epochs are
    never chosen as the run's best checkpoint.
    """

    name: str
    epochs: int
    optim: OptimConfig
    sched: SchedConfig
    select_best: bool = True


@dataclass
class StepOutput:
    """What a training step produced, for :meth:`Method.loss_terms`."""

    inputs: torch.Tensor
    targets: torch.Tensor
    logits: torch.Tensor


@dataclass
class TrainContext:
    """Mutable training state handed to every hook."""

    cfg: Config
    model: nn.Module
    device: torch.device
    stage_index: int = 0
    stage: Stage | None = None
    epoch: int = 0  # global epoch index over all stages
    step: int = 0  # step within the epoch
    global_step: int = 0
    steps_per_epoch: int = 0
    optimizer: torch.optim.Optimizer | None = None
    scheduler: torch.optim.lr_scheduler.LRScheduler | None = None
    data: TrainData | None = None  # the run's train / validation data (e.g. for BatchNorm recalibration)
    to_device: BatchToDevice | None = None  # moves and normalises a loader batch on the run's device


@dataclass
class NoParams:
    """Parameter set of a method without parameters."""


class Method:
    """Base class: full-precision behaviour everywhere; subclasses override what their source recipe changes."""

    name: ClassVar[str] = ""
    Params: ClassVar[type] = NoParams  # dataclass of the method-specific ``method.params``

    def __init__(self, cfg: Config, model_spec: ModelSpec) -> None:
        self.cfg = cfg
        self.model_spec = model_spec
        self.params = from_dict(self.Params, cfg.method.params, "method.params")
        self.modules = nn.ModuleDict()

    # ------------------------------------------------------------------------------------------- structure
    def stages(self) -> list[Stage]:
        """The training stages; default one stage of ``train.epochs`` with ``optim`` / ``sched``."""
        c = self.cfg
        return [Stage("main", c.train.epochs, c.optim, c.sched)]

    def target_layers(self, model: nn.Module) -> list[str]:
        """Names of the layers this method replaces, under the shared first/last-layer policy."""
        return target_layers(model, self.model_spec, self.cfg.method.quantize_first, self.cfg.method.quantize_last)

    def load_init(self, model: nn.Module, state: dict[str, torch.Tensor]) -> None:
        """Load ``model.init`` weights into the freshly built (not yet prepared) model; default strict."""
        model.load_state_dict(state)

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        """Structural transform on entering stage ``stage`` (e.g. swap ``target_layers`` for quantized layers).

        Must depend only on the config and the module structure: on resume and for evaluation it is replayed for
        stages 0..k on a freshly built model before the checkpoint is loaded.
        """
        return model

    # ------------------------------------------------------------------------------------------- optimisation
    def param_groups(self, model: nn.Module, optim: OptimConfig) -> list[dict[str, Any]]:
        """Optimizer parameter groups; default one group with all model and method parameters."""
        params = [p for p in model.parameters() if p.requires_grad]
        params += [p for p in self.modules.parameters() if p.requires_grad]
        return [{"params": params}]

    def build_optimizer(self, model: nn.Module, optim: OptimConfig) -> torch.optim.Optimizer:
        """The optimizer of one stage; default the configured optimizer over :meth:`param_groups`."""
        return build_optimizer(self.param_groups(model, optim), optim)

    def build_scheduler(self, optimizer: torch.optim.Optimizer, stage: Stage,
                        steps_per_epoch: int) -> torch.optim.lr_scheduler.LRScheduler:
        """The per-step LR schedule of one stage; default ``stage.sched`` applied to every group alike."""
        return build_scheduler(optimizer, stage.sched, steps_per_epoch, stage.epochs)

    def loss_terms(self, ctx: TrainContext, out: StepOutput) -> dict[str, torch.Tensor]:
        """Extra loss terms added to the task loss (e.g. regularisers); default none."""
        return {}

    # ------------------------------------------------------------------------------------------- hooks
    def on_stage_start(self, ctx: TrainContext) -> None:
        """Weight/data-dependent set-up when a stage actually starts (not replayed on resume)."""

    def on_epoch_start(self, ctx: TrainContext) -> None:
        """Before the first step of an epoch."""

    def on_step_start(self, ctx: TrainContext) -> None:
        """Before the forward pass (e.g. set the precision of a cyclic schedule)."""

    def after_backward(self, ctx: TrainContext) -> None:
        """After backward (gradients unscaled), before clipping and the optimizer step (e.g. rewrite gradients)."""

    def on_step_end(self, ctx: TrainContext) -> None:
        """After the optimizer and scheduler steps (e.g. update thresholds, clamp weights)."""

    def on_epoch_end(self, ctx: TrainContext) -> None:
        """After the last step of an epoch, before validation."""

    # ------------------------------------------------------------------------------------------- state / reporting
    def stats(self, model: nn.Module) -> dict[str, float]:
        """Method statistics logged every epoch (e.g. sparsity, bit-widths); default none."""
        return {}

    def evaluates_initial_state(self) -> bool:
        """Whether the run logs an epoch -1 record (validation of the network before any training step); default no."""
        return False

    def deployable(self, model: nn.Module) -> bool:
        """Whether ``model`` is the network that is deployed (quantized as the method promises); only deployable epochs
        (in a ``select_best`` stage) can be the run's best checkpoint.  Default: always."""
        return True

    def state_dict(self) -> dict[str, Any]:
        """Method state saved in every checkpoint; default the state of ``self.modules``."""
        return {"modules": self.modules.state_dict()}

    def load_state_dict(self, state: dict[str, Any]) -> None:
        """Restore :meth:`state_dict`."""
        self.modules.load_state_dict(state["modules"])

    def to(self, device: torch.device) -> Method:
        """Move method-owned modules to ``device``."""
        self.modules.to(device)
        return self

    def describe(self) -> dict[str, Any]:
        """Name and resolved params (written to the run metadata)."""
        return {"name": self.name, "params": dataclasses.asdict(self.params)}
