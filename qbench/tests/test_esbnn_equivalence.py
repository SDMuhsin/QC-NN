"""ES-BNN vs the original ESBNN code from ``./temp``.

* BNext-Tiny (ES-BNN's own backbone): the source's ``bnext_rep_ops.BNext(size="tiny", rep_beta=2)`` and the network
  our ``esbnn`` method builds have the same parameter names and shapes (strict state-dict load); with the same weights
  and input, 3 steps of the source's optimisation (AdamW with the source's two weight-decay groups, gradient norm
  clipped at 5) and of ours give exactly equal logits, binary activations (every ``HardSign`` output), gradients,
  parameters and buffers.
* The expand-and-shrink binary layer used for the other models equals the source block's sequence
  ``move -> binary_activation -> binary_conv -> repeat`` (``FFN_3x3`` / ``FFN_1x1`` of the source) in forward and
  gradients.
* The source bug: the training script's temperature curriculum never reaches the ES model's binarizers.
"""
from __future__ import annotations

import sys
from typing import Any

import pytest
import torch
import torch.nn.functional as F
from torch import nn

from qbench import config as config_mod
from qbench.config import REPO_ROOT
from qbench.data import get_dataset_spec
from qbench.methods import build_method
from qbench.methods.binary.es_mapping import ESBinaryConv
from qbench.models import build_model, get_model_spec
from qbench.tests.sources import load_source, source_text, vendored_body

REPO = "imfinethanks_ESBNN/src"
STEPS = 3
DEVICES = ["cpu"] + (["cuda"] if torch.cuda.is_available() else [])


@pytest.fixture(autouse=True)
def deterministic_cudnn(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(torch.backends.cudnn, "deterministic", True)
    monkeypatch.setattr(torch.backends.cudnn, "benchmark", False)


def _source_optimizer(model: nn.Module, lr: float) -> torch.optim.Optimizer:
    """``train_assistant_group_amp_rep_ops.py``'s parameter groups and AdamW."""
    all_parameters = model.parameters()
    weight_parameters = [p for pname, p in model.named_parameters() if p.ndimension() == 4 or "binary_conv" in pname]
    weight_parameters_id = list(map(id, weight_parameters))
    other_parameters = list(filter(lambda p: id(p) not in weight_parameters_id, all_parameters))
    return torch.optim.AdamW([{"params": other_parameters, "weight_decay": 1e-3},
                              {"params": weight_parameters, "weight_decay": 1e-8}], lr=lr)


def _sign_outputs(model: nn.Module, cls: type) -> list[torch.Tensor]:
    """Collects every ``cls`` (HardSign) output of the next forward pass."""
    outputs: list[torch.Tensor] = []
    for module in model.modules():
        if isinstance(module, cls):
            module.register_forward_hook(lambda m, i, o: outputs.append(o.detach().clone()))
    return outputs


@pytest.mark.parametrize("device", DEVICES)
def test_bnext_tiny_matches_source(device: str) -> None:
    source = load_source(REPO, "bnext_rep_ops")
    from qbench.third_party.esbnn import bnext_rep_ops as ours_module  # noqa: PLC0415

    lr = 1e-3
    cfg = config_mod.resolve(overrides=["method.name=esbnn", "model.name=bnext_tiny", "data.name=cifar10",
                                        f"optim.lr={lr}", "method.params.fix_temperature_curriculum=false"])
    method = build_method(cfg, get_model_spec("bnext_tiny"))
    torch.manual_seed(0)
    source_model = source.BNext(num_classes=10, size="tiny", rep_beta=2).to(device)
    our_model = method.prepare(build_model("bnext_tiny", get_dataset_spec("cifar10")), 0).to(device)
    our_model.load_state_dict(source_model.state_dict())  # strict: same names and shapes
    source_opt = _source_optimizer(source_model, lr)
    our_opt = method.build_optimizer(our_model, cfg.optim)
    source_signs, our_signs = _sign_outputs(source_model, source.HardSign), _sign_outputs(our_model, ours_module.HardSign)
    generator = torch.Generator().manual_seed(1)
    for step in range(STEPS):
        x = torch.randn(4, 3, 32, 32, generator=generator).to(device)
        y = torch.randint(0, 10, (4,), generator=generator).to(device)
        grads = []
        for model, opt, signs in ((source_model, source_opt, source_signs), (our_model, our_opt, our_signs)):
            signs.clear()
            logits = model(x)
            loss = F.cross_entropy(logits, y)
            opt.zero_grad(set_to_none=True)
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), cfg.train.grad_clip)
            grads.append((logits.detach(), {n: p.grad for n, p in model.named_parameters()}))
            opt.step()
        (source_logits, source_grads), (our_logits, our_grads) = grads
        assert torch.equal(source_logits, our_logits), f"step {step}: logits"
        assert len(source_signs) == len(our_signs) == 31
        for a, b in zip(source_signs, our_signs):
            assert torch.equal(a, b) and set(a.unique().tolist()) <= {-1.0, 0.0, 1.0}, f"step {step}: activations"
        assert source_grads.keys() == our_grads.keys()
        for name, grad in source_grads.items():  # None: parameters the source forward never uses (stem PReLU)
            assert (grad is None and our_grads[name] is None) or torch.equal(grad, our_grads[name]), f"step {step}: {name}"
        ours_state = our_model.state_dict()
        for key, value in source_model.state_dict().items():
            assert torch.equal(value, ours_state[key]), f"step {step}: {key}"
    assert cfg.train.grad_clip == 5.0


@pytest.mark.parametrize("block, kernel, stride", [("FFN_3x3", 3, 2), ("FFN_3x3", 3, 1), ("FFN_1x1", 1, 1)])
def test_binary_layer_matches_source_block(block: str, kernel: int, stride: int) -> None:
    source = load_source(REPO, "bnext_rep_ops")
    torch.manual_seed(0)
    args: dict[str, Any] = {"stride": stride} if block == "FFN_3x3" else {}
    src = getattr(source, block)(8, 8, rep_beta=2, **args).train()
    ours = ESBinaryConv(nn.Conv2d(8, 8, kernel, stride, kernel // 2, bias=False), rep_beta=2).train()
    with torch.no_grad():
        ours.move.bias.copy_(src.move.bias.normal_())
        ours.binary_conv.weight.copy_(src.binary_conv.weight.normal_())
    x = torch.randn(2, 16, 8, 8)
    x_src, x_ours = x.clone().requires_grad_(), x.clone().requires_grad_()
    expected = src.binary_conv(src.binary_activation(src.move(x_src))).repeat(1, 4, 1, 1)
    out = ours(x_ours)
    assert out.shape == (2, 16, 8 // stride, 8 // stride) and torch.equal(out, expected)
    weights = torch.randn_like(out)
    (expected * weights).sum().backward()
    (out * weights).sum().backward()
    assert torch.equal(x_src.grad, x_ours.grad)
    assert torch.equal(src.binary_conv.weight.grad, ours.binary_conv.weight.grad)
    assert torch.equal(src.move.bias.grad, ours.move.bias.grad)


def test_source_temperature_curriculum_is_a_no_op(monkeypatch: pytest.MonkeyPatch) -> None:
    """The source script's ``adjust_temperature`` imports the binarizer classes of ``bnext.py`` while the model is
    built from ``bnext_rep_ops.py``: no temperature changes, the binary convs keep real-valued kernels."""
    script = load_source(REPO, "train_assistant_group_amp_rep_ops", packages=("bnext", "birealnet"))
    model = script.BNext(num_classes=10, size="tiny", rep_beta=2)
    args = type("Args", (), {"model": "bnext_tiny"})()
    monkeypatch.syspath_prepend(str(REPO_ROOT / "temp" / REPO))  # adjust_temperature imports bnext when called
    monkeypatch.delitem(sys.modules, "bnext", raising=False)
    try:
        for epoch in range(1, 4):
            script.adjust_temperature(model, epoch, args)
    finally:
        sys.modules.pop("bnext", None)
    temperatures = {float(m.temperature) for m in model.modules() if hasattr(m, "temperature")}
    assert temperatures == {1.0}


def test_vendored_file_is_verbatim() -> None:
    assert vendored_body("esbnn/bnext_rep_ops.py") == source_text(REPO, "bnext_rep_ops.py")
