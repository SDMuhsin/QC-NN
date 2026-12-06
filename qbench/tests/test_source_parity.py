"""Wrapped ImageNet models vs the original source modules imported from ./temp, and verbatim vendoring."""
from __future__ import annotations

import importlib.util
import sys
from types import ModuleType

import pytest
import torch
from torch import nn
from torchvision.models import resnet18 as tv_resnet18

from qbench.config import REPO_ROOT
from qbench.data import get_dataset_spec
from qbench.models import build_model
from qbench.models.fasternet import T0

TEMP = REPO_ROOT / "temp"
SOURCES = {
    "bnext": (TEMP / "hpi-xnor_BNext" / "src" / "bnext.py", REPO_ROOT / "qbench/third_party/bnext/bnext.py"),
    "fasternet": (TEMP / "JierunChen_FasterNet" / "models" / "fasternet.py",
                  REPO_ROOT / "qbench/third_party/fasternet/fasternet.py"),
}
IMAGENET = get_dataset_spec("imagenet")


def _source(key: str) -> ModuleType:
    path = SOURCES[key][0]
    if not path.exists():
        pytest.skip(f"source clone {path} not present")
    name = f"_original_{key}"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, path)
        sys.modules[name] = module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    return sys.modules[name]


def _n_params(m: nn.Module) -> int:
    return sum(p.numel() for p in m.parameters())


def _out_shape(m: nn.Module) -> tuple[int, ...]:
    with torch.no_grad():
        return tuple(m.eval()(torch.randn(2, 3, 224, 224)).shape)


@pytest.mark.parametrize("key", sorted(SOURCES))
def test_vendored_file_is_verbatim(key: str) -> None:
    original, vendored = SOURCES[key]
    if not original.exists():
        pytest.skip(f"source clone {original} not present")
    text = vendored.read_text()
    body = text.split("Everything below this header is the original file.\n", 1)[1]
    assert body == original.read_text()


def test_bnext_tiny_matches_source() -> None:
    original = _source("bnext").BNext(num_classes=1000, size="tiny")
    ours = build_model("bnext_tiny", IMAGENET)
    assert _n_params(ours) == _n_params(original) == 30_862_236
    assert _out_shape(ours) == _out_shape(original) == (2, 1000)
    shapes = lambda m: {k: v.shape for k, v in m.named_parameters()}  # noqa: E731
    assert shapes(ours) == shapes(original)  # same names and shapes: only the binarizers changed


def test_fasternet_t0_matches_source() -> None:
    torch.manual_seed(0)
    original = _source("fasternet").FasterNet(num_classes=1000, **T0)
    torch.manual_seed(0)
    ours = build_model("fasternet_t0", IMAGENET)
    assert _n_params(ours) == _n_params(original) == 3_905_500
    torch.manual_seed(1)
    x = torch.randn(2, 3, 224, 224)
    with torch.no_grad():
        assert torch.equal(ours.eval()(x), original.eval()(x))  # identical module, identical init


def test_resnet18_matches_torchvision() -> None:
    torch.manual_seed(0)
    original = tv_resnet18(num_classes=1000)
    torch.manual_seed(0)
    ours = build_model("resnet18", IMAGENET)
    assert _n_params(ours) == _n_params(original) == 11_689_512
    x = torch.randn(2, 3, 224, 224)
    with torch.no_grad():
        assert torch.equal(ours.eval()(x), original.eval()(x))
