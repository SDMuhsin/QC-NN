"""FSG vs the original FSG code from ``./temp``: same seed, weights, meta-networks and input, several steps.

The source side is the repository's own ``MetaQuantConv`` layers in a tiny network whose forward passes the meta-
gradient dictionaries like the source ResNets, its ``MetaMambaHistory`` / ``MetaMultiFC`` meta-networks, its
``meta_fast_slow_gradient_generation``, ``Adam.get_refine_gradient`` and ``update_parameters``, driven by the body of
``meta-quantize.py``'s training loop (copied below: the script itself cannot be imported).  Our side is the registered
``fsg`` method (``prepare``, ``on_step_start``, ``after_backward``, its optimizer).  Compared after every step: the
fast / slow meta-gradients, the logits and loss, the pre-quantized and binary weights, the natural gradients the layers
record, every network parameter, the meta-network parameters and their gradients, and the gradient history.

Equality is exact except for the slow (Mamba) meta-network: ``mamba_ssm``'s selective-scan backward kernel
accumulates with atomics, so two identical backward passes differ in the last bits (about 1e-7 relative, measured
between two source runs as well); its parameter gradients, and everything downstream of them from the next step on,
are compared with a tight tolerance.  Needs CUDA and ``mamba_ssm`` (the meta-networks call ``.cuda()``).
"""
from __future__ import annotations

import copy
from typing import Any

import pytest
import torch
import torch.nn.functional as F
from torch import nn

from qbench import config as config_mod
from qbench.methods import METHODS, TrainContext
from qbench.models.registry import ModelSpec
from qbench.tests.sources import load_source, source_text, top_level_defs

pytest.importorskip("mamba_ssm")
REPO, PACKAGES = "two-tiger_FSG", ("utils", "meta_utils")
TARGETS = ["conv2", "conv3"]
STEPS = 6  # the gradient history reaches its full length (5) at step 5
TOL = {"rtol": 1e-5, "atol": 1e-8}


class Tiny(nn.Module):
    """First conv, two body convs with BatchNorm, classifier; ``make`` builds the body convs (default nn.Conv2d)."""

    def __init__(self, make: Any = nn.Conv2d) -> None:
        super().__init__()
        self.conv1 = nn.Conv2d(3, 8, 3, padding=1, bias=False)
        self.bn1 = nn.BatchNorm2d(8)
        self.conv2 = make(8, 12, 3, stride=2, padding=1, bias=False)
        self.bn2 = nn.BatchNorm2d(12)
        self.conv3 = make(12, 12, 3, padding=1, bias=False)
        self.bn3 = nn.BatchNorm2d(12)
        self.fc = nn.Linear(12, 6)
        self.layer_name_list = [[name, [name]] for name in TARGETS]  # read by the source functions

    def forward(self, x: torch.Tensor, quantized_type: str | None = None, meta_grad_dict: dict | None = None,
                slow_grad_dict: dict | None = None, lr: float = 1e-3) -> torch.Tensor:
        """As the source ResNets: a layer gets its meta-gradients when both dictionaries hold them."""
        x = F.relu(self.bn1(self.conv1(x)))
        for name, bn in (("conv2", self.bn2), ("conv3", self.bn3)):
            layer = getattr(self, name)
            if meta_grad_dict and name in meta_grad_dict and name in slow_grad_dict:
                x = layer(x=x, quantized_type=quantized_type, meta_grad=meta_grad_dict[name],
                          slow_grad=slow_grad_dict[name], lr=lr)
            elif quantized_type is not None:
                x = layer(x, quantized_type)
            else:
                x = layer(x)
            x = F.relu(bn(x))
        return self.fc(x.mean((2, 3)))


SPEC = ModelSpec("tiny", lambda *_: Tiny(), "conv1", "fc")


class SourceRun:
    """The source's objects and the body of ``meta-quantize.py``'s training loop (``MetaFastAndSlow``, no LoRA)."""

    def __init__(self, plain: Tiny, device: torch.device, lr: float) -> None:
        modules = load_source(REPO, "meta_utils.meta_quantized_module", PACKAGES)
        network = load_source(REPO, "meta_utils.meta_network", PACKAGES)
        self.helpers = load_source(REPO, "meta_utils.helpers", PACKAGES)
        adam = load_source(REPO, "meta_utils.adam", PACKAGES)
        self.net = Tiny(lambda *a, **k: modules.MetaQuantConv(*a, **k, bitW=1, alpha=0.9)).to(device)
        for name in TARGETS:
            getattr(self.net, name).weight.data.copy_(getattr(plain, name).weight.data)
        self.net.load_state_dict({k: v for k, v in plain.state_dict().items() if k.split(".")[0] not in TARGETS},
                                 strict=False)
        self.slow = network.MetaMambaHistory(num_layers=len(TARGETS), d_model=1, d_state=16, d_conv=8,
                                             expand=100).to(device)
        self.fast = network.MetaMultiFC(hidden_size=100, use_nonlinear=None).to(device)
        self.slow_optimizer = torch.optim.Adam(self.slow.parameters(), lr=1e-3, weight_decay=0)
        self.fast_optimizer = torch.optim.Adam(self.fast.parameters(), lr=1e-2, weight_decay=0)
        self.optimizee = adam.Adam(self.net.parameters(), lr=lr)
        self.fast_grads: dict = {}
        self.slow_grads: dict = {}
        self.history: dict = {}

    def step(self, batch_idx: int, inputs: torch.Tensor, targets: torch.Tensor) -> torch.Tensor:
        self.fast_optimizer.zero_grad()
        self.slow_optimizer.zero_grad()
        if batch_idx != 0:
            self.fast_grads, self.slow_grads, self.history, _ = self.helpers.meta_fast_slow_gradient_generation(
                self.fast, self.slow, self.net, "MetaFastAndSlow", self.history, False, {}, length=5)
        outputs = self.net(inputs, quantized_type="dorefa", meta_grad_dict=self.fast_grads,
                           slow_grad_dict=self.slow_grads, lr=self.optimizee.param_groups[0]["lr"])
        self.optimizee.zero_grad()
        losses = nn.CrossEntropyLoss()(outputs, targets)
        losses.backward()
        self.fast_optimizer.step()
        self.slow_optimizer.step()
        if len(self.fast_grads) != 0:
            for name in TARGETS:
                layer = getattr(self.net, name)
                layer.weight.grad.data = layer.calibration * self.fast_grads[name][1].data
            self.optimizee.get_refine_gradient()
            self.helpers.update_parameters(self.net, lr=self.optimizee.param_groups[0]["lr"])
        return outputs.detach()


def _close(a: torch.Tensor, b: torch.Tensor, exact: bool) -> bool:
    return torch.equal(a, b) if exact else torch.allclose(a, b, **TOL)


@pytest.fixture(autouse=True)
def deterministic_cudnn(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(torch.backends.cudnn, "deterministic", True)
    monkeypatch.setattr(torch.backends.cudnn, "benchmark", False)


@pytest.mark.parametrize("checkpoint_meta", [True, False])
def test_matches_source(cuda: torch.device, checkpoint_meta: bool) -> None:
    lr = 1e-3
    cfg = config_mod.resolve(overrides=["method.name=fsg", "model.name=tiny", "data.name=cifar10", "train.amp='off'",
                                        f"method.params.checkpoint_meta={str(checkpoint_meta).lower()}"])
    method = METHODS["fsg"](cfg, SPEC).to(cuda)
    torch.manual_seed(0)
    plain = Tiny().to(cuda)
    source = SourceRun(plain, cuda, lr)
    model = method.prepare(copy.deepcopy(plain), 0).to(cuda)
    method.modules["slow"].load_state_dict(source.slow.state_dict())
    method.modules["fast"].load_state_dict(source.fast.state_dict())
    optimizer = method.build_optimizer(model, cfg.optim)
    ctx = TrainContext(cfg, model, cuda, stage=method.stages()[0], optimizer=optimizer)

    generator = torch.Generator().manual_seed(1)
    for step in range(STEPS):
        exact = step < 2  # from step 2 on, inputs depend on the previous step's slow-network update
        x = torch.randn(16, 3, 8, 8, generator=generator).to(cuda)
        y = torch.randint(0, 6, (16,), generator=generator).to(cuda)
        source_logits = source.step(step, x, y)
        method.on_step_start(ctx)
        logits = model(x)
        loss = F.cross_entropy(logits, y)
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        method.after_backward(ctx)
        optimizer.step()

        assert _close(source_logits, logits.detach(), exact), f"step {step}: logits"
        for name in TARGETS:
            src, our = getattr(source.net, name), model.get_submodule(name)
            if step:
                assert _close(source.fast_grads[name][1], our.step_meta[0][1], exact), f"step {step}: fast {name}"
                assert _close(source.slow_grads[name][1], our.step_meta[1][1], exact), f"step {step}: slow {name}"
            for attr in ("pre_quantized_weight", "quantized_weight", "quantized_grads"):
                assert _close(getattr(src, attr), getattr(our, attr), exact), f"step {step}: {name}.{attr}"
            assert set(our.quantized_weight.unique().tolist()) == {-1.0, 1.0}
        for (key, a), (_, b) in zip(source.net.state_dict().items(), model.state_dict().items()):
            assert _close(a, b, exact), f"step {step}: {key}"
        for net in ("slow", "fast"):
            source_net, our_net = getattr(source, net), method.modules[net]
            for (key, a), b in zip(source_net.named_parameters(), our_net.parameters()):
                grads_exact = exact and not (net == "slow" and step >= 1)
                if step:
                    assert _close(a.grad, b.grad, grads_exact), f"step {step}: {net}.{key} grad"
                assert _close(a, b, grads_exact), f"step {step}: {net}.{key}"
        assert source.history.keys() == method.history.keys()
        for name in source.history:
            assert _close(source.history[name], method.history[name], exact), f"step {step}: history {name}"
    assert all(h.shape[1] == 5 * model.get_submodule(n).weight.numel() for n, h in method.history.items())


def test_vendored_definitions_are_verbatim() -> None:
    from qbench.config import REPO_ROOT  # noqa: PLC0415

    vendored = {"quantize.py": ("utils/quantize.py", ["Function_BWN", "Function_STE"]),
                "meta_quantized_module.py": ("meta_utils/meta_quantized_module.py", ["MetaQuantConv", "MetaQuantLinear"]),
                "meta_network.py": ("meta_utils/meta_network.py", ["MetaMambaHistory", "MetaMultiFC"]),
                "helpers.py": ("meta_utils/helpers.py", ["meta_fast_slow_gradient_generation", "update_parameters"]),
                "adam.py": ("meta_utils/adam.py", ["Adam"])}
    for file, (source_file, names) in vendored.items():
        ours = top_level_defs((REPO_ROOT / "qbench/third_party/fsg" / file).read_text(), names)
        assert ours.keys() == set(names) and ours == top_level_defs(source_text(REPO, source_file), names), file
    global_var = (REPO_ROOT / "qbench/third_party/fsg/global_var.py").read_text()
    assert global_var.split("Everything below this header is the original file.\n", 1)[1].rstrip("\n") == \
        source_text(REPO, "utils/global_var.py").rstrip("\n")
