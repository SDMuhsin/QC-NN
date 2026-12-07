"""Binary methods inside the framework: recipes, layer swap on every model, statistics, method state, resume, eval."""
from __future__ import annotations

import json

import pytest
import torch
import torch.nn.functional as F
from torch import nn

from qbench import config as config_mod
from qbench.config import Config
from qbench.data import get_dataset_spec
from qbench.engine.run_eval import evaluate_run
from qbench.methods import TrainContext, build_method
from qbench.methods.binary.cyclebnn import CycleConv
from qbench.methods.binary.es_mapping import ESBinaryConv
from qbench.methods.binary.esbnn import binary_convs, forward_kernel
from qbench.models import build_model, get_model_spec
from qbench.tests.test_engine import _assert_same_run, _train_interrupted, _with

MODELS = ["resnet18", "bnext_tiny", "fasternet_t0", "fasternet_t0_bn"]
RECIPES = {"cyclebnn": ("adamw", 1e-3, 1e-5, "cosine"), "esbnn": ("adamw", 1e-3, 0.0, "cosine"),
           "fsg": ("adam", 1e-3, 0.0, "step")}


def _setup(name: str, model_name: str, device: torch.device, *extra: str):
    cfg = config_mod.resolve(overrides=[f"method.name={name}", f"model.name={model_name}", "data.name=cifar10",
                                        "train.epochs=5", *extra])
    spec = get_model_spec(model_name)
    method = build_method(cfg, spec).to(device)
    model = build_model(model_name, get_dataset_spec("cifar10"))
    targets = method.target_layers(model)
    model = method.prepare(model, 0).to(device)
    stage = method.stages()[0]
    optimizer = method.build_optimizer(model, stage.optim)
    ctx = TrainContext(cfg, model, device, stage=stage, steps_per_epoch=10, optimizer=optimizer)
    return cfg, spec, method, model, targets, ctx


def _steps(method, model: nn.Module, ctx: TrainContext, n: int) -> list[float]:
    model.train()
    method.on_epoch_start(ctx)
    x, y = torch.randn(4, 3, 32, 32, device=ctx.device), torch.randint(0, 10, (4,), device=ctx.device)
    losses = []
    for step in range(n):
        ctx.step = ctx.global_step = step
        method.on_step_start(ctx)
        loss = F.cross_entropy(model(x), y)
        ctx.optimizer.zero_grad(set_to_none=True)
        loss.backward()
        method.after_backward(ctx)
        ctx.optimizer.step()
        method.on_step_end(ctx)
        losses.append(float(loss))
    return losses


@pytest.mark.parametrize("name", sorted(RECIPES))
def test_recipe_defaults(name: str) -> None:
    cfg = config_mod.resolve(overrides=[f"method.name={name}", "data.name=cifar10", "train.epochs=5"])
    assert (cfg.optim.name, cfg.optim.lr, cfg.optim.weight_decay, cfg.sched.name) == RECIPES[name]
    stage = build_method(cfg, get_model_spec("resnet18")).stages()[0]
    if name == "esbnn":
        assert cfg.train.grad_clip == 5.0 and cfg.sched.min_lr == 1e-7
        assert stage.sched.warmup_epochs == pytest.approx(5 / 512 * 5)
    if name == "fsg":
        assert stage.sched.milestones == [2, 3, 5] and stage.sched.gamma == 0.1


@pytest.mark.parametrize("model_name", MODELS)
def test_cyclebnn_swap_and_steps(model_name: str, cuda: torch.device) -> None:
    cfg, spec, method, model, targets, ctx = _setup("cyclebnn", model_name, cuda)
    assert [n for n, m in model.named_modules() if isinstance(m, CycleConv)] == targets
    assert not isinstance(model.get_submodule(spec.first_layer), CycleConv)
    if model_name == "resnet18":  # its ReLUs become the source ResNets' Hardtanh
        assert not any(isinstance(m, nn.ReLU) for m in model.modules())
        assert sum(isinstance(m, nn.Hardtanh) for m in model.modules()) == 9
    assert all(torch.isfinite(torch.tensor(v)) for v in _steps(method, model, ctx, 2))
    stats = method.stats(model)
    assert stats["num_bits"] == 2.0 and stats["num_grad_bits"] == 8.0 and 0.3 < stats["plus_one"] < 0.7
    assert sum(k.startswith("plus_one/") for k in stats) == len(targets)


@pytest.mark.parametrize("model_name", MODELS)
def test_esbnn_swap_and_steps(model_name: str) -> None:
    cpu = torch.device("cpu")
    cfg, spec, method, model, targets, ctx = _setup("esbnn", model_name, cpu,
                                                    "method.params.fix_temperature_curriculum=false")
    fp = build_model(model_name, get_dataset_spec("cifar10"))
    layers = binary_convs(model)
    assert len(layers) == len(targets)
    if model_name != "bnext_tiny":  # each target conv became an ES layer with the same number of binary weights
        assert all(isinstance(model.get_submodule(n), ESBinaryConv) for n in targets)
        assert all(model.get_submodule(n).binary_conv.weight.numel() == fp.get_submodule(n).weight.numel()
                   for n in targets)
    groups = method.param_groups(model, cfg.optim)
    assert sum(len(g["params"]) for g in groups) == len(list(model.parameters()))
    assert all(torch.isfinite(torch.tensor(v)) for v in _steps(method, model, ctx, 2))
    stats = method.stats(model)
    assert stats["temperature"] == 1.0 and stats["binary_fraction"] < 0.01  # the source: real-valued kernels
    assert model(torch.randn(2, 3, 32, 32)).shape == (2, 10)


def test_esbnn_fixed_curriculum_binarizes() -> None:
    torch.manual_seed(0)  # binary_fraction counts |kernel| == 1: independent of earlier tests' RNG use
    cfg, _, method, model, _, ctx = _setup("esbnn", "resnet18", torch.device("cpu"),
                                           "method.params.fix_temperature_curriculum=true")
    assert method.temperature(0, 5) == 1.0 and method.temperature(1, 5) == pytest.approx(0.9 ** (512 / 5))
    ctx.epoch = 2
    method.on_epoch_start(ctx)
    assert method.stats(model)["binary_fraction"] == 1.0  # 0.9 ** 204.8 < 1e-7: sign kernels
    assert method.deployable(model)
    assert all(set(forward_kernel(conv).unique().tolist()) <= {-1.0, 0.0, 1.0} for _, conv in binary_convs(model))


def test_esbnn_is_deployable_only_when_every_kernel_is_binary() -> None:
    torch.manual_seed(0)
    _, _, method, model, _, ctx = _setup("esbnn", "resnet18", torch.device("cpu"))
    method.on_epoch_start(ctx)  # epoch 0: temperature 1, real-valued kernels
    assert not method.deployable(model)
    ctx.epoch = 2
    method.on_epoch_start(ctx)
    assert method.deployable(model)


def test_esbnn_rejects_fp_init() -> None:
    cfg = config_mod.resolve(overrides=["method.name=esbnn", "data.name=cifar10"])
    method = build_method(cfg, get_model_spec("resnet18"))
    model = build_model("resnet18", get_dataset_spec("cifar10"))
    with pytest.raises(ValueError, match="from scratch"):
        method.load_init(model, model.state_dict())


@pytest.mark.parametrize("model_name", MODELS)
def test_fsg_swap(model_name: str, cuda: torch.device) -> None:
    pytest.importorskip("mamba_ssm")
    from qbench.methods.binary.fsg import FSGConv  # noqa: PLC0415
    cfg, spec, method, model, targets, ctx = _setup("fsg", model_name, cuda)
    assert [n for n, m in model.named_modules() if isinstance(m, FSGConv)] == targets
    assert method.modules["slow"].layer_embedding.num_embeddings == len(targets)
    assert {id(p) for g in method.param_groups(model, cfg.optim) for p in g["params"]} == \
        {id(p) for p in model.parameters()}  # the meta-networks have their own optimizers
    if model_name != "bnext_tiny":  # BNext-Tiny's 9.4 M-weight convs: see the README (memory)
        before = {n: p.detach().clone() for n, p in model.named_parameters()}
        _steps(method, model, ctx, 1)
        assert all(torch.equal(before[n], p) for n, p in model.named_parameters())  # step 1 only records
        _steps(method, model, ctx, 1)
        assert any(not torch.equal(before[n], p) for n, p in model.named_parameters())
        stats = method.stats(model)
        assert 0.3 < stats["plus_one"] < 0.7 and stats["meta/fast_abs"] > 0 and stats["meta/slow_abs"] > 0


def test_fsg_steps_with_channels_last_weights(cuda: torch.device) -> None:
    """ImageNet trains channels_last: the source's ``grad.view(-1, 1)`` needs the recorded tensors contiguous."""
    pytest.importorskip("mamba_ssm")
    cfg, spec, method, model, targets, ctx = _setup("fsg", "fasternet_t0", cuda, "method.params.length=1")
    model.to(memory_format=torch.channels_last)
    _steps(method, model, ctx, 2)
    assert method.stats(model)["meta/fast_abs"] > 0


def test_fsg_state_round_trip(cuda: torch.device) -> None:
    """A reloaded method state reproduces the next step's meta-gradients (the generation is deterministic)."""
    pytest.importorskip("mamba_ssm")
    cfg, spec, method, model, targets, ctx = _setup("fsg", "fasternet_t0", cuda)
    _steps(method, model, ctx, 3)
    state = method.state_dict()
    other = build_method(cfg, spec).to(cuda)
    other_model = other.prepare(build_model("fasternet_t0", get_dataset_spec("cifar10")), 0).to(cuda)
    other_model.load_state_dict(model.state_dict())
    other.load_state_dict(state)
    for m, net in ((method, model), (other, other_model)):
        m.on_step_start(TrainContext(cfg, net, cuda, optimizer=ctx.optimizer))
    for name in targets:
        a, b = model.get_submodule(name).step_meta, other_model.get_submodule(name).step_meta
        assert torch.equal(a[0][1], b[0][1]) and torch.equal(a[1][1], b[1][1])


@pytest.mark.parametrize("name", ["cyclebnn", "esbnn"])
def test_interrupted_run_resumes_exactly_and_evaluates(name: str, synth_cfg: Config, cuda: torch.device,
                                                       monkeypatch: pytest.MonkeyPatch) -> None:
    from qbench.engine.trainer import Trainer  # noqa: PLC0415
    cfg = _with(synth_cfg, method={"name": name}, optim={"name": "adamw", "lr": 1e-3, "weight_decay": 0.0})
    Trainer(_with(cfg, run={"name": "full"}), cuda).fit()
    _train_interrupted(_with(cfg, run={"name": "resumed"}), cuda, 0, monkeypatch)
    full = cfg.run_dir.parent / "full"
    _assert_same_run(full, cfg.run_dir.parent / "resumed")
    last = json.loads((full / "metrics.jsonl").read_text().splitlines()[-1])
    assert evaluate_run(full, "val", "last", cuda)["acc1"] == last["val"]["acc1"]
