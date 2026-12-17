"""A conv / linear layer trained as in the TTQ family: full-precision latent weights, a quantized weight, scales.

The sources (TTQ, pTTQ, EMA-pTTQ, aTTQ) keep the quantized kernel as the model's own parameter, so ordinary
back-propagation yields the gradient with respect to the *quantized* weight.  A separate optimizer then updates a
full-precision copy of the kernel, the two scales ``(w_p, w_n)`` and, for pTTQ / EMA-pTTQ, the two threshold factors
``(a, b)``; the quantized kernel is recomputed from the copy after every step.  :class:`TernaryLayer` holds exactly
these tensors:

* ``inner``: the original conv / linear; ``inner.weight`` is the quantized kernel (a parameter that no optimizer
  moves: its gradient is consumed by :meth:`convert_grads`),
* ``weight_fp``, ``scales`` (and ``thresholds``): the trainable state.

With ``normalized`` (TTQ's ``do_normalization_weights``) the quantized kernel is stored divided by its largest
magnitude, i.e. ``{-w_n, 0, +w_p} / max(w_p, w_n)``: the weight the training forward uses is the weight that is stored,
checkpointed and evaluated.  Loading a state dict normalises the kernel again, which is a no-op for a normalised kernel
and converts a kernel stored unnormalised.

The formulas (``quantize``, ``get_grads``, initial scales / thresholds) are the vendored source methods in ``rules``.
"""
from __future__ import annotations

from typing import Any

import torch
from torch import nn


class TernaryLayer(nn.Module):
    """``inner`` quantized by ``rules`` (a vendored ``*Rules`` object) as layer number ``layer_id``."""

    def __init__(self, inner: nn.Conv2d | nn.Linear, rules: Any, layer_id: int, has_thresholds: bool,
                 fix_scale_sign: bool = False, adds_w_n: bool = False, normalized: bool = False) -> None:
        """``fix_scale_sign``: make ``w_n`` consistent (its gradient is negated; if the source quantizer ``adds_w_n``,
        negative weights map to ``-w_n``).  Off = the source behaviour."""
        super().__init__()
        self.fix_scale_sign, self.adds_w_n, self.normalized = fix_scale_sign, adds_w_n, normalized
        if normalized:
            self.register_load_state_dict_post_hook(lambda module, _: module.normalize())
        self.inner = inner
        self.rules = rules
        self.layer_id = layer_id
        self.weight_fp = nn.Parameter(inner.weight.detach().clone())
        scales = torch.tensor(rules.initial_scales(self.weight_fp.data), dtype=torch.float32)
        self.scales = nn.Parameter(scales.to(inner.weight.device))
        self.thresholds: nn.Parameter | None = None
        if has_thresholds:
            self.thresholds = nn.Parameter(torch.tensor(rules.initial_thresholds(self.weight_fp.data),
                                                        dtype=torch.float32, device=inner.weight.device))

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.inner(x)

    # ------------------------------------------------------------------------------------------- source steps
    def _bind(self) -> tuple[torch.Tensor, torch.Tensor]:
        """Point the rules at this layer (as the source's per-layer loops do); returns ``(w_p, w_n)``."""
        self.rules.device = self.weight_fp.device
        self.rules._current_layer_id = self.layer_id
        if self.thresholds is not None:
            self.rules.a, self.rules.b = self.thresholds.data[0], self.thresholds.data[1]
        return self.scales.data[0], self.scales.data[1]

    def quantized(self, w_p: torch.Tensor, w_n: torch.Tensor) -> torch.Tensor:
        """The source quantizer applied to the latent weights with scales ``(w_p, w_n)`` (sign fix applied)."""
        if self.fix_scale_sign and self.adds_w_n:
            w_n = -w_n
        return self.rules.quantize(self.weight_fp.data, w_p, w_n)

    def initial_quantize(self) -> None:
        """First quantization (the source's ``createOptimizer``): floats as thresholds and, as in the source, the
        EMA state of layer 0 for every layer (the source never sets the layer id there)."""
        self.rules.device = self.weight_fp.device
        self.rules._current_layer_id = 0
        if self.thresholds is not None:
            self.rules.a, self.rules.b = self.rules.initial_thresholds(self.weight_fp.data)
        self._store(self.quantized(self.scales.data[0], self.scales.data[1]))

    def normalize(self) -> None:
        """TTQ's ``normalize_weights(per_channel_norm=False)``: divide the quantized kernel by its largest magnitude
        (idempotent: the largest magnitude of a normalised kernel is 1)."""
        weight = self.inner.weight
        weight.data = weight.data / weight.data.abs().max()

    def _store(self, quantized: torch.Tensor) -> None:
        """Set the quantized kernel (normalised if the layer is)."""
        self.inner.weight.data = quantized
        if self.normalized:
            self.normalize()

    def convert_grads(self) -> None:
        """Source ``optimize_step``, gradient part: turn ``d loss / d W_q`` into the trainable state's gradients."""
        w_p, w_n = self._bind()
        weight = self.inner.weight
        grad_fp, grad_wp, grad_wn, *grad_thresholds = self.rules.get_grads(weight.grad.data, self.weight_fp.data,
                                                                         w_p, w_n)
        self.weight_fp.grad = grad_fp
        weight.grad.data.zero_()  # the quantized kernel is computed from the full-precision one, not updated
        if self.fix_scale_sign:  # d(-w_n * b) / d w_n = -b: the sources return +sum(b * grad)
            grad_wn = -grad_wn
        self.scales.grad = torch.stack([grad_wp, grad_wn])
        if self.thresholds is not None:
            self.thresholds.grad = torch.stack(grad_thresholds[:2])

    def requantize(self) -> None:
        """Source ``optimize_step``, last part: keep the thresholds positive, recompute the quantized kernel."""
        if self.thresholds is not None:
            self.thresholds.data.clamp_(min=1e-8)
        w_p, w_n = self._bind()
        self._store(self.quantized(w_p, w_n))

    # ------------------------------------------------------------------------------------------- statistics
    def sparsity(self) -> float:
        """Fraction of zeros in the quantized kernel."""
        return float((self.inner.weight == 0).float().mean())

    def distinct_values(self) -> int:
        """Number of distinct values in the quantized kernel (3 for a ternary kernel)."""
        return int(torch.unique(self.inner.weight.detach()).numel())


def ternary_layers(model: nn.Module) -> list[tuple[str, TernaryLayer]]:
    """``(name, layer)`` for every :class:`TernaryLayer` of ``model``, in module order (= layer id order)."""
    return [(n, m) for n, m in model.named_modules() if isinstance(m, TernaryLayer)]
