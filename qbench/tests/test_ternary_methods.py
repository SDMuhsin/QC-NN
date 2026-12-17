"""Ternary methods inside the framework: layer swap on every model, optimizer groups, statistics, state, resume."""
from __future__ import annotations

import copy

import pytest
import torch
import torch.nn.functional as F

from qbench import config as config_mod
from qbench.config import Config
from qbench.data import get_dataset_spec
from qbench.methods import TrainContext, build_method
from qbench.methods.ternary import TernaryLayer, ternary_layers
from qbench.models import build_model, get_model_spec
from qbench.tests.test_engine import _assert_same_run, _train_interrupted, _with

NAMES = ["ttq", "pttq", "ema_pttq", "ema_pttq_global", "attq"]
MODELS = ["resnet18", "bnext_tiny", "fasternet_t0", "fasternet_t0_bn"]
RECIPES = {"ttq": ("adamax", 1e-4), "pttq": ("adamax", 5e-6), "ema_pttq": ("adamax", 5e-6),
           "ema_pttq_global": ("adamax", 5e-6), "attq": ("adamax", 1e-3)}


def _setup(name: str, model_name: str, extra: tuple[str, ...] = ()):
    cfg = config_mod.resolve(overrides=[f"method.name={name}", f"model.name={model_name}", "data.name=cifar10", *extra])
    spec = get_model_spec(model_name)
    method = build_method(cfg, spec)
    model = build_model(model_name, get_dataset_spec("cifar10"))
    targets = method.target_layers(model)
    method.prepare(model, 0)
    ctx = TrainContext(cfg, model, torch.device("cpu"))
    method.on_stage_start(ctx)
    return cfg, spec, method, model, targets, ctx


@pytest.mark.parametrize("name", NAMES)
def test_recipe_defaults(name: str) -> None:
    cfg = config_mod.resolve(overrides=[f"method.name={name}", "data.name=cifar10"])
    assert (cfg.optim.name, cfg.optim.lr) == RECIPES[name]
    assert cfg.sched.name == "constant" and cfg.optim.weight_decay == 0.0


@pytest.mark.parametrize("model_name", MODELS)
@pytest.mark.parametrize("name", NAMES)
def test_swap_groups_and_two_steps(name: str, model_name: str) -> None:
    cfg, spec, method, model, targets, ctx = _setup(name, model_name)
    layers = ternary_layers(model)
    assert [n for n, _ in layers] == targets and targets
    assert not isinstance(model.get_submodule(spec.first_layer), TernaryLayer)
    assert not isinstance(model.get_submodule(spec.last_layer), TernaryLayer)
    groups = method.param_groups(model, cfg.optim)
    flat = [p for g in groups for p in g["params"]]
    assert len({id(p) for p in flat}) == len(flat) == len(list(model.parameters()))  # a partition of the parameters
    optimizer = method.build_optimizer(model, cfg.optim)
    model.train()
    x, y = torch.randn(4, 3, 32, 32), torch.randint(0, 10, (4,))
    for _ in range(2):
        method.on_step_start(ctx)
        loss = F.cross_entropy(model(x), y)
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        method.after_backward(ctx)
        optimizer.step()
        method.on_step_end(ctx)
        assert torch.isfinite(loss)
    stats = method.stats(model)
    assert stats["ternary_ok"] == 1.0 and 0.0 < stats["sparsity"] < 1.0
    assert sum(k.startswith("sparsity/") for k in stats) == len(targets)
    assert all(isinstance(v, float) for v in stats.values())


@pytest.mark.parametrize("name", NAMES)
def test_fasternet_residual_stream_needs_a_batchnorm_after_every_conv(name: str) -> None:
    """Ternary kernels ({-1, 0, 1} x a per-layer scale, TTQ: max |w| = 1) without a following BatchNorm: FasterNet-T0's
    second MLP convs write the unscaled sums into the residual stream, which ends > 10x the FP network's; with a
    BatchNorm after every conv (``fasternet_t0_bn``) it stays at the FP scale."""
    x = torch.randn(8, 3, 32, 32)
    for model_name, low, high in (("fasternet_t0", 10, float("inf")), ("fasternet_t0_bn", 0.5, 2)):
        torch.manual_seed(0)
        fp = build_model(model_name, get_dataset_spec("cifar10"))
        torch.manual_seed(0)  # the same initial weights
        _, _, method, model, _, ctx = _setup(name, model_name)
        method.on_step_start(ctx)
        stds = []
        for net in (fp, model):
            for bn in net.modules():  # not the zero-initialised residual-branch BatchNorms: a trained network's
                if isinstance(bn, torch.nn.BatchNorm2d):
                    torch.nn.init.ones_(bn.weight)
            out = {}
            handle = net.stages[-1].register_forward_hook(lambda module, inputs, output: out.update(y=output))
            with torch.no_grad():
                net.train()(x)
            handle.remove()
            stds.append(float(out["y"].std()))
        assert low < stds[1] / stds[0] < high, (model_name, stds)


@pytest.mark.parametrize("name", NAMES)
def test_kernels_are_ternary_and_scales_are_learned(name: str) -> None:
    cfg, _, method, model, _, ctx = _setup(name, "resnet18", ("optim.lr=0.01",))
    before = torch.stack([layer.scales.detach().clone() for _, layer in ternary_layers(model)])
    optimizer = method.build_optimizer(model, cfg.optim)
    x, y = torch.randn(4, 3, 32, 32), torch.randint(0, 10, (4,))
    for _ in range(3):
        method.on_step_start(ctx)
        loss = F.cross_entropy(model(x), y)
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        method.after_backward(ctx)
        optimizer.step()
        method.on_step_end(ctx)
    assert all(layer.distinct_values() <= 3 for _, layer in ternary_layers(model))
    assert not torch.equal(before, torch.stack([layer.scales.detach() for _, layer in ternary_layers(model)]))


def test_ema_state_is_checkpointed() -> None:
    cfg, spec, method, model, targets, ctx = _setup("ema_pttq_global", "resnet18")
    assert sorted(method.state_dict()["ema"]) == [0]  # the source's initial quantization only touches layer 0
    F.cross_entropy(model(torch.randn(2, 3, 32, 32)), torch.zeros(2, dtype=torch.long)).backward()
    method.after_backward(ctx)
    state = method.state_dict()
    assert sorted(state["ema"]) == list(range(len(targets)))
    other = build_method(cfg, spec)
    other.load_state_dict(state)
    again = other.state_dict()
    assert all(torch.equal(a, b) for i in state["ema"] for a, b in zip(state["ema"][i], again["ema"][i]))


@pytest.mark.parametrize("name", NAMES)
def test_interrupted_run_resumes_exactly(name: str, synth_cfg: Config, cuda: torch.device,
                                         monkeypatch: pytest.MonkeyPatch) -> None:
    from qbench.engine.trainer import Trainer  # noqa: PLC0415
    cfg = _with(synth_cfg, method={"name": name}, optim={"name": "adamax", "lr": 1e-3, "weight_decay": 0.0},
                sched={"name": "constant"})
    Trainer(_with(cfg, run={"name": "full"}), cuda).fit()
    _train_interrupted(_with(cfg, run={"name": "resumed"}), cuda, 0, monkeypatch)
    _assert_same_run(cfg.run_dir.parent / "full", cfg.run_dir.parent / "resumed")


@pytest.mark.parametrize("fix", [False, True])
@pytest.mark.parametrize("name", NAMES)
def test_scale_gradients_vs_autograd(name: str, fix: bool) -> None:
    """With ``fix_scale_sign`` the hand-written scale gradients are the autograd gradients of the quantizer."""
    cfg, _, method, model, _, ctx = _setup(name, "resnet18", (f"method.params.fix_scale_sign={str(fix).lower()}",))
    layer = ternary_layers(model)[3][1]
    generator = torch.Generator().manual_seed(0)
    upstream = torch.randn(layer.inner.weight.shape, generator=generator)
    w_p, w_n = (layer.scales.detach()[i].clone().requires_grad_() for i in (0, 1))
    from qbench.third_party.ema_pttq import model_compression  # noqa: PLC0415
    function = model_compression.pruning_function_pTTQ_experimental
    ema = dict(getattr(function, "ema_states", {}))  # quantizing updates the EMA thresholds: restore them afterwards
    layer._bind()  # point the rules (threshold factors, layer id) at this layer
    (layer.quantized(w_p, w_n) * upstream).sum().backward()
    if ema:
        function.ema_states = ema
    layer.inner.weight.grad = upstream.clone()
    layer.convert_grads()
    expected = torch.stack([w_p.grad, w_n.grad])
    if fix or name == "attq":  # aTTQ's source gradient is consistent with its own (+w_n) quantizer
        assert torch.allclose(layer.scales.grad, expected, rtol=1e-5)
    else:  # the source sign bug: w_n has the opposite sign
        assert torch.allclose(layer.scales.grad[0], expected[0], rtol=1e-5)
        assert torch.allclose(layer.scales.grad[1], -expected[1], rtol=1e-5) and expected[1] != 0


# ----------------------------------------------------------------------------------------- stored == forward weight
def _train_steps(method, model, ctx, cfg, steps: int, before_forward=None) -> list[torch.Tensor]:
    """``steps`` training steps on a fixed batch; returns the weight each target layer's forward used, per step."""
    optimizer = method.build_optimizer(model, cfg.optim)
    layers = [layer for _, layer in ternary_layers(model)]
    seen: list[torch.Tensor] = []
    handles = [layer.register_forward_pre_hook(lambda m, _: seen.append(m.inner.weight.detach().clone()))
               for layer in layers]
    model.train()
    gen = torch.Generator().manual_seed(3)
    for _ in range(steps):
        x, y = torch.randn(4, 3, 32, 32, generator=gen), torch.randint(0, 10, (4,), generator=gen)
        method.on_step_start(ctx)
        if before_forward:
            before_forward(layers)
        loss = F.cross_entropy(model(x), y)
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        method.after_backward(ctx)
        optimizer.step()
        method.on_step_end(ctx)
    for handle in handles:
        handle.remove()
    return seen


def _off_unit_scales(model) -> None:
    """Scales away from (1, 1): ``max(w_p, w_n) != 1`` so a missing normalisation shows."""
    for _, layer in ternary_layers(model):
        layer.scales.data.copy_(torch.tensor([0.7, 0.4]))
        layer.requantize()


def _forward_weights(model, x: torch.Tensor) -> list[torch.Tensor]:
    """The kernel each target layer's forward uses for one pass of ``x``."""
    seen: list[torch.Tensor] = []
    handles = [layer.register_forward_pre_hook(lambda m, _: seen.append(m.inner.weight.detach().clone()))
               for _, layer in ternary_layers(model)]
    with torch.no_grad():
        model(x)
    for handle in handles:
        handle.remove()
    return seen


def test_ttq_evaluation_weight_is_the_training_forward_weight() -> None:
    """The trainer's sequence: steps through the method hooks, then an evaluation forward with no hook call.  The
    weight that forward uses is the weight the next training forward (hook, then forward, on a copy) uses."""
    cfg, _, method, model, _, ctx = _setup("ttq", "resnet18")
    _off_unit_scales(model)
    _train_steps(method, model, ctx, cfg, 2)
    x = torch.randn(2, 3, 32, 32)
    next_train = copy.deepcopy(model).train()
    next_ctx = TrainContext(cfg, next_train, torch.device("cpu"))
    method.on_step_start(next_ctx)  # the hook of the next training step, on the copy
    train = _forward_weights(next_train, x)
    evaluated = _forward_weights(model.eval(), x)
    assert len(train) == len(evaluated) > 0 and all(torch.equal(a, b) for a, b in zip(train, evaluated))
    for _, layer in ternary_layers(model):
        w_p, w_n = layer._bind()
        weight = layer.inner.weight.detach()
        expected = torch.stack([-w_n, torch.zeros_like(w_n), w_p]) / torch.maximum(w_p, w_n)  # float32, as stored
        assert layer.distinct_values() == 3 and float(weight.abs().max()) == 1.0
        assert torch.equal(weight.unique(), expected.sort().values)


def test_ttq_training_is_bit_identical_to_normalising_before_every_forward() -> None:
    """Old semantics: the stored kernel is unnormalised and divided just before the forward."""
    torch.manual_seed(0)
    cfg, _, new_method, new_model, _, new_ctx = _setup("ttq", "resnet18")
    old_model = copy.deepcopy(new_model)
    old_method = build_method(cfg, get_model_spec("resnet18"))
    old_ctx = TrainContext(cfg, old_model, torch.device("cpu"))
    for model in (new_model, old_model):
        _off_unit_scales(model)
    for _, layer in ternary_layers(old_model):
        layer.normalized = False
        layer.requantize()
    new_seen = _train_steps(new_method, new_model, new_ctx, cfg, 3)
    old_seen = _train_steps(old_method, old_model, old_ctx, cfg, 3,
                            before_forward=lambda layers: [layer.normalize() for layer in layers])
    assert all(torch.equal(a, b) for a, b in zip(new_seen, old_seen))
    for (name, a), (_, b) in zip(new_model.state_dict().items(), old_model.state_dict().items()):
        if ".inner.weight" not in name:  # stored kernel: normalised vs not (same values up to the division)
            assert torch.equal(a, b), name


def test_ttq_old_format_checkpoint_evaluates_as_the_training_path() -> None:
    """A checkpoint written with the unnormalised kernels loads to the normalised ones, and loading is idempotent."""
    torch.manual_seed(0)
    cfg, _, method, model, _, ctx = _setup("ttq", "resnet18")
    _off_unit_scales(model)
    _train_steps(method, model, ctx, cfg, 2)
    x = torch.randn(4, 3, 32, 32)
    expected = model.eval()(x)
    old_state = copy.deepcopy(model.state_dict())
    for name, layer in ternary_layers(model):
        w_p, w_n = layer._bind()
        old_state[f"{name}.inner.weight"] = layer.quantized(w_p, w_n)
        assert float(old_state[f"{name}.inner.weight"].abs().max()) != 1.0
    _, _, _, fresh, _, _ = _setup("ttq", "resnet18")
    fresh.load_state_dict(old_state)
    assert torch.equal(fresh.eval()(x), expected)
    fresh.load_state_dict(fresh.state_dict())
    assert torch.equal(fresh.eval()(x), expected)


@pytest.mark.parametrize("name", ["attq", "pttq", "ema_pttq", "ema_pttq_global"])
def test_other_ternary_methods_keep_the_unnormalised_kernel(name: str) -> None:
    cfg, _, method, model, _, ctx = _setup(name, "resnet18")
    _off_unit_scales(model)
    _train_steps(method, model, ctx, cfg, 2)
    for _, layer in ternary_layers(model):
        assert not layer.normalized
        w_p, w_n = layer._bind()
        assert set(layer.inner.weight.unique().tolist()) <= {-float(w_n), 0.0, float(w_p)}
        assert float(layer.inner.weight.abs().max()) == max(float(w_p), float(w_n))
        before = layer.inner.weight.clone()
        layer.load_state_dict(layer.state_dict())
        assert torch.equal(layer.inner.weight, before)


def test_ttq_without_normalisation_keeps_the_unnormalised_kernel() -> None:
    cfg, _, method, model, _, ctx = _setup("ttq", "resnet18", ("method.params.normalize_weights=false",))
    _off_unit_scales(model)
    for _, layer in ternary_layers(model):
        w_p, w_n = layer._bind()
        assert not layer.normalized and torch.equal(layer.inner.weight, layer.quantized(w_p, w_n))
