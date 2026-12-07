"""Method registry, the FP method, and the shared first / last layer policy."""
from __future__ import annotations

import pytest
from torch import nn

from qbench import config as config_mod
from qbench.data import get_dataset_spec
from qbench.methods import METHODS, build_method, replace_layers, target_layers
from qbench.models import build_model, get_model_spec


@pytest.mark.parametrize("model_name", ["resnet18", "bnext_tiny", "fasternet_t0", "fasternet_t0_bn"])
def test_policy_excludes_first_and_last_by_default(model_name: str) -> None:
    spec = get_model_spec(model_name)
    model = build_model(model_name, get_dataset_spec("cifar10"))
    body = target_layers(model, spec, False, False)
    assert body and spec.first_layer not in body and spec.last_layer not in body
    both = target_layers(model, spec, True, True)
    assert both[0] == spec.first_layer and both[-1] == spec.last_layer and both[1:-1] == body


def test_bnext_body_is_its_binary_conv_positions() -> None:
    model = build_model("bnext_tiny", get_dataset_spec("cifar10"))
    body = target_layers(model, get_model_spec("bnext_tiny"), False, False)
    assert body and all(n.endswith("binary_conv") for n in body)
    assert len(body) == sum(n.endswith("binary_conv") for n, _ in model.named_modules())


def test_resnet18_body_counts() -> None:
    model = build_model("resnet18", get_dataset_spec("cifar10"))
    assert len(target_layers(model, get_model_spec("resnet18"), False, False)) == 19  # 16 3x3 + 3 shortcut convs


def test_replace_layers() -> None:
    model = build_model("resnet18", get_dataset_spec("cifar10"))
    names = target_layers(model, get_model_spec("resnet18"), False, False)
    replace_layers(model, names, lambda n, m: nn.Identity())
    assert all(isinstance(model.get_submodule(n), nn.Identity) for n in names)


def test_fp_method_is_identity_and_validates_params() -> None:
    assert "fp" in METHODS
    cfg = config_mod.resolve(overrides=["data.name=cifar10"])
    method = build_method(cfg, get_model_spec("resnet18"))
    model = build_model("resnet18", get_dataset_spec("cifar10"))
    assert method.prepare(model, 0) is model
    assert [s.epochs for s in method.stages()] == [cfg.train.epochs]
    assert method.stats(model) == {} and method.describe() == {"name": "fp", "params": {}}
    with pytest.raises(KeyError):
        build_method(config_mod.resolve(overrides=["method.params.bits=2"]), get_model_spec("resnet18"))
