"""FSG (Chen et al., AAAI 2025, "Fast and Slow Gradient Approximation for Binary Neural Network Optimization") as in the
FSG repository (``meta-quantize.py -q dorefa -bw 1 -o adam -meta MetaFastAndSlow -hidden 100 -lr 1e-3``).

Binary weights, full-precision activations (W1A32: the source's ``global_var.a32 = True``).  Every target layer
becomes the source's ``MetaQuantConv`` / ``MetaQuantLinear`` (vendored verbatim): DoReFa 1-bit weights
``2 * round(tanh(W') / max|tanh(W')| / 2 + 1 / 2) - 1`` of the look-ahead weights
``W' = W - lr * (alpha * slow + (1 - alpha) * calibration * fast)``, where, per layer and step,

* ``fast = g * MLP(w_pre)``: the fast meta-network (``MetaMultiFC``, hidden 100) applied element-wise to the previous
  step's pre-quantized weights, times the previous step's gradient ``g`` with respect to the binary weights;
* ``slow = Mamba([layer embedding, g_{t-length+1}, ..., g_t])``: the slow meta-network (``MetaMambaHistory``, a Mamba
  over the flattened gradient history of the layer, the last ``length`` = 5 steps).

Both meta-networks sit in the forward graph and are trained by the task loss (Adam, lr 1e-2 fast / 1e-3 slow).  The
network itself is updated with the source's ``Adam.get_refine_gradient`` + ``update_parameters`` (an Adam step whose
epsilon is added before the bias correction); the gradient of each binary layer's weights is replaced by
``calibration * fast`` (``calibration`` = d DoReFa pre-quantizer / dW) before that.  The very first step of a run only
records gradients (no meta-gradient exists yet, no parameter moves), as in the source.  ``meta_fast_slow_gradient_
generation`` and ``update_parameters`` are the vendored source functions.

Source recipe: initialised from the full-precision model; Adam (``get_refine_gradient``), lr 1e-3 x0.1 every 30 of 100
epochs (``-ad 30 -n 100``; here at the same fractions 0.3 / 0.6 / 0.9 of ``train.epochs``), no weight decay, batch
128, cross entropy.

Memory: the slow network runs over ``length * numel`` tokens per layer (d_inner 100), about 4.4 GB of fp32 activations
per million tokens (``mamba_ssm`` without ``causal_conv1d``, which does not support the source's ``d_conv`` 8).
``checkpoint_meta`` (default on) recomputes each layer's meta-network outputs in the backward pass instead of storing
them (identical values); the peak is then set by the largest layer.  ``meta_amp`` runs the meta-networks under the
run's autocast (``train.amp``) to halve that memory (off = fp32, as the source).
"""
from __future__ import annotations

import dataclasses
import math
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

import torch
from torch import nn
from torch.utils.checkpoint import checkpoint

from ...config import OptimConfig
from ...engine.amp import autocast
from ...third_party.fsg.adam import Adam
from ...third_party.fsg.helpers import LayerTable, meta_fast_slow_gradient_generation, update_parameters
from ...third_party.fsg.meta_quantized_module import MetaQuantConv, MetaQuantLinear
from ...third_party.fsg.quantize import Function_STE
from ..base import Method, Stage, TrainContext
from ..layers import replace_layers
from ..registry import register

QUANTIZER = "dorefa"  # the source's ``-q dorefa`` (README); the forward quantizer of every meta-quantized layer


class _MetaStep:
    """Feeds the meta-gradients and learning rate the method set for this step (training only) to the source forward,
    as the source network's forward does; evaluation passes none (the source's ``test``)."""

    step_meta: tuple[Any, Any, float] | None = None  # (fast, slow, lr) for the next training forward

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        meta, slow, lr = self.step_meta if self.training and self.step_meta else (None, None, 1e-3)
        return super().forward(x, QUANTIZER, meta, slow, lr)


class FSGConv(_MetaStep, MetaQuantConv):
    """``MetaQuantConv`` initialised with the conv's weights."""

    def __init__(self, conv: nn.Conv2d, bit_w: int, alpha: float) -> None:
        if conv.kernel_size[0] != conv.kernel_size[1]:
            raise ValueError(f"{conv}: the source layer has square kernels only")
        super().__init__(conv.in_channels, conv.out_channels, conv.kernel_size[0], conv.stride, conv.padding,
                         conv.dilation, conv.groups, conv.bias is not None, bit_w, alpha=alpha)
        _copy_parameters(conv, self)


class FSGLinear(_MetaStep, MetaQuantLinear):
    """``MetaQuantLinear`` initialised with the linear layer's weights."""

    def __init__(self, linear: nn.Linear, bit_w: int, alpha: float) -> None:
        super().__init__(linear.in_features, linear.out_features, linear.bias is not None, bit_w, alpha=alpha)
        _copy_parameters(linear, self)


FSGLayer = FSGConv | FSGLinear


def _copy_parameters(source: nn.Module, target: nn.Module) -> None:
    target.weight.data.copy_(source.weight.data)
    if source.bias is not None:
        target.bias.data.copy_(source.bias.data)


def _make_layer(layer: nn.Module, bit_w: int, alpha: float) -> FSGLayer:
    if isinstance(layer, nn.Conv2d):
        return FSGConv(layer, bit_w, alpha)
    if isinstance(layer, nn.Linear):
        return FSGLinear(layer, bit_w, alpha)
    raise TypeError(f"FSG quantizes conv / linear layers, got {type(layer).__name__}")


class FSGOptimizer(Adam):
    """The source's network update: ``get_refine_gradient()`` then ``update_parameters(net, lr)``."""

    def __init__(self, model: nn.Module, lr: float) -> None:
        super().__init__(model.parameters(), lr=lr)
        self._net = model

    def step(self, closure: Callable[[], Any] | None = None) -> None:
        self.get_refine_gradient()
        update_parameters(self._net, lr=self.param_groups[0]["lr"])


@dataclass
class FSGParams:
    """The source's ``-bw``, ``-hidden``, ``-nonlinear``, ``--alpha``, ``--length``, Mamba sizes, meta LRs."""

    bit_w: int = 1
    hidden_size: int = 100
    meta_nonlinear: str = ""  # "" = the source's None (linear MLP)
    alpha: float = 0.9
    length: int = 5
    d_state: int = 16
    d_conv: int = 8
    expand: int = 100
    fast_lr: float = 1e-2
    slow_lr: float = 1e-3
    meta_weight_decay: float = 0.0
    lr_decay_fractions: list[float] = field(default_factory=lambda: [0.3, 0.6, 0.9])  # -ad 30 of -n 100
    checkpoint_meta: bool = True
    meta_amp: bool = False


@register
class FSG(Method):
    """Binary weights trained with fast (MLP) and slow (Mamba) meta-network gradient approximation."""

    name = "fsg"
    Params = FSGParams

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        if self.cfg.train.amp == "fp16":
            raise ValueError("FSG: fp16 loss scaling would reach the meta-networks unscaled; use train.amp=bf16 or off")
        self._device = torch.device("cpu")
        self._layers: list[tuple[str, FSGLayer]] = []
        self._meta_optimizers: dict[str, torch.optim.Optimizer] = {}
        self.history: dict[str, torch.Tensor] = {}  # the source's history_grad
        self.started = False  # a natural gradient exists (every step but the run's first)
        self._fast: dict[str, tuple] = {}
        self._sums: dict[str, torch.Tensor] = {}

    # ------------------------------------------------------------------------------------------- structure
    def stages(self) -> list[Stage]:
        c = self.cfg
        milestones = [math.ceil(f * c.train.epochs) for f in self.params.lr_decay_fractions]
        sched = dataclasses.replace(c.sched, name="step", milestones=milestones, gamma=0.1)
        return [Stage("main", c.train.epochs, c.optim, sched)]

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        from ...third_party.fsg.meta_network import MetaMambaHistory, MetaMultiFC  # noqa: PLC0415  (needs mamba_ssm)

        p = self.params
        names = self.target_layers(model)
        replace_layers(model, names, lambda name, layer: _make_layer(layer, p.bit_w, p.alpha))
        self._layers = [(name, model.get_submodule(name)) for name in names]
        slow = MetaMambaHistory(num_layers=len(names), d_model=1, d_state=p.d_state, d_conv=p.d_conv, expand=p.expand)
        fast = MetaMultiFC(hidden_size=p.hidden_size, use_nonlinear=p.meta_nonlinear or None)
        self.modules = nn.ModuleDict({"slow": slow, "fast": fast}).to(self._device)
        self._meta_optimizers = {
            "slow": torch.optim.Adam(slow.parameters(), lr=p.slow_lr, weight_decay=p.meta_weight_decay),
            "fast": torch.optim.Adam(fast.parameters(), lr=p.fast_lr, weight_decay=p.meta_weight_decay)}
        self.history, self.started = {}, False
        return model

    # ------------------------------------------------------------------------------------------- optimisation
    def param_groups(self, model: nn.Module, optim: OptimConfig) -> list[dict[str, Any]]:
        return [{"params": list(model.parameters())}]

    def build_optimizer(self, model: nn.Module, optim: OptimConfig) -> torch.optim.Optimizer:
        if optim.name != "adam" or optim.weight_decay != 0:
            raise ValueError("FSG updates the network with the source's Adam (optim.name=adam, weight_decay=0)")
        return FSGOptimizer(model, optim.lr)

    def _meta_callable(self, net: nn.Module) -> Callable[..., torch.Tensor]:
        if not self.params.checkpoint_meta:
            return net
        return lambda *args: checkpoint(net, *args, use_reentrant=False)

    def on_step_start(self, ctx: TrainContext) -> None:
        for optimizer in self._meta_optimizers.values():
            optimizer.zero_grad()
        if not self.started:
            return
        for _, layer in self._layers:  # channels_last weights give channels_last tensors; the source ``view``s them flat
            layer.quantized_grads = layer.quantized_grads.contiguous()
            layer.pre_quantized_weight = layer.pre_quantized_weight.contiguous()
        table = LayerTable([[name, name] for name, _ in self._layers], ctx.model)
        with autocast(self.cfg.train.amp if self.params.meta_amp else "off", ctx.device):
            fast, slow, self.history, _ = meta_fast_slow_gradient_generation(
                self._meta_callable(self.modules["fast"]), self._meta_callable(self.modules["slow"]), table,
                "MetaFastAndSlow", self.history, False, {}, length=self.params.length)
        lr = ctx.optimizer.param_groups[0]["lr"]
        for name, layer in self._layers:
            layer.step_meta = (fast[name], slow[name], lr)
        self._fast = fast
        self._accumulate(fast, slow)

    def after_backward(self, ctx: TrainContext) -> None:
        for optimizer in self._meta_optimizers.values():
            optimizer.step()
        if not self.started:  # the source's first step: gradients recorded, nothing is updated
            for p in ctx.model.parameters():
                p.grad = None
            self.started = True
            return
        for name, layer in self._layers:
            layer.weight.grad.data = layer.calibration * self._fast[name][1].data

    # ------------------------------------------------------------------------------------------- state / reporting
    def to(self, device: torch.device) -> FSG:
        self._device = device
        return super().to(device)

    def state_dict(self) -> dict[str, Any]:
        layers = {name: (layer.quantized_grads, layer.pre_quantized_weight) for name, layer in self._layers}
        return {"modules": self.modules.state_dict(), "started": self.started, "history": dict(self.history),
                "layers": layers, "meta_optimizers": {k: o.state_dict() for k, o in self._meta_optimizers.items()}}

    def load_state_dict(self, state: dict[str, Any]) -> None:
        self.modules.load_state_dict(state["modules"])
        self.started = state["started"]
        self.history = {k: v.to(self._device) for k, v in state["history"].items()}
        for name, layer in self._layers:
            grads, weight = state["layers"][name]
            layer.quantized_grads = None if grads is None else grads.to(self._device)
            layer.pre_quantized_weight = None if weight is None else weight.to(self._device)
        for key, optimizer in self._meta_optimizers.items():
            optimizer.load_state_dict(state["meta_optimizers"][key])

    @torch.no_grad()
    def _accumulate(self, fast: dict[str, tuple], slow: dict[str, tuple]) -> None:
        terms = {"fast_abs": [v[1] for v in fast.values()], "slow_abs": [v[1] for v in slow.values()],
                 "natural_abs": [layer.quantized_grads for _, layer in self._layers]}
        for key, tensors in terms.items():
            self._sums[key] = self._sums.get(key, 0) + torch.stack([t.abs().mean() for t in tensors]).mean()
        self._sums["n"] = self._sums.get("n", 0) + 1

    def on_epoch_start(self, ctx: TrainContext) -> None:
        self._sums = {}

    @torch.no_grad()
    def stats(self, model: nn.Module) -> dict[str, float]:
        """Fraction of +1 binary weights per layer and overall; epoch means of |fast|, |slow| and |natural| grads."""
        out: dict[str, float] = {}
        positive = total = 0
        for name, layer in self._layers:
            binary = _binary_weight(layer)
            out[f"plus_one/{name}"] = float((binary > 0).float().mean())
            positive += int((binary > 0).sum())
            total += binary.numel()
        out["plus_one"] = positive / total
        n = self._sums.get("n", 0)
        out.update({f"meta/{k}": float(v) / n for k, v in self._sums.items() if k != "n"} if n else {})
        out.update({f"meta/{k}_param_norm": float(torch.cat([q.flatten() for q in net.parameters()]).norm())
                    for k, net in self.modules.items()})
        return out


def _binary_weight(layer: FSGLayer) -> torch.Tensor:
    """The layer's binary weights at evaluation (DoReFa of ``W``, the source's forward without meta-gradient)."""
    temp = torch.tanh(layer.weight)
    pre = temp / temp.abs().max() * 0.5 + 0.5
    return 2 * Function_STE.apply(pre, layer.bitW) - 1
