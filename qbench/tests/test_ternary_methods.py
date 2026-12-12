"""Ternary methods inside the framework: layer swap on every model, optimizer groups, statistics, state, resume."""
from __future__ import annotations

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
