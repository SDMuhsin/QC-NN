"""``ema_once``: one EMA update per step (in quantize); the gradient path reads the EMA the forward used."""
from __future__ import annotations

import pytest
import torch

from qbench import config as config_mod
from qbench.methods.ternary.local_ema import LocalEmaLayer, kernel_statistics
from qbench.tests.test_ema_pttq_local import BETA, _local_layer, _method


def _recording_run(layer: LocalEmaLayer, steps: int) -> list[dict]:
    """Source-style steps; every pruning call is recorded (input, thresholds, output, whether it moved the EMA)."""
    calls: list[dict] = []
    original = layer.rules.pruning_function

    def recording(x, alpha, t_min, t_max, k=1, beta=BETA, layer_id=0):
        updating = not (layer.read_only and bool(layer.ema_ready))
        out = original(x, alpha, t_min, t_max, k, beta, layer_id=layer_id)
        calls.append({"x": x.clone(), "t": (float(t_min), float(t_max)), "out": out.detach().clone(),
                      "updating": updating, "phase": phase[0]})
        return out

    phase = ["init"]
    layer.rules.pruning_function = recording
    torch.manual_seed(1)
    optimizer = torch.optim.Adamax([layer.weight_fp, layer.scales, layer.thresholds, layer.inner.weight], lr=1e-2)
    layer.initial_quantize()
    for _ in range(steps):
        optimizer.zero_grad(set_to_none=True)
        (layer(torch.randn(4, layer.inner.in_channels, 8, 8)) ** 2).mean().backward()
        forward_kernel = layer.inner.weight.detach().clone()
        phase[0] = "grad"
        layer.convert_grads()
        calls[-1]["forward_kernel"] = forward_kernel
        optimizer.step()
        phase[0] = "quantize"
        layer.requantize()
    return calls


@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_ema_once_false_updates_twice_per_step(granularity: str) -> None:
    torch.manual_seed(0)
    method = _method("ema_pttq_local", f"method.params.ema_granularity={granularity}")
    assert not method.params.ema_once
    calls = _recording_run(_local_layer(method, torch.randn(6, 3, 3, 3)), 3)
    assert len(calls) == 2 * 3 + 1 and all(c["updating"] for c in calls)


@pytest.mark.parametrize("ema_grad", [False, True])
@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_ema_once_single_update_per_step_and_forward_masks(granularity: str, ema_grad: bool) -> None:
    torch.manual_seed(0)
    steps = 4
    method = _method("ema_pttq_local_layer_once", f"method.params.ema_granularity={granularity}",
                     f"method.params.ema_grad={str(ema_grad).lower()}")
    layer = _local_layer(method, torch.randn(6, 3, 3, 3))
    layer.rules.ema_once, layer.rules.ema_grad = True, ema_grad
    calls = _recording_run(layer, steps)
    updating = [c for c in calls if c["updating"]]
    assert len(calls) == 2 * steps + 1 and len(updating) == steps + 1  # init + one per step
    assert all(c["phase"] != "grad" for c in updating)
    # hand-computed recursion, one update per step
    ema_min = ema_max = None
    for call in updating:
        mean, std = kernel_statistics(call["x"], granularity)
        new_min, new_max = (mean + call["t"][0] * std).abs(), (mean + call["t"][1] * std).abs()
        if ema_min is not None:
            new_min, new_max = BETA * ema_min + (1 - BETA) * new_min, BETA * ema_max + (1 - BETA) * new_max
        ema_min, ema_max = new_min, new_max
    assert torch.allclose(layer.ema_min, ema_min, rtol=1e-6) and torch.allclose(layer.ema_max, ema_max, rtol=1e-6)
    # gradient-path masks A / B equal those of the pruned kernel the preceding forward used
    grad_calls = [c for c in calls if c["phase"] == "grad"]
    assert len(grad_calls) == steps
    for call in grad_calls:
        eps = 1e-6
        assert torch.equal(call["out"] > eps, call["forward_kernel"] > 0)
        assert torch.equal(call["out"] < -eps, call["forward_kernel"] < 0)


def test_ema_once_alias_resolves() -> None:
    def resolve(name: str):
        return config_mod.resolve(overrides=[f"method.name={name}", "model.name=resnet18", "data.name=cifar10"])

    alias, base = _method("ema_pttq_local_layer_once"), _method("ema_pttq_local_layer")
    assert alias.params.ema_granularity == "layer" and alias.params.ema_once and not alias.params.ema_grad
    assert not base.params.ema_once and not _method("ema_pttq_local").params.ema_once
    cfg_a, cfg_b = resolve("ema_pttq_local_layer_once"), resolve("ema_pttq_local_layer")
    assert (cfg_a.optim, cfg_a.sched, cfg_a.model, cfg_a.data) == (cfg_b.optim, cfg_b.sched, cfg_b.model, cfg_b.data)
    assert _method("ema_pttq_local_layer", "method.params.ema_once=true").params.ema_once
