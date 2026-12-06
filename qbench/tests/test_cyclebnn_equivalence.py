"""CycleBNN vs the original CycleBNN code from ``./temp``: same seed, weights and input, several optimizer steps.

The source side is the repository's own ``BinarizeConv2d`` (``lowbinary/bin_recu.py``) in a tiny network whose forward
passes ``(num_bits, num_grad_bits)`` like the source ResNets, the precision from ``main.py``'s
``cyclic_adjust_precision`` and AdamW over all parameters (``main.py``).  Our side is the registered ``cyclebnn``
method (``prepare``, ``on_step_start``, its optimizer).  Compared exactly after every step: the per-step precision,
the logits and loss, the binary activations and weights entering every binary conv, every gradient (including the
quantized output-gradient path, same RNG seed for its stochastic rounding), every parameter and buffer after the
step, and ``CycleConv.binarized_weight`` against the kernel the source convolved with.  The source quantizers call
``.cuda()``, so the test needs CUDA.
"""
from __future__ import annotations

import copy
from types import SimpleNamespace
from typing import Any

import numpy as np
import pytest
import torch
import torch.nn.functional as F
from torch import nn

from qbench import config as config_mod
from qbench.methods import METHODS, TrainContext
from qbench.methods.binary.cyclebnn import CycleConv
from qbench.models.registry import ModelSpec
from qbench.tests.sources import load_source, source_text, top_level_defs, vendored_body

REPO = "fedeloper_CycleBNN"
TARGETS = ["conv2", "conv3"]
STEPS, TOTAL_STEPS, PERIODS = 4, 8, 2  # cycle length 4: the four steps use 2, 3, 4 and 5 bits


class Tiny(nn.Module):
    """First conv, two body convs with BatchNorm and Hardtanh (the source ResNet block's activation), classifier."""

    def __init__(self, make_conv: Any = nn.Conv2d) -> None:
        super().__init__()
        self.conv1 = nn.Conv2d(3, 8, 3, padding=1, bias=False)
        self.bn1 = nn.BatchNorm2d(8)
        self.conv2 = make_conv(8, 12, 3, stride=2, padding=1, bias=False)
        self.bn2 = nn.BatchNorm2d(12)
        self.conv3 = make_conv(12, 12, 3, padding=1, bias=False)
        self.bn3 = nn.BatchNorm2d(12)
        self.fc = nn.Linear(12, 6)

    def forward(self, x: torch.Tensor, *bits: Any) -> torch.Tensor:
        x = F.hardtanh(self.bn1(self.conv1(x)))
        x = F.hardtanh(self.bn2(self.conv2(x, *bits)))
        x = F.hardtanh(self.bn3(self.conv3(x, *bits)))
        return self.fc(x.mean((2, 3)))


SPEC = ModelSpec("tiny", lambda *_: Tiny(), "conv1", "fc")


class ConvRecorder:
    """Stands in for ``torch.nn.functional`` in a module: records every ``conv2d(input, weight)`` it forwards."""

    def __init__(self) -> None:
        self.calls: list[tuple[torch.Tensor, torch.Tensor]] = []

    def conv2d(self, input: torch.Tensor, weight: torch.Tensor, *args: Any) -> torch.Tensor:  # noqa: A002
        self.calls.append((input.detach().clone(), weight.detach().clone()))
        return F.conv2d(input, weight, *args)

    def __getattr__(self, name: str) -> Any:
        return getattr(F, name)


def _source_schedule() -> Any:
    """``cyclic_adjust_precision`` executed from the source ``main.py`` text (main.py cannot be imported)."""
    namespace: dict[str, Any] = {"np": np, "logging": SimpleNamespace(info=lambda *a: None)}
    exec(top_level_defs(source_text(REPO, "main.py"), ["cyclic_adjust_precision"])["cyclic_adjust_precision"],
         namespace)
    return namespace["cyclic_adjust_precision"]


@pytest.fixture(autouse=True)
def deterministic_cudnn(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(torch.backends.cudnn, "deterministic", True)
    monkeypatch.setattr(torch.backends.cudnn, "benchmark", False)


def test_matches_source(cuda: torch.device, monkeypatch: pytest.MonkeyPatch) -> None:
    source = load_source(REPO, "lowbinary.bin_recu", packages=("lowbinary",))
    from qbench.third_party.cyclebnn import bin_recu as ours_module  # noqa: PLC0415

    lr = 1e-2
    cfg = config_mod.resolve(overrides=["method.name=cyclebnn", "model.name=tiny", "data.name=cifar10", f"optim.lr={lr}",
                                        f"method.params.num_cyclic_period={PERIODS}"])
    method = METHODS["cyclebnn"](cfg, SPEC)
    torch.manual_seed(0)
    plain = Tiny().to(cuda)
    source_model = Tiny(source.BinarizeConv2d).to(cuda)
    for name in TARGETS:  # same weights; the binary layers' alpha (torch.rand init) and buffers are copied below
        getattr(source_model, name).weight.data.copy_(getattr(plain, name).weight.data)
    source_model.load_state_dict({k: v for k, v in plain.state_dict().items() if k.split(".")[0] not in TARGETS},
                                 strict=False)
    our_model = method.prepare(copy.deepcopy(plain), 0).to(cuda)
    for name in TARGETS:
        getattr(our_model, name).alpha.data.copy_(getattr(source_model, name).alpha.data)
    source_opt = torch.optim.AdamW(source_model.parameters(), lr, weight_decay=cfg.optim.weight_decay)
    our_opt = method.build_optimizer(our_model, cfg.optim)
    stage = method.stages()[0]
    ctx = TrainContext(cfg, our_model, cuda, stage=stage, steps_per_epoch=TOTAL_STEPS // stage.epochs)
    args = SimpleNamespace(is_cyclic_precision=True, cyclic_num_bits_schedule=[2, 6],
                           cyclic_num_grad_bits_schedule=[8, 8], eval_every=1, num_bits=0, num_grad_bits=0)
    schedule = _source_schedule()
    recorders = {"source": ConvRecorder(), "ours": ConvRecorder()}
    monkeypatch.setattr(source, "F", recorders["source"])
    monkeypatch.setattr(ours_module, "F", recorders["ours"])

    generator = torch.Generator().manual_seed(1)
    seen_bits = []
    for step in range(STEPS):
        x = torch.randn(16, 3, 8, 8, generator=generator).to(cuda)
        y = torch.randint(0, 6, (16,), generator=generator).to(cuda)
        schedule(args, step, int(TOTAL_STEPS / PERIODS))
        ctx.global_step = step
        method.on_step_start(ctx)
        layers = [getattr(our_model, n) for n in TARGETS]
        assert all(layer._bits == (args.num_bits, args.num_grad_bits) for layer in layers), f"step {step}: bits"
        seen_bits.append(float(args.num_bits))
        for side, model, opt, bits in (("source", source_model, source_opt, (args.num_bits, args.num_grad_bits)),
                                       ("ours", our_model, our_opt, ())):
            torch.manual_seed(100 + step)  # stochastic rounding of the quantized output gradient
            recorders[side].calls.clear()
            logits = model(x, *bits)
            loss = F.cross_entropy(logits, y)
            opt.zero_grad(set_to_none=True)
            loss.backward()
            recorders[side].grads = {n: p.grad.clone() for n, p in model.named_parameters()}
            recorders[side].logits = logits.detach()
            recorders[side].kernels = [layer.binarized_weight() for layer in layers] if side == "ours" else []
            opt.step()
        src, our = recorders["source"], recorders["ours"]
        assert torch.equal(src.logits, our.logits), f"step {step}: logits"
        assert len(src.calls) == len(our.calls) == len(TARGETS)
        for (sa, sw), (oa, ow), kernel in zip(src.calls, our.calls, our.kernels):
            assert torch.equal(sa, oa) and torch.equal(sw, ow), f"step {step}: binary activations / weights"
            assert set(sw.unique().tolist()) <= {-1.0, 0.0, 1.0} and set(sa.unique().tolist()) <= {-1.0, 0.0, 1.0}
            assert torch.equal(kernel, sw)
        assert src.grads.keys() == our.grads.keys()
        for name in src.grads:
            assert torch.equal(src.grads[name], our.grads[name]), f"step {step}: grad {name}"
        ours_state = our_model.state_dict()
        for key, value in source_model.state_dict().items():
            assert torch.equal(value, ours_state[key]), f"step {step}: {key}"
    assert seen_bits == [2.0, 3.0, 4.0, 5.0]


def test_schedule_over_a_run() -> None:
    """``num_cyclic_period`` cosine cycles from 2 to 6 bits over the whole run; gradients stay at 8 bits."""
    cfg = config_mod.resolve(overrides=["method.name=cyclebnn", "model.name=tiny", "data.name=cifar10"])
    method = METHODS["cyclebnn"](cfg, SPEC)
    total = 800
    bits = [method.precision(step, total) for step in range(total)]
    assert {float(g) for _, g in bits} == {8.0}
    weights = np.array([float(b) for b, _ in bits])
    assert weights.min() == 2.0 and weights.max() == 6.0
    assert (weights[::100] == 2.0).all()  # each of the 8 cycles restarts at the minimum
    assert weights.reshape(8, 100)[:, :-1].tolist() == [weights[:99].tolist()] * 8


def test_layer_state_round_trip(cuda: torch.device) -> None:
    """The precision lives in buffers: a reloaded layer convolves at the saved precision."""
    layer = CycleConv(nn.Conv2d(4, 4, 3, padding=1, bias=False)).to(cuda)
    layer.set_precision(np.float64(5.0), np.float64(8.0))
    fresh = CycleConv(nn.Conv2d(4, 4, 3, padding=1, bias=False)).to(cuda)
    fresh.load_state_dict(layer.state_dict())
    assert fresh._bits == (5.0, 8.0) and isinstance(fresh._bits[0], np.float64)
    x = torch.randn(2, 4, 6, 6, device=cuda)
    layer.eval(), fresh.eval()
    assert torch.equal(layer(x), fresh(x))


def test_vendored_files_are_verbatim() -> None:
    assert vendored_body("cyclebnn/bin_recu.py") == source_text(REPO, "lowbinary/bin_recu.py")
    from qbench.config import REPO_ROOT  # noqa: PLC0415
    vendored = (REPO_ROOT / "qbench/third_party/cyclebnn/schedule.py").read_text()
    names = ["cyclic_adjust_precision"]
    assert top_level_defs(vendored, names) == top_level_defs(source_text(REPO, "main.py"), names)
