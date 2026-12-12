"""``ema_pttq``: per-layer-owned EMA thresholds, layer / channel granularity, checkpointing, ``ema_grad``, ``ema_once``."""
from __future__ import annotations

import copy

import pytest
import torch
from torch import nn

from qbench import config as config_mod
from qbench.methods import build_method
from qbench.methods.ternary import TernaryLayer
from qbench.methods.ternary.local_ema import LocalEmaLayer, kernel_statistics
from qbench.data import get_dataset_spec
from qbench.models import build_model, get_model_spec
from qbench.third_party.ema_pttq import model_compression

FUNCTION = model_compression.pruning_function_pTTQ_experimental
BETA = 0.9
CHANNEL = "method.params.ema_granularity=channel"
TWICE = "method.params.ema_once=false"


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
    if name == "ema_pttq_global":
        inner = nn.Conv2d(3, 6, 3, bias=False)
        inner.weight.data = weight.clone()
        layer = TernaryLayer(inner, method.make_rules(), 0, True, method.params.fix_scale_sign)
    else:
        layer = _local_layer(method, weight)
    return layer, _steps(layer)


def test_defaults_are_layer_once_and_no_ema_grad() -> None:
    params = _method("ema_pttq").params
    assert (params.ema_granularity, params.ema_once, params.ema_grad) == ("layer", True, False)
    assert (params.k, params.beta) == (1.0, 0.9)
    model = _method("ema_pttq").prepare(build_model("resnet18", get_dataset_spec("cifar10")), 0)
    assert {m.granularity for m in model.modules() if isinstance(m, LocalEmaLayer)} == {"layer"}
    assert not _method("ema_pttq", TWICE).params.ema_once
    assert _method("ema_pttq", CHANNEL).params.ema_granularity == "channel"
    assert _method("ema_pttq", "method.params.ema_grad=true").params.ema_grad


def test_layer_granularity_is_bit_identical_to_ema_pttq_global() -> None:
    if hasattr(FUNCTION, "ema_states"):
        del FUNCTION.ema_states  # the source's process-global state
    ref, ref_kernels = _single_layer_run("ema_pttq_global")
    ref_ema = FUNCTION.ema_states[0]
    del FUNCTION.ema_states
    loc, loc_kernels = _single_layer_run("ema_pttq", "method.params.ema_granularity=layer", TWICE)
    assert not hasattr(FUNCTION, "ema_states")  # the local method never touches the global state
    assert len(loc_kernels) >= 3
    for a, b in zip(ref_kernels, loc_kernels):
        assert torch.equal(a, b)
    assert torch.equal(ref.thresholds, loc.thresholds) and torch.equal(ref.scales, loc.scales)
    assert torch.equal(ref.weight_fp, loc.weight_fp)
    assert torch.equal(ref_ema[0], loc.ema_min) and torch.equal(ref_ema[1], loc.ema_max)


@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_each_layer_starts_from_its_own_statistics_and_models_do_not_share(granularity: str) -> None:
    method = _method("ema_pttq", f"method.params.ema_granularity={granularity}")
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
    method = _method("ema_pttq", CHANNEL)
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
    method = _method("ema_pttq", CHANNEL)
    torch.manual_seed(0)
    weight, upstream = torch.randn(6, 3, 3, 3), torch.randn(6, 3, 3, 3)
    layer = _local_layer(method, weight)
    layer.initial_quantize()
    w_p, w_n = layer._bind()
    grads = layer.rules.get_grads(upstream, layer.weight_fp.data, w_p, w_n)
    per_channel = []
    for c in range(6):  # a single-channel kernel: its whole-tensor statistics are the channel's
        single = _local_layer(_method("ema_pttq", "method.params.ema_granularity=layer"), weight[c:c + 1])
        single._bind()
        per_channel.append(single.rules.get_grads(upstream[c:c + 1], single.weight_fp.data, w_p, w_n))
    for index in (3, 4, 5):  # a, b, alpha
        assert torch.allclose(grads[index], sum(g[index] for g in per_channel), rtol=1e-4, atol=1e-6)
    assert grads[0].shape == weight.shape and grads[3].ndim == 0


@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_ema_state_round_trips_through_state_dict(granularity: str) -> None:
    method = _method("ema_pttq", f"method.params.ema_granularity={granularity}")
    torch.manual_seed(0)
    layer = _local_layer(method, torch.randn(6, 3, 3, 3))
    _steps(layer, 3)
    fresh = _local_layer(method, torch.randn(6, 3, 3, 3))
    assert not bool(fresh.ema_ready)
    fresh.load_state_dict(copy.deepcopy(layer.state_dict()))
    assert bool(fresh.ema_ready)
    assert torch.equal(fresh.ema_min, layer.ema_min) and torch.equal(fresh.ema_max, layer.ema_max)
    assert fresh.ema_min.shape == layer.ema_min.shape


def test_prepare_builds_fresh_state_and_rejects_bad_granularity() -> None:
    method = _method("ema_pttq")
    model = method.prepare(build_model("resnet18", get_dataset_spec("cifar10")), 0)
    layers = [m for m in model.modules() if isinstance(m, LocalEmaLayer)]
    assert layers and not any(bool(m.ema_ready) for m in layers)
    with pytest.raises(ValueError):
        _method("ema_pttq", "method.params.ema_granularity=block")


def test_recipe_matches_ema_pttq_global() -> None:
    def resolve(name: str):
        return config_mod.resolve(overrides=[f"method.name={name}", "model.name=resnet18", "data.name=cifar10"])

    a, b = resolve("ema_pttq"), resolve("ema_pttq_global")
    assert (a.optim, a.sched) == (b.optim, b.sched)


# ema_grad: a / b / alpha gradients evaluated at the EMA thresholds the forward pass uses


def _grad_layer(weight: torch.Tensor, granularity: str, ema_grad: bool) -> LocalEmaLayer:
    method = _method("ema_pttq", f"method.params.ema_granularity={granularity}")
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
    layer = _grad_layer(torch.randn(6, 3, 3, 3), granularity, True)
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
    layers = [_grad_layer(weight, granularity, flag) for flag in (False, True)]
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


# ema_once: one EMA update per step (in quantize); the gradient path reads the EMA the forward used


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
    method = _method("ema_pttq", f"method.params.ema_granularity={granularity}", TWICE)
    assert not method.params.ema_once
    calls = _recording_run(_local_layer(method, torch.randn(6, 3, 3, 3)), 3)
    assert len(calls) == 2 * 3 + 1 and all(c["updating"] for c in calls)


@pytest.mark.parametrize("ema_grad", [False, True])
@pytest.mark.parametrize("granularity", ["layer", "channel"])
def test_ema_once_single_update_per_step_and_forward_masks(granularity: str, ema_grad: bool) -> None:
    torch.manual_seed(0)
    steps = 4
    method = _method("ema_pttq", f"method.params.ema_granularity={granularity}",
                     f"method.params.ema_grad={str(ema_grad).lower()}")
    assert method.params.ema_once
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
