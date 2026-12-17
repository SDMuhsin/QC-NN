"""The benchmark's nine arms (``qbench.methods``: fp, qc_a32, qc, ttq, attq, pttq, ema_pttq, esbnn, cyclebnn) applied to
PlainUSR-M x4, imported and driven through their own lifecycle (``prepare`` / ``build_optimizer`` / hooks), never copied.
``qc_a32`` is qbench's qc with ``stage1_fraction=1`` (QC weights, full-precision activations).

Coverage: the 25 body convs (``block*``) are quantized; the head conv and the tail (upsampler) conv stay full
precision.  esbnn, cyclebnn and qc binarize the inputs of the 25 body convs through their own qbench wiring; fp, qc_a32
and the four ternary arms (ttq, attq, pttq, ema_pttq) have no activation quantizer.

SR deviations from the CIFAR classification recipes (the method parameters themselves are those of the
``r18_c10_e50`` final lines):

* optimizer: Adam, the SR standard, for every method (lr, weight decay 0, warmup in iterations, cosine, L1 loss); the
  classification lr / weight decay of the lines are not used;
* no distillation (esbnn, cyclebnn and qc used a teacher on CIFAR);
* a qbench "epoch" is a chunk of ``chunk`` iterations (the unit of the stage lengths, LR schedule, cyclic / temperature
  curricula, QC's per-epoch refresh and BatchNorm recalibration);
* ``qc`` / ``qc_a32``: qbench's wiring puts a BatchNorm behind every QC conv that has none
  (``qbench.methods.qc.layer.qc_unit``); :class:`SRQC` folds the fp bias and the least-squares scale into it at
  conversion.  BatchNorm recalibration draws unaugmented DIV2K LR patches instead of classification images;
* ``ttq`` / ``attq`` / ``pttq`` / ``ema_pttq``: PlainUSR has no BatchNorm, so each body conv is followed by a trainable
  per-channel affine initialised like QC's (:class:`SRTernary`, the same ``strip_biases`` / ``fold_scale_bias`` helpers);
* ``esbnn``: its expand-and-shrink rules for PlainUSR (``SRESBNN``): the head output's feature channels are repeated
  ``rep_beta`` times (the 3 image channels that carry the global skip stay), every block slices ``rep_beta`` times as
  many channels, the tail sees the first ``n_feat`` feature channels plus the image channels; body convs are bias-free
  ES binary convs (the source blocks have no conv bias; the ``LearnableBias`` is the bias);
* ``esbnn`` / ``cyclebnn``: their source networks follow every binary conv with a BatchNorm and PlainUSR has none, so
  each body conv is followed by one (:class:`SRBatchNorm`, bias-free conv); without it the binary conv outputs grow
  with the fan-in and the attention gates close (dead body).

The learning rates were ranked by ``srbench.lr_probe`` with the from-fp arms initialised from the earlier fp checkpoint
``runs/srbench/fp/final.pt``; the main runs initialise from ``runs/srbench/main/fp/final.pt``.  qc's BatchNorm
recalibration and esbnn's own weight decay, gradient clip and widths are intrinsic to those methods.

Known deviations, kept as they are:

* esbnn keeps its own parameter groups with weight decay 1e-3 / 1e-8 (the other arms use weight decay 0) and gradient
  clipping at norm 5 (``GRAD_CLIP``);
* the ternary layers (ttq, attq, pttq, ema_pttq) keep a non-trained ``inner`` copy of the fp conv next to the latent
  weights, so their reported parameter count is inflated; it is excluded from the optimizer;
* qc's stage hooks (tau schedule, ``refresh``, BatchNorm recalibration) fire per ``chunk`` of 1000 iterations, not per
  step.
"""
from __future__ import annotations

from collections.abc import Callable
from functools import lru_cache
from typing import Any

import numpy as np
import torch
from torch import nn

import qbench.methods  # noqa: F401  (registers the methods)
from qbench.config import Config, OptimConfig, from_dict
from qbench.methods.base import Method
from qbench.methods.binary.es_mapping import ESBinaryConv
from qbench.methods.binary.cyclebnn import CycleBNN
from qbench.methods.binary.esbnn import ESBNN
from qbench.methods.layers import replace_layers
from qbench.methods.qc.method import QCMethod
from qbench.methods.registry import METHODS
from qbench.methods.ternary.method import TernaryMethod
from qbench.models.registry import ModelSpec

from .data import sample_batch
from .model import PlainUSR, SoftPooling2D

# Parameters of the r18_c10_e50 final lines (everything under method.params), per arm.
PARAMS: dict[str, dict[str, Any]] = {
    "fp": {},
    "qc_a32": {"qlr": 0.01331, "qwd": 0.1867, "ste_scale": 0.5785, "stage1_fraction": 1},   # QC weights, fp activations
    "qc": {"qlr": 0.01931, "qwd": 0.05113, "ste_scale": 0.5948},
    "ttq": {"t": 0.2305},
    "attq": {"t_min": -1.36, "t_max": 0.995},
    "pttq": {"k": 2.264, "alpha": 9568.0},
    "ema_pttq": {"k": 1.258, "beta": 0.8668},
    "esbnn": {"weight_decay_other": 0.001045, "temperature_decay": 0.8811},
    "cyclebnn": {},
}
QBENCH_METHOD = {"qc_a32": "qc"}                              # arm -> qbench method name (default: the arm's own name)
FROM_FP = ("qc_a32", "qc", "ttq", "attq", "pttq", "ema_pttq")  # initialised from the fp run (model.init in the lines)
FROM_SCRATCH = ("fp", "esbnn", "cyclebnn")                    # trained from scratch (no model.init in the lines)
ARMS = ("fp",) + FROM_FP + ("esbnn", "cyclebnn")
GRAD_CLIP = {"esbnn": 5.0}                                    # train.grad_clip of the esbnn preset


def sr_spec() -> ModelSpec:
    """PlainUSR: first layer ``head``, last layer ``tail.0``, body = every conv of a ``block*``."""
    return ModelSpec("plainusr", lambda *_: PlainUSR(), "head", "tail.0",
                     is_body_layer=lambda name, module: name.startswith("block") and isinstance(module, nn.Conv2d))


class StableSoftPooling2D(nn.Module):
    """``SoftPooling2D`` (``sum(e^x x) / sum(e^x)`` per window) with the window maximum subtracted before ``exp``.

    The result is the same function (the shift cancels in the ratio); the plain form overflows to inf / NaN as soon as
    a quantized body conv feeds activations above ~88 (measured: every method converted from the fp weights gives NaN
    in the first forward otherwise)."""

    def __init__(self, kernel_size: int, stride: int) -> None:
        super().__init__()
        self.kernel_size, self.stride = kernel_size, stride

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        b, c, h, w = x.shape
        k = self.kernel_size
        u = torch.nn.functional.unfold(x, k, stride=self.stride).view(b, c, k * k, -1)
        e = torch.exp(u - u.amax(2, keepdim=True))
        out = (e * u).sum(2) / e.sum(2)
        return out.view(b, c, (h - k) // self.stride + 1, (w - k) // self.stride + 1)


def stabilize_softpool(model: nn.Module) -> nn.Module:
    """Swap every ``SoftPooling2D`` of ``model`` for :class:`StableSoftPooling2D` (in place)."""
    for name, m in [(n, m) for n, m in model.named_modules() if isinstance(m, SoftPooling2D)]:
        model.set_submodule(name, StableSoftPooling2D(m.avgpool.kernel_size, m.avgpool.stride))
    return model


def _bare(conv: nn.Conv2d, copy_weight: bool = False) -> nn.Conv2d:
    """A bias-free conv of the same geometry (and weight if ``copy_weight``) on the same device."""
    bare = nn.Conv2d(conv.in_channels, conv.out_channels, conv.kernel_size, conv.stride, conv.padding, bias=False,
                     device=conv.weight.device)
    if copy_weight:
        bare.weight.data.copy_(conv.weight.detach())
    return bare


@torch.no_grad()
def ls_scale(weight: torch.Tensor, q: torch.Tensor) -> torch.Tensor:
    """Per-output-row least-squares scale ``s_r = <W_r, Q_r> / max(<Q_r, Q_r>, 1.0)`` of ``q`` that fits ``weight``.

    The denominator is clamped at 1.0, so an all-zero row of ``q`` gets scale 0 instead of a division by zero."""
    w, q = weight.detach().float().flatten(1), q.detach().float().flatten(1)
    return (w * q).sum(1) / (q * q).sum(1).clamp(min=1.0)


def strip_biases(model: nn.Module, names: list[str]) -> dict[str, tuple[torch.Tensor, torch.Tensor]]:
    """Replace the convs ``names`` of ``model`` by bias-free copies; returns ``{name: (fp weight, fp bias)}`` (zeros if none).

    The first half of the function-preserving start shared by :class:`SRQC` and :class:`SRTernary`."""
    folded = {}
    for n in names:
        conv = model.get_submodule(n)
        bias = conv.bias.detach().clone() if conv.bias is not None else torch.zeros(conv.weight.shape[0],
                                                                                    device=conv.weight.device)
        folded[n] = (conv.weight.detach().clone(), bias)
    replace_layers(model, names, lambda name, conv: _bare(conv, copy_weight=True))
    return folded


@torch.no_grad()
def fold_scale_bias(scale: torch.Tensor, shift: torch.Tensor, weight: torch.Tensor, q: torch.Tensor,
                    bias: torch.Tensor) -> None:
    """The second half: ``scale`` := least-squares scale of ``q`` against the fp ``weight``, ``shift`` := the fp ``bias``."""
    scale.copy_(ls_scale(weight, q))
    shift.copy_(bias)


def append_unit(model: nn.Module, names: list[str], make: Callable[[str, nn.Module], nn.Module]) -> None:
    """Replace each layer in ``names`` by ``Sequential(layer, make(name, layer))`` (in place)."""
    replace_layers(model, names, lambda name, layer: nn.Sequential(layer, make(name, layer)))


class ChannelAffine(nn.Module):
    """Trainable per-channel ``x * gamma + beta`` (no normalization) behind a ternary body conv."""

    def __init__(self, channels: int, device: torch.device) -> None:
        super().__init__()
        self.weight = nn.Parameter(torch.ones(channels, device=device))
        self.bias = nn.Parameter(torch.zeros(channels, device=device))

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return x * self.weight[None, :, None, None] + self.bias[None, :, None, None]


class SRTernary:
    """Mixin for the four ternary arms (``sr_ternary``): the SR counterpart of :class:`SRQC`'s function-preserving start.

    PlainUSR has no BatchNorm, and the ternary quantizers start with scales (1, 1), so the quantized body weights are
    several times the fp ones and the activations explode.  Every body conv becomes ``Sequential(TernaryLayer,
    ChannelAffine)`` with a bias-free ternary conv; at stage start (after the method's first quantization and its own
    pre-forward weight transform, i.e. the weight its training forward uses: for ttq the kernel divided by ``max|q|``)
    ``gamma = ls_scale(W, q)`` and ``beta`` = the fp bias, so the unit equals ``gamma * conv(x, q) + bias``.  Like
    SRQC's BatchNorm affine, gamma and beta are ordinary trainable parameters (the optimizer's backbone group, Adam at
    ``optim.lr``); unlike it, no batch statistics are involved, so the start also holds in train mode.
    """

    _folded: dict[str, tuple[torch.Tensor, torch.Tensor]]

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        names = self.target_layers(model)
        self._folded = strip_biases(model, names)
        model = super().prepare(model, stage)
        append_unit(model, names, lambda n, layer: ChannelAffine(layer.weight_fp.shape[0], layer.weight_fp.device))
        return model

    def on_stage_start(self, ctx: Any) -> None:
        super().on_stage_start(ctx)                    # first quantization of every layer
        self.on_step_start(ctx)                        # the method's pre-forward weight transform (ttq: / max|q|)
        for n, (weight, bias) in self._folded.items():
            layer, affine = ctx.model.get_submodule(n)
            fold_scale_bias(affine.weight.data, affine.bias.data, weight, layer.inner.weight, bias)


@lru_cache(maxsize=None)
def sr_ternary(cls: type[TernaryMethod]) -> type[TernaryMethod]:
    """``cls`` (a qbench ternary method) with the :class:`SRTernary` start."""
    return type(f"SR{cls.__name__}", (SRTernary, cls), {})


class SRQC(QCMethod):
    """QC with BatchNorm recalibration on DIV2K LR patches (``hr`` / ``lr`` set by the runner) instead of images.

    Stage 0 conversion keeps the fp bias: ``QCConv`` is bias-free and qbench's wiring puts a BatchNorm behind it, so
    the BatchNorm is initialised to ``gamma = s`` (the least-squares per-channel scale of the QC weight ``Q`` against
    the fp weight ``W``, ``s = <W, Q> / <Q, Q>``), ``beta`` = the fp conv bias, ``running_mean = 0`` and
    ``running_var = 1 - eps``.  In eval mode the unit is then ``s * conv(x, Q) + bias``, the closest function to the
    fp conv the wiring allows (exactly the fp conv when ``s * Q == W``).  Train mode and the per-chunk BatchNorm
    recalibration use batch statistics as in qbench's QC; they are not changed.
    """

    recal_source: tuple[list[np.ndarray], list[np.ndarray]] | None = None

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        if stage > 0:
            return super().prepare(model, stage)
        names = self.target_layers(model)
        folded = strip_biases(model, names)
        model = super().prepare(model, 0)
        for n in names:
            conv_q, bn = model.get_submodule(n)
            was_training = conv_q.training
            conv_q.eval()
            q = conv_q.get_weight().detach()
            conv_q.train(was_training)
            fold_scale_bias(bn.weight.data, bn.bias.data, folded[n][0], q, folded[n][1])
            bn.running_mean.zero_()
            bn.running_var.fill_(1.0 - bn.eps)
        return model

    def _recal_batches(self, ctx: Any) -> list[tuple[torch.Tensor]]:
        p = self.params
        if self._recal_loader is None:
            hr, lr = self.recal_source
            rng = np.random.default_rng(12345)                   # fixed batches, like the classification subset
            batches = []
            for _ in range(max(1, p.bn_recal_images // p.bn_recal_batch)):
                x, _ = sample_batch(hr, lr, p.bn_recal_batch, 64, rng)
                batches.append((torch.from_numpy(x).permute(0, 3, 1, 2).contiguous(),))
            self._recal_loader = batches
        return self._recal_loader


class EsHead(nn.Module):
    """Head conv, then the feature channels repeated ``rep`` times; the image channels follow unchanged."""

    def __init__(self, inner: nn.Conv2d, rep: int, n_feat: int) -> None:
        super().__init__()
        self.inner, self.rep, self.n_feat = inner, rep, n_feat

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        h = self.inner(x)
        return torch.cat([h[:, :self.n_feat].repeat(1, self.rep, 1, 1), h[:, self.n_feat:]], 1)


class EsTail(nn.Module):
    """Tail conv on the first ``n_feat`` (shrunk) feature channels and the image channels."""

    def __init__(self, inner: nn.Conv2d, n_feat: int) -> None:
        super().__init__()
        self.inner, self.n_feat = inner, n_feat

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.inner(torch.cat([x[:, :self.n_feat], x[:, -3:]], 1))


class SRESBNN(ESBNN):
    """ES-BNN with the expand-and-shrink mapping of PlainUSR (module docstring)."""

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        beta = self.params.rep_beta
        replace_layers(model, self.target_layers(model), lambda name, conv: ESBinaryConv(conv, beta))
        model.set_submodule("head", EsHead(model.head, beta, model.n_feat))
        model.set_submodule("tail.0", EsTail(model.tail[0], model.n_feat))
        model.im_feat = tuple(c * beta for c in model.im_feat)   # the blocks slice the widened features
        return model


class SRBatchNorm:
    """Mixin for the binary arms (``sr_binary``: esbnn, cyclebnn): a BatchNorm behind every binary body conv.

    PlainUSR has no BatchNorm, and the raw output of a binary conv grows with its fan-in (measured: rms 77-135 at
    esbnn's final temperature, 7-11 at cyclebnn's init, against 0.2-0.7 for fp), which drives every block's gate
    ``sigmoid(x[:, 0])`` to 0 and leaves a dead body.  The source ResNet / BNext architectures follow every binary conv
    with a BatchNorm, and so does :class:`SRQC`: each body conv becomes ``Sequential(conv, BatchNorm2d)`` with the conv
    bias-free (a bias before a BatchNorm is redundant; ``strip_biases`` as in SRQC).  The BatchNorm is the default
    ``nn.BatchNorm2d`` (gamma 1, beta 0, eps 1e-5, momentum 0.1: SRQC's), batch statistics in train mode, running
    statistics in eval mode.  The BatchNorms are adapter elements, not part of the method's recipe: they train at the
    backbone Adam lr with weight decay 0, like SRQC's (esbnn's own 1e-3 on 1-D parameters decayed their gammas from 1 to
    0.01 within 4k iterations and killed the body); the method's own parameters keep its groups.
    """

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        names = self.target_layers(model)
        rep = getattr(self.params, "rep_beta", 1)          # esbnn's converted convs output ``rep_beta`` times the channels
        shapes = {n: (model.get_submodule(n).out_channels * rep, model.get_submodule(n).weight.device) for n in names}
        strip_biases(model, names)
        model = super().prepare(model, stage)
        append_unit(model, names, lambda n, layer: nn.BatchNorm2d(shapes[n][0], device=shapes[n][1]))
        return model

    def param_groups(self, model: nn.Module, optim: OptimConfig) -> list[dict[str, Any]]:
        """The method's groups without the added BatchNorms, which form one more group at weight decay 0 (as SRQC's)."""
        bn = [p for m in model.modules() if isinstance(m, nn.BatchNorm2d) for p in m.parameters()]
        ids = {id(p) for p in bn}
        groups = [{**g, "params": [p for p in g["params"] if id(p) not in ids]} for g in super().param_groups(model, optim)]
        return groups + [{"params": bn, "weight_decay": 0.0}]


@lru_cache(maxsize=None)
def sr_binary(cls: type[Method]) -> type[Method]:
    """``cls`` (a qbench binary method) with the :class:`SRBatchNorm` body units."""
    return type(f"SR{cls.__name__}BN", (SRBatchNorm, cls), {})


def make_config(method: str, iters: int, chunk: int = 1000, lr: float = 5e-4, warmup: int = 200) -> Config:
    """Config of ``method`` on SR: ``iters / chunk`` qbench epochs of ``chunk`` iterations, Adam, cosine, no distillation."""
    if method not in ARMS:
        raise KeyError(f"unknown arm {method!r}; one of {ARMS}")
    if iters % chunk:
        raise ValueError(f"iters {iters} must be a multiple of chunk {chunk}")
    epochs = iters // chunk
    params = dict(PARAMS[method])
    if method == "esbnn":
        params["warmup_fraction"] = (warmup / chunk) / epochs     # a warmup of ``warmup`` iterations
    return from_dict(Config, {
        "model": {"name": "plainusr"},
        "method": {"name": QBENCH_METHOD.get(method, method), "params": params},
        "optim": {"name": "adam", "lr": lr, "weight_decay": 0.0},
        "sched": {"name": "cosine", "warmup_epochs": warmup / chunk, "min_lr": 0.0},
        "distill": {"enabled": False},
        "train": {"epochs": epochs, "amp": "off", "grad_clip": GRAD_CLIP.get(method, 0.0)}})


def build_sr_method(cfg: Config) -> Method:
    """The qbench method of ``cfg`` (esbnn and qc through their SR adapters)."""
    cls = {"esbnn": SRESBNN, "qc": SRQC}.get(cfg.method.name) or METHODS[cfg.method.name]   # qc_a32 is qc, stage 1 only
    if issubclass(cls, TernaryMethod):
        cls = sr_ternary(cls)
    elif issubclass(cls, (ESBNN, CycleBNN)):
        cls = sr_binary(cls)
    return cls(cfg, sr_spec())


def body_layer_count(model: nn.Module, spec: ModelSpec | None = None) -> int:
    from qbench.methods.layers import target_layers
    spec = spec or sr_spec()
    return len(target_layers(model, spec, False, False))
