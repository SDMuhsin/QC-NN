"""``ema_grad``: a / b / alpha gradients evaluated at the EMA thresholds the forward pass uses."""
from __future__ import annotations

import copy

import pytest
import torch
from torch import nn

from qbench import config as config_mod
from qbench.methods.ternary.local_ema import LocalEmaLayer
from qbench.tests.test_ema_pttq_local import _method, _steps


def _layer(weight: torch.Tensor, granularity: str, ema_grad: bool) -> LocalEmaLayer:
    method = _method("ema_pttq_local", f"method.params.ema_granularity={granularity}")
    inner = nn.Conv2d(weight.shape[1], weight.shape[0], 3, bias=False)
    inner.weight.data = weight.clone()
    return LocalEmaLayer(inner, method.make_rules(), 0, True, method.params.fix_scale_sign, False, granularity, ema_grad)


def _expected(layer: LocalEmaLayer, kernel: torch.Tensor, upstream: torch.Tensor, ema_min: torch.Tensor,
              ema_max: torch.Tensor) -> tuple[torch.Tensor, ...]:
    """Independent evaluation of the vendored a / b / alpha formulas with ``delta`` = the EMA buffers, ``std`` raw."""
    alpha = layer.rules.alpha
    dims = tuple(range(kernel.ndim)) if layer.granularity == "layer" else tuple(range(1, kernel.ndim))
    std = kernel.std() if layer.granularity == "layer" else kernel.std(dim=dims, keepdim=True)
    s_lo = torch.sigmoid(alpha * (-kernel - ema_min))
    s_hi = torch.sigmoid(alpha * (kernel - ema_max))
    step_lo = ((-kernel - ema_min) > 0).float() + 0.5 * ((-kernel - ema_min) == 0).float()
    step_hi = ((kernel - ema_max) > 0).float() + 0.5 * ((kernel - ema_max) == 0).float()
    grad_a = (upstream * std * (step_lo - s_lo + ema_min * alpha * s_lo * (1 - s_lo))).sum()
    grad_b = (upstream * std * (-step_hi + s_hi - ema_max * alpha * s_hi * (1 - s_hi))).sum()
    grad_alpha = (upstream * (ema_max * (kernel - ema_max) * s_hi * (1 - s_hi)
                              + ema_min * (kernel + ema_min) * s_lo * (1 - s_lo))).sum()
    return grad_a, grad_b, grad_alpha


@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_ema_grad_uses_ema_buffers_and_differs_from_raw(granularity: str) -> None:
    torch.manual_seed(0)
    layer = _layer(torch.randn(6, 3, 3, 3), granularity, True)
    layer.rules.alpha = 5.0  # soft sigmoids: the default 1e4 makes the gradient sums vanishingly small
    _steps(layer, 4)  # EMA now differs from the raw statistics of the kernel
    upstream = torch.randn(6, 3, 3, 3)
    w_p, w_n = layer._bind()
    kernel = layer.weight_fp.data
    raw_layer = copy.deepcopy(layer)
    raw_layer.rules.ema_grad = False
    ema_min, ema_max = layer.ema_min.clone(), layer.ema_max.clone()
    got = layer.rules.get_grads(upstream, kernel, w_p, w_n)
    ref = raw_layer.rules.get_grads(upstream, raw_layer.weight_fp.data, w_p, w_n)
    want = _expected(layer, kernel, upstream, ema_min, ema_max)
    for index, expected in zip((3, 4, 5), want):
        assert torch.allclose(got[index], expected, rtol=1e-4, atol=1e-6)
        assert not torch.allclose(got[index], ref[index], rtol=1e-4, atol=1e-6)
    for index in (0, 1, 2):  # mask-based terms do not depend on delta in the replaced formulas
        assert torch.equal(got[index], ref[index])
    assert torch.equal(layer.ema_min, raw_layer.ema_min) and torch.equal(layer.ema_max, raw_layer.ema_max)


@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_first_step_forward_and_ema_identical_between_modes(granularity: str) -> None:
    torch.manual_seed(0)
    weight = torch.randn(6, 3, 3, 3)
    layers = [_layer(weight, granularity, flag) for flag in (False, True)]
    outs = []
    for layer in layers:
        torch.manual_seed(1)
        layer.initial_quantize()
        x = torch.randn(4, 3, 8, 8)
        out = layer(x)
        (out ** 2).mean().backward()
        layer.convert_grads()
        outs.append((out, layer.ema_min.clone(), layer.ema_max.clone(), layer.weight_fp.grad.clone(),
                     layer.scales.grad.clone(), layer.thresholds.grad.clone()))
    for plain, ema in zip(*outs):
        assert torch.allclose(plain, ema, rtol=1e-5, atol=1e-7)  # step 1: EMA == raw statistics, so even grads agree
    assert all(torch.equal(a, b) for a, b in zip(outs[0][:3], outs[1][:3]))  # forward and EMA state bit-identical


def test_layer_emagrad_alias_resolves() -> None:
    def resolve(name: str):
        return config_mod.resolve(overrides=[f"method.name={name}", "model.name=resnet18", "data.name=cifar10"])

    alias, base = _method("ema_pttq_local_layer_emagrad"), _method("ema_pttq_local_layer")
    assert alias.params.ema_granularity == "layer" and alias.params.ema_grad
    assert not base.params.ema_grad and not _method("ema_pttq_local").params.ema_grad
    cfg_a, cfg_b = resolve("ema_pttq_local_layer_emagrad"), resolve("ema_pttq_local_layer")
    assert (cfg_a.optim, cfg_a.sched, cfg_a.model, cfg_a.data) == (cfg_b.optim, cfg_b.sched, cfg_b.model, cfg_b.data)
    assert _method("ema_pttq_local_layer", "method.params.ema_grad=true").params.ema_grad
