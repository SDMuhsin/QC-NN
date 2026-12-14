"""QC's optimisers and LR schedules: those of ``qc18.train.make_optimizers`` / ``qc18.train.lr_lambdas``.

* Main optimiser ``optim`` (source: nesterov SGD, momentum 0.9, lr 0.1; BNext-Tiny: AdamW 1e-3, see ``qc.yaml``):
  weight decay ``optim.weight_decay`` on the weights of the full-precision conv / linear layers (source: the dense convs
  and ``fc.weight``), none on everything else (BatchNorm, biases, BinAct thresholds).
* ``theta`` of every QC conv: AdamW, lr ``qlr``, decoupled weight decay ``qwd``.
* Optional (``bn_opt="adam"``, ``qc18b.bnopt``): BatchNorm weights / biases and BinAct thresholds leave the SGD for an
  Adam at ``bn_lr`` with the main schedule factor.
* Schedules (``qc18.train.lr_lambdas``): main (and the BN Adam) = linear warmup over
  ``int(min(warmup_epochs, epochs / 10) * steps_per_epoch)`` steps, then cosine over the whole stage (not shifted by
  the warmup); ``theta`` = the same cosine without warmup.
* Opt-in variations (defaults = the source): linear ``theta`` warmup, a constant ``theta`` LR scale (0 freezes it), the
  schedule continued over several stages (``offset`` / ``total``), the optimiser state carried across stages.

The source steps two (three) ``torch.optim`` optimisers; :class:`ChainedOptimizer` presents them to the engine as one
(shared parameter-group dicts, so LR changes and the GradScaler reach the inner optimisers).
"""
from __future__ import annotations

from collections.abc import Callable, Iterable
from typing import Any

import torch
from torch import nn

from qc18.train import lr_lambdas
from qc18b.bnopt import bn_params

from ...config import OptimConfig
from ...engine.optim import build_optimizer
from .layer import qc_layers


class ChainedOptimizer(torch.optim.Optimizer):
    """Several optimisers stepped in order, exposed as one (``param_groups`` are the inner groups themselves)."""

    def __init__(self, optimizers: list[torch.optim.Optimizer]) -> None:
        self.optimizers = optimizers
        super().__init__([group for opt in optimizers for group in opt.param_groups], {})

    def step(self, closure: Callable[[], Any] | None = None) -> None:  # type: ignore[override]
        if closure is not None:
            raise ValueError("ChainedOptimizer does not support closures")
        for opt in self.optimizers:
            opt.step()

    def state_dict(self) -> dict[str, Any]:
        return {"optimizers": [opt.state_dict() for opt in self.optimizers]}

    def load_state_dict(self, state_dict: dict[str, Any]) -> None:
        for opt, state in zip(self.optimizers, state_dict["optimizers"], strict=True):
            opt.load_state_dict(state)


def _unique(params: Iterable[nn.Parameter], exclude: set[int]) -> list[nn.Parameter]:
    out, seen = [], set(exclude)
    for p in params:
        if p.requires_grad and id(p) not in seen:
            seen.add(id(p))
            out.append(p)
    return out


def build_qc_optimizer(model: nn.Module, optim: OptimConfig, qlr: float, qwd: float, bn_opt: str,
                       bn_lr: float) -> ChainedOptimizer:
    """Main [decay, other] (source: nesterov SGD; ``optim``) (+ Adam [BN, thresholds]) + AdamW [theta]; the group
    order fixes :func:`qc_lr_lambdas`."""
    theta = [layer.theta for _, layer in qc_layers(model) if layer.theta.requires_grad]
    decay = _unique((m.weight for m in model.modules() if isinstance(m, (nn.Conv2d, nn.Linear))), set())
    claimed = {id(p) for p in theta + decay}
    bn = _unique(bn_params(model), claimed) if bn_opt == "adam" else []
    other = _unique(model.parameters(), claimed | {id(p) for p in bn})
    optimizers = [build_optimizer([{"params": decay, "weight_decay": optim.weight_decay},
                                   {"params": other, "weight_decay": 0.0}], optim)]
    if bn:
        optimizers.append(torch.optim.Adam(bn, lr=bn_lr, betas=(0.9, 0.999), weight_decay=0.0))
    optimizers.append(torch.optim.AdamW(theta, lr=qlr, weight_decay=qwd))
    return ChainedOptimizer(optimizers)


def qc_lr_lambdas(optimizer: ChainedOptimizer, epochs: int, steps_per_epoch: int, warmup_epochs: float, *,
                  theta_warmup_epochs: float = 0.0, theta_scale: float = 1.0, offset: int = 0,
                  total_epochs: int | None = None) -> list[Callable[[int], float]]:
    """Per-group LR multipliers of :func:`build_qc_optimizer`'s optimiser: the source's warmup + cosine for every group
    but the last (``theta``, cosine only).

    Opt-in (defaults give the source's schedules exactly): ``theta_warmup_epochs`` linear warmup of ``theta`` over
    ``int(theta_warmup_epochs * steps_per_epoch)`` steps; ``theta_scale`` constant factor on ``theta``'s LR;
    ``total_epochs`` / ``offset``: the cosine spans ``total_epochs`` and this stage starts ``offset`` steps into it
    (a schedule continued across stages; the warmups then act at the start of the run only).
    """
    main, cosine = lr_lambdas(total_epochs or epochs, steps_per_epoch, warmup_epochs)
    warm = int(theta_warmup_epochs * steps_per_epoch)
    theta = cosine if not warm else (lambda t: (t + 1) / warm if t < warm else cosine(t))
    if theta_scale != 1.0:
        theta = (lambda f: lambda t: theta_scale * f(t))(theta)
    shift = (lambda f: lambda t: f(t + offset)) if offset else (lambda f: f)
    return [shift(main)] * (len(optimizer.param_groups) - 1) + [shift(theta)]


def carry_optimizer_state(old: ChainedOptimizer, new: ChainedOptimizer) -> int:
    """Hand the state (momentum / Adam moments) of every parameter ``old`` and ``new`` share to ``new``; returns how
    many parameters got state (parameters new to ``new``, e.g. BinAct thresholds, start fresh)."""
    carried = 0
    for before, after in zip(old.optimizers, new.optimizers, strict=True):
        for group in after.param_groups:
            for param in group["params"]:
                if param in before.state:
                    after.state[param] = before.state[param]
                    carried += 1
    return carried
