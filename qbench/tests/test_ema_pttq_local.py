"""``ema_pttq_local``: per-layer-owned EMA thresholds, layer / channel granularity, checkpointing."""
from __future__ import annotations

import copy

import pytest
import torch
from torch import nn

from qbench import config as config_mod
from qbench.methods import build_method
from qbench.methods.ternary import TernaryLayer
from qbench.methods.ternary.local_ema import LocalEmaLayer
from qbench.data import get_dataset_spec
from qbench.models import build_model, get_model_spec
from qbench.third_party.ema_pttq import model_compression

FUNCTION = model_compression.pruning_function_pTTQ_experimental
BETA = 0.9


def _method(name: str, *extra: str):
    cfg = config_mod.resolve(overrides=[f"method.name={name}", "model.name=resnet18", "data.name=cifar10", *extra])
    return build_method(cfg, get_model_spec("resnet18"))


def _local_layer(method, weight: torch.Tensor, layer_id: int = 0) -> LocalEmaLayer:
    inner = nn.Conv2d(weight.shape[1], weight.shape[0], 3, bias=False)
    inner.weight.data = weight.clone()
    return LocalEmaLayer(inner, method.make_rules(), layer_id, True, method.params.fix_scale_sign, False,
                         method.params.ema_granularity)


def _steps(layer: TernaryLayer, steps: int = 4) -> list[torch.Tensor]:
    """Source-style training steps on one layer; returns the quantized kernel after each step."""
    torch.manual_seed(1)
    optimizer = torch.optim.Adamax([layer.weight_fp, layer.scales, layer.thresholds, layer.inner.weight], lr=1e-2)
    layer.initial_quantize()
    kernels = []
    for _ in range(steps):
        x = torch.randn(4, layer.inner.in_channels, 8, 8)
        optimizer.zero_grad(set_to_none=True)
        (layer(x) ** 2).mean().backward()
        layer.convert_grads()
        optimizer.step()
        layer.requantize()
        kernels.append(layer.inner.weight.detach().clone())
    return kernels


def _single_layer_run(name: str, *extra: str):
    torch.manual_seed(0)
    weight = torch.randn(6, 3, 3, 3)
    method = _method(name, *extra)
    if name == "ema_pttq":
        inner = nn.Conv2d(3, 6, 3, bias=False)
        inner.weight.data = weight.clone()
        layer = TernaryLayer(inner, method.make_rules(), 0, True, method.params.fix_scale_sign)
    else:
        layer = _local_layer(method, weight)
    return layer, _steps(layer)


def test_layer_granularity_is_bit_identical_to_ema_pttq() -> None:
    if hasattr(FUNCTION, "ema_states"):
        del FUNCTION.ema_states  # the source's process-global state
    ref, ref_kernels = _single_layer_run("ema_pttq")
    ref_ema = FUNCTION.ema_states[0]
    del FUNCTION.ema_states
    loc, loc_kernels = _single_layer_run("ema_pttq_local", "method.params.ema_granularity=layer")
    assert not hasattr(FUNCTION, "ema_states")  # the local method never touches the global state
    assert len(loc_kernels) >= 3
    for a, b in zip(ref_kernels, loc_kernels):
        assert torch.equal(a, b)
    assert torch.equal(ref.thresholds, loc.thresholds) and torch.equal(ref.scales, loc.scales)
    assert torch.equal(ref.weight_fp, loc.weight_fp)
    assert torch.equal(ref_ema[0], loc.ema_min) and torch.equal(ref_ema[1], loc.ema_max)


@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_each_layer_starts_from_its_own_statistics_and_models_do_not_share(granularity: str) -> None:
    method = _method("ema_pttq_local", f"method.params.ema_granularity={granularity}")
    torch.manual_seed(0)
    shapes = [(6, 3, 3, 3), (4, 6, 3, 3)]
    weights = [[torch.randn(s) for s in shapes], [5 * torch.randn(s) + 2 for s in shapes]]  # two different models
    models = [nn.Sequential(*(_local_layer(method, w, i) for i, w in enumerate(ws))) for ws in weights]

    def expected(weight: torch.Tensor, layer: LocalEmaLayer) -> tuple[torch.Tensor, torch.Tensor]:
        dims = None if granularity == "layer" else tuple(range(1, 4))
        mean = weight.mean() if dims is None else weight.mean(dim=dims, keepdim=True)
        std = weight.std() if dims is None else weight.std(dim=dims, keepdim=True)
        return (mean + layer.rules.a * std).abs(), (mean + layer.rules.b * std).abs()

    for layer in models[0]:
        layer.initial_quantize()
    snapshot = [(layer.ema_min.clone(), layer.ema_max.clone()) for layer in models[0]]
    assert not any(bool(layer.ema_ready) for layer in models[1])  # not touched by the first model's run
    for layer in models[1]:
        layer.initial_quantize()
    for model, ws in zip(models, weights):  # each layer holds its own model's statistics
        for layer, weight in zip(model, ws):
            lo, hi = expected(weight, layer)
            assert torch.equal(layer.ema_min, lo) and torch.equal(layer.ema_max, hi)
    for layer_0, layer_1, (lo, hi) in zip(models[0], models[1], snapshot):
        assert not torch.equal(layer_0.ema_min, layer_1.ema_min)  # the two models differ
        assert torch.equal(layer_0.ema_min, lo) and torch.equal(layer_0.ema_max, hi)  # model 0 unchanged by model 1
    assert not hasattr(FUNCTION, "ema_states") or not FUNCTION.ema_states.get(1)


def test_channel_ema_init_and_update_by_hand() -> None:
    method = _method("ema_pttq_local")  # default granularity: channel
    assert method.params.ema_granularity == "channel"
    torch.manual_seed(0)
    weight = torch.randn(6, 3, 3, 3)
    layer = _local_layer(method, weight)
    layer.initial_quantize()
    assert layer.ema_min.shape == layer.ema_max.shape == (6, 1, 1, 1)
    flat = weight.flatten(1)
    a, b = layer.rules.a, layer.rules.b
    first_min = (flat.mean(1) + a * flat.std(1)).abs().view(6, 1, 1, 1)
    first_max = (flat.mean(1) + b * flat.std(1)).abs().view(6, 1, 1, 1)
    assert torch.allclose(layer.ema_min, first_min) and torch.allclose(layer.ema_max, first_max)
    new = 3 * torch.randn(6, 3, 3, 3) + 1
    layer.weight_fp.data = new
    layer.requantize()  # one more call of the pruning function
    flat = new.flatten(1)
    new_min = (flat.mean(1) + a * flat.std(1)).abs().view(6, 1, 1, 1)
    new_max = (flat.mean(1) + b * flat.std(1)).abs().view(6, 1, 1, 1)
    assert torch.allclose(layer.ema_min, BETA * first_min + (1 - BETA) * new_min, atol=1e-6)
    assert torch.allclose(layer.ema_max, BETA * first_max + (1 - BETA) * new_max, atol=1e-6)


def test_channel_gradients_are_per_channel_consistent() -> None:
    """Scalar ``a``, ``b`` gradients in channel mode equal the sum of the vendored (scalar-statistics) gradients of each
    single-channel kernel; ``grad_fp``, ``grad_wp``, ``grad_wn`` are the vendored ones."""
    method = _method("ema_pttq_local")
    torch.manual_seed(0)
    weight, upstream = torch.randn(6, 3, 3, 3), torch.randn(6, 3, 3, 3)
    layer = _local_layer(method, weight)
    layer.initial_quantize()
    w_p, w_n = layer._bind()
    grads = layer.rules.get_grads(upstream, layer.weight_fp.data, w_p, w_n)
    per_channel = []
    for c in range(6):  # a single-channel kernel: its whole-tensor statistics are the channel's
        single = _local_layer(_method("ema_pttq_local", "method.params.ema_granularity=layer"), weight[c:c + 1])
        single._bind()
        per_channel.append(single.rules.get_grads(upstream[c:c + 1], single.weight_fp.data, w_p, w_n))
    for index in (3, 4, 5):  # a, b, alpha
        assert torch.allclose(grads[index], sum(g[index] for g in per_channel), rtol=1e-4, atol=1e-6)
    assert grads[0].shape == weight.shape and grads[3].ndim == 0


@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_ema_state_round_trips_through_state_dict(granularity: str) -> None:
    method = _method("ema_pttq_local", f"method.params.ema_granularity={granularity}")
    torch.manual_seed(0)
    layer = _local_layer(method, torch.randn(6, 3, 3, 3))
    _steps(layer, 3)
    fresh = _local_layer(method, torch.randn(6, 3, 3, 3))
    assert not bool(fresh.ema_ready)
    fresh.load_state_dict(copy.deepcopy(layer.state_dict()))
    assert bool(fresh.ema_ready)
    assert torch.equal(fresh.ema_min, layer.ema_min) and torch.equal(fresh.ema_max, layer.ema_max)
    assert fresh.ema_min.shape == layer.ema_min.shape


def test_layer_alias_defaults_to_layer_granularity_and_same_recipe() -> None:
    alias, default = _method("ema_pttq_local_layer"), _method("ema_pttq_local")
    assert alias.params.ema_granularity == "layer" and default.params.ema_granularity == "channel"
    assert _method("ema_pttq_local_layer", "method.params.ema_granularity=channel").params.ema_granularity == "channel"
    cfg_a = config_mod.resolve(overrides=["method.name=ema_pttq_local_layer", "model.name=resnet18", "data.name=cifar10"])
    cfg_d = config_mod.resolve(overrides=["method.name=ema_pttq_local", "model.name=resnet18", "data.name=cifar10"])
    assert (cfg_a.optim, cfg_a.sched) == (cfg_d.optim, cfg_d.sched)
    model = alias.prepare(build_model("resnet18", get_dataset_spec("cifar10")), 0)
    assert {m.granularity for m in model.modules() if isinstance(m, LocalEmaLayer)} == {"layer"}


def test_prepare_builds_fresh_state_and_rejects_bad_granularity() -> None:
    method = _method("ema_pttq_local")
    model = method.prepare(build_model("resnet18", get_dataset_spec("cifar10")), 0)
    layers = [m for m in model.modules() if isinstance(m, LocalEmaLayer)]
    assert layers and not any(bool(m.ema_ready) for m in layers)
    with pytest.raises(ValueError):
        _method("ema_pttq_local", "method.params.ema_granularity=block")
