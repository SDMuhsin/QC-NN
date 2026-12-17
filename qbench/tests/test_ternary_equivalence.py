"""Ternary methods vs the original experiment code from ``./temp``: same seed, weights and input, several steps.

For each method the source's ``Experiment`` (built without its data pipeline) runs ``createOptimizer`` and
``optimize_step`` on a tiny network; our method runs ``prepare`` / ``on_stage_start`` / hooks / optimizer on a deep copy.
Compared after every step, with exact equality: the logits and loss, the quantized kernels, the full-precision
kernels, the scales, the thresholds, the gradients of those three, the EMA state and every other parameter / buffer.
The vendored methods are also checked to be textually identical to the source methods.
"""
from __future__ import annotations

import ast
import copy
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
import torch
import torch.nn.functional as F
from torch import nn

from qbench import config as config_mod
from qbench.config import REPO_ROOT
from qbench.methods import METHODS, TrainContext
from qbench.models.registry import ModelSpec
from qbench.tests.sources import load_source

EMA_REPO, ATTQ_REPO = "SDMuhsin_EMA-pTTQ", "yamilvindas_aTTQ"
TARGETS = ["conv2", "conv3"]
STEPS = 4


class Tiny(nn.Module):
    """First conv, two body convs with BatchNorm, classifier."""

    def __init__(self) -> None:
        super().__init__()
        self.conv1 = nn.Conv2d(3, 8, 3, padding=1, bias=False)
        self.bn1 = nn.BatchNorm2d(8)
        self.conv2 = nn.Conv2d(8, 12, 3, padding=1, bias=False)
        self.bn2 = nn.BatchNorm2d(12)
        self.conv3 = nn.Conv2d(12, 12, 3, padding=1, bias=False)
        self.bn3 = nn.BatchNorm2d(12)
        self.fc = nn.Linear(12, 6)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x = F.relu(self.bn1(self.conv1(x)))
        x = F.relu(self.bn2(self.conv2(x)))
        x = F.relu(self.bn3(self.conv3(x)))
        return self.fc(x.mean((2, 3)))


SPEC = ModelSpec("tiny", lambda *_: Tiny(), "conv1", "fc")
DEVICES = ["cpu"] + (["cuda"] if torch.cuda.is_available() else [])


# ------------------------------------------------------------------------------------------- source side
def _source_groups(model: Tiny) -> dict[str, dict[str, list[nn.Parameter]]]:
    """The source's parameter groups (``ToQuantize`` must be the second one, ``optimize_step`` indexes it)."""
    body = {id(getattr(model, n).weight) for n in TARGETS}
    rest = [p for p in model.parameters() if id(p) not in body]
    return {"Rest": {"params": rest}, "ToQuantize": {"params": [getattr(model, n).weight for n in TARGETS]}}


def _source_experiment(cls: type, model: Tiny, device: str, **attrs: Any) -> Any:
    """An ``Experiment`` instance with just the attributes the quantization code reads."""
    exp = cls.__new__(cls)
    exp.__dict__.update(model=model, device=torch.device(device), optimize_alpha=False, model_type="2DCNN",
                        learn_pruning_function_params=True, parameters_exp={}, _current_layer_id=0,
                        names_params_to_be_quantized=[f"{n}.weight" for n in TARGETS], **attrs)
    return exp


def _ttq_source(model: Tiny, device: str, p: dict[str, Any], lr: float) -> tuple[Any, Callable[[], None]]:
    mod = load_source(EMA_REPO, "src.Experiments.experiment_TTQ")
    exp = _source_experiment(mod.Experiment, model, device, lr=lr, t=p["t"])
    return exp, lambda: exp.normalize_weights(per_channel_norm=False) if p["normalize_weights"] else None


def _pttq_source(model: Tiny, device: str, p: dict[str, Any], lr: float, ema: bool) -> tuple[Any, Callable[[], None]]:
    mod = load_source(EMA_REPO, "src.Experiments.experiment_pTTQ_experimental" if ema else
                      "src.Experiments.experiment_pTTQ")
    if ema and hasattr(mod.pruning_function_pTTQ_experimental, "ema_states"):
        del mod.pruning_function_pTTQ_experimental.ema_states
    function = mod.pruning_function_pTTQ_experimental if ema else mod.pruning_function_pTTQ
    exp = _source_experiment(
        mod.Experiment, model, device, lr=lr, lr_wn_wp=p["lr_scales"] or lr, lr_thresh=p["lr_thresholds"] or lr,
        lr_alpha=lr, k=p["k"], beta=p.get("beta", 0.9), alpha=p["alpha"], init_x=p["init_x"], init_y=p["init_y"],
        pruning_function=function, pruning_function_type="experimental" if ema else "manessi_asymmetric_pTTQ",
        optimizer_pruning_params=torch.optim.Adamax)
    exp.parameters_exp = {"smart_initial_scales": p["smart_initial_scales"]}
    return exp, lambda: None


def _attq_source(model: Tiny, device: str, p: dict[str, Any], lr: float) -> tuple[Any, Callable[[], None]]:
    mod = load_source(ATTQ_REPO, "src.Experiments.experiment_aTTQ")
    return _source_experiment(mod.Experiment, model, device, lr=lr, t_min=p["t_min"], t_max=p["t_max"]), lambda: None


def _make_source(name: str, model: Tiny, device: str, p: dict[str, Any], lr: float) -> tuple[Any, Callable[[], None]]:
    return {"ttq": lambda: _ttq_source(model, device, p, lr), "attq": lambda: _attq_source(model, device, p, lr),
            "pttq": lambda: _pttq_source(model, device, p, lr, False),
            "ema_pttq_global": lambda: _pttq_source(model, device, p, lr, True)}[name]()


def _source_state(exp: Any, name: str) -> dict[str, list[torch.Tensor | None]]:
    state = {"kernel": [p.data for p in exp.optimizer.param_groups[1]["params"]],
             "fp": [p.data for p in exp.optimizer_fp.param_groups[0]["params"]],
             "fp_grad": [p.grad for p in exp.optimizer_fp.param_groups[0]["params"]],
             "scales": [p.data for p in exp.optimizer_sf.param_groups[0]["params"]],
             "scales_grad": [p.grad for p in exp.optimizer_sf.param_groups[0]["params"]]}
    if name in ("pttq", "ema_pttq_global"):
        state["thresholds"] = [p.data for p in exp.optimizer_t.param_groups[0]["params"]]
        state["thresholds_grad"] = [p.grad for p in exp.optimizer_t.param_groups[0]["params"]]
    return state


def _our_state(model: nn.Module, name: str) -> dict[str, list[torch.Tensor | None]]:
    layers = [model.get_submodule(n) for n in TARGETS]
    state = {"kernel": [m.inner.weight.data for m in layers], "fp": [m.weight_fp.data for m in layers],
             "fp_grad": [m.weight_fp.grad for m in layers], "scales": [m.scales.data for m in layers],
             "scales_grad": [m.scales.grad for m in layers]}
    if name in ("pttq", "ema_pttq_global"):
        state["thresholds"] = [m.thresholds.data for m in layers]
        state["thresholds_grad"] = [m.thresholds.grad for m in layers]
    return state


# ------------------------------------------------------------------------------------------- the comparison
@pytest.fixture(autouse=True)
def deterministic_cudnn(monkeypatch: pytest.MonkeyPatch) -> None:
    """cuDNN's default weight-gradient kernels are not run-to-run reproducible (about 1e-7 relative)."""
    monkeypatch.setattr(torch.backends.cudnn, "deterministic", True)
    monkeypatch.setattr(torch.backends.cudnn, "benchmark", False)


@pytest.mark.parametrize("device", DEVICES)
@pytest.mark.parametrize("name, overrides", [
    ("ttq", {}),
    ("ttq", {"normalize_weights": False, "t": 0.3}),
    ("pttq", {}),
    ("pttq", {"alpha": 3000.0, "k": 1.5, "init_x": 0.4, "init_y": 0.9, "lr_scales": 3e-3, "lr_thresholds": 2e-3}),
    ("pttq", {"smart_initial_scales": True, "alpha": 3000.0}),
    ("ema_pttq_global", {}),
    ("ema_pttq_global", {"alpha": 3000.0, "k": 1.5, "beta": 0.7, "init_x": 0.4, "init_y": 0.9, "lr_scales": 3e-3}),
    ("ema_pttq_global", {"smart_initial_scales": True, "alpha": 3000.0}),
    ("attq", {}),
    ("attq", {"t_min": -0.5, "t_max": 1.0}),
])
def test_matches_source(name: str, overrides: dict[str, Any], device: str) -> None:
    lr = 1e-2
    cfg = config_mod.resolve(overrides=[f"method.name={name}", "data.name=cifar10", f"optim.lr={lr}",
                                        "method.params.fix_scale_sign=false"]
                             + [f"method.params.{k}={v}" for k, v in overrides.items()])
    method = METHODS[name](cfg, SPEC)
    params = {**vars(method.params)}
    torch.manual_seed(0)
    base = Tiny().to(device)
    source_model, our_model = copy.deepcopy(base), copy.deepcopy(base)
    exp, source_normalize = _make_source(name, source_model, device, params, lr)
    exp.createOptimizer(_source_groups(source_model))

    method.to(torch.device(device))
    method.prepare(our_model, 0)
    ctx = TrainContext(cfg, our_model, torch.device(device))
    method.on_stage_start(ctx)
    optimizer = method.build_optimizer(our_model, cfg.optim)
    ema = _ema_states(name)

    generator = torch.Generator().manual_seed(1)
    for step in range(STEPS):
        x = torch.randn(16, 3, 8, 8, generator=generator).to(device)
        y = torch.randint(0, 6, (16,), generator=generator).to(device)
        source_normalize()
        method.on_step_start(ctx)  # no-op for every ternary method: the kernel is stored as the forward uses it
        source_logits, our_logits = source_model(x), our_model(x)
        assert torch.equal(source_logits, our_logits), f"step {step}: logits"
        source_loss, our_loss = F.cross_entropy(source_logits, y), F.cross_entropy(our_logits, y)
        assert torch.equal(source_loss, our_loss)
        exp.optimize_step(source_loss)
        source_normalize()  # the source normalises before its next forward; ours stores the normalised kernel already
        optimizer.zero_grad(set_to_none=True)
        our_loss.backward()
        method.after_backward(ctx)
        optimizer.step()
        method.on_step_end(ctx)
        _assert_equal_states(_source_state(exp, name), _our_state(our_model, name), step)
        _assert_equal_others(source_model, our_model, step)
        if ema is not None:
            _assert_equal_ema(ema(), step)
    for layer in (our_model.get_submodule(n) for n in TARGETS):  # the comparison was not between trivial tensors
        assert 0.05 < layer.sparsity() < 0.95 and layer.distinct_values() == 3
        assert not torch.equal(layer.weight_fp.data, layer.inner.weight.data)


def _ema_states(name: str) -> Callable[[], tuple[dict, dict]] | None:
    if name != "ema_pttq_global":
        return None
    from qbench.third_party.ema_pttq import model_compression as ours  # noqa: PLC0415
    mod = load_source(EMA_REPO, "src.Experiments.experiment_pTTQ_experimental")
    return lambda: (mod.pruning_function_pTTQ_experimental.ema_states, ours.pruning_function_pTTQ_experimental.ema_states)


def _assert_equal_states(source: dict, ours: dict, step: int) -> None:
    for key, tensors in source.items():
        for i, (a, b) in enumerate(zip(tensors, ours[key])):
            assert a is not None and b is not None and torch.equal(a, b), f"step {step}: {key}[{i}]\n{a}\n{b}"


def _assert_equal_others(source: nn.Module, ours: nn.Module, step: int) -> None:
    ours_state = ours.state_dict()
    for key, value in source.state_dict().items():
        mapped = key.replace(".weight", ".inner.weight") if key.split(".")[0] in TARGETS else key
        assert torch.equal(value, ours_state[mapped]), f"step {step}: {key}"


def _assert_equal_ema(states: tuple[dict, dict], step: int) -> None:
    source, ours = states
    assert source.keys() == ours.keys() == set(range(len(TARGETS)))
    for layer in source:
        for a, b in zip(source[layer], ours[layer]):
            assert torch.equal(a, b), f"step {step}: EMA state of layer {layer}"


# ------------------------------------------------------------------------------------------- verbatim vendoring
VENDORED = [
    ("ema_pttq", "TTQRules", EMA_REPO, "experiment_TTQ.py", ["quantize", "get_grads", "initial_scales"]),
    ("ema_pttq", "PTTQRules", EMA_REPO, "experiment_pTTQ.py",
     ["quantize", "get_grads", "initial_scales", "initial_thresholds"]),
    ("ema_pttq", "EmaPTTQRules", EMA_REPO, "experiment_pTTQ_experimental.py",
     ["quantize", "get_grads", "initial_scales", "initial_thresholds"]),
    ("attq", "ATTQRules", ATTQ_REPO, "experiment_aTTQ.py", ["quantize", "get_grads"]),
    ("attq", "ATTQRules", ATTQ_REPO, "experiment_TTQ.py", ["initial_scales"]),
]


def _methods(path: Path, class_name: str, names: list[str]) -> dict[str, str]:
    text = path.read_text()
    tree = ast.parse(text)
    cls = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == class_name)
    lines = text.splitlines()
    return {f.name: "\n".join(lines[f.lineno - 1:f.end_lineno]) for f in cls.body
            if isinstance(f, ast.FunctionDef) and f.name in names}


@pytest.mark.parametrize("package, rules_class, repo, source_file, names", VENDORED)
def test_vendored_methods_are_verbatim(package: str, rules_class: str, repo: str, source_file: str,
                                       names: list[str]) -> None:
    source = REPO_ROOT / "temp" / repo / "src" / "Experiments" / source_file
    if not source.exists():
        pytest.skip(f"source clone {source} not present")
    vendored = _methods(REPO_ROOT / "qbench/third_party" / package / "rules.py", rules_class, names)
    assert vendored.keys() == set(names)
    assert vendored == _methods(source, "Experiment", names)


def test_vendored_model_compression_is_verbatim() -> None:
    source = REPO_ROOT / "temp" / EMA_REPO / "src/utils/model_compression.py"
    if not source.exists():
        pytest.skip(f"source clone {source} not present")
    vendored = (REPO_ROOT / "qbench/third_party/ema_pttq/model_compression.py").read_text()
    assert vendored.split("Everything below this header is the original file.\n", 1)[1] == source.read_text()


