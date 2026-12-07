"""Model registry: forms, shapes, plain layers, first / last layer names, known parameter counts."""
from __future__ import annotations

import pytest
import torch
from torch import nn

from qbench.data import get_dataset_spec
from qbench.models import MODELS, build_model, get_model_spec


@pytest.mark.parametrize("model_name", sorted(MODELS))
@pytest.mark.parametrize("data_name", ["mnist", "cifar100", "imagenet"])
def test_forms_shapes_and_named_layers(model_name: str, data_name: str) -> None:
    data = get_dataset_spec(data_name)
    model = build_model(model_name, data).eval()
    x = torch.randn(2, data.in_chans, data.image_size, data.image_size)
    with torch.no_grad():
        assert model(x).shape == (2, data.num_classes)
    spec = get_model_spec(model_name)
    first, last = model.get_submodule(spec.first_layer), model.get_submodule(spec.last_layer)
    assert type(first) is nn.Conv2d and first.in_channels == data.in_chans
    assert type(last) is nn.Linear and last.out_features == data.num_classes
    convs = [m for m in model.modules() if isinstance(m, nn.Conv2d)]
    assert next(iter(convs)) is first  # the named first conv is the first conv applied
    assert all(type(m) is nn.Conv2d for m in convs)  # plain layers only (methods swap them)


def test_small_input_stems() -> None:
    cifar = get_dataset_spec("cifar10")
    r = build_model("resnet18", cifar)
    assert r.conv1.kernel_size == (3, 3) and r.conv1.stride == (1, 1) and isinstance(r.maxpool, nn.Identity)
    assert sum(p.numel() for p in r.parameters()) == 11_173_962  # the standard CIFAR ResNet-18
    b = build_model("bnext_tiny", cifar)
    assert b.get_submodule("feature.0.conv1").stride == (1, 1)
    f = build_model("fasternet_t0", cifar)
    assert f.patch_embed.proj.kernel_size == (3, 3) and f.patch_embed.proj.stride == (1, 1)
    imagenet = get_dataset_spec("imagenet")
    assert build_model("bnext_tiny", imagenet).get_submodule("feature.0.conv1").stride == (2, 2)


def test_bnext_is_real_valued() -> None:
    from qbench.third_party.bnext.bnext import HardBinaryConv, HardSign

    model = build_model("bnext_tiny", get_dataset_spec("cifar10"))
    assert not any(isinstance(m, (HardBinaryConv, HardSign)) for m in model.modules())


def test_fasternet_t0_bn_is_fasternet_t0_with_a_batchnorm_after_every_conv() -> None:
    from qbench.methods.qc.layer import convs_read_by_batchnorm
    from qbench.models.fasternet import PRE_HEAD_BN_WEIGHT

    cifar = get_dataset_spec("cifar10")
    torch.manual_seed(0)
    base = build_model("fasternet_t0", cifar)
    torch.manual_seed(0)
    ours = build_model("fasternet_t0_bn", cifar)
    convs = lambda m: [n for n, c in m.named_modules() if isinstance(c, nn.Conv2d)]  # noqa: E731
    assert len(convs_read_by_batchnorm(base, convs(base), 3)) == len(convs(base)) - 27
    assert convs_read_by_batchnorm(ours, convs(ours), 3) == set(convs(ours))
    new = {n: m for n, m in ours.named_modules() if n.endswith(("mlp.4", "partial_conv3.1", "avgpool_pre_head.2"))}
    assert len(new) == 27 and all(isinstance(m, nn.BatchNorm2d) for m in new.values())
    weights = {"mlp.4": 0.0, "partial_conv3.1": 1.0, "avgpool_pre_head.2": PRE_HEAD_BN_WEIGHT}
    for name, bn in new.items():
        weight = next(w for suffix, w in weights.items() if name.endswith(suffix))
        assert torch.all(bn.weight == weight) and torch.all(bn.bias == 0)
    renamed = {k.replace("partial_conv3.", "partial_conv3.0."): v for k, v in base.state_dict().items()}
    state = ours.state_dict()
    assert all(torch.equal(state[k], v) for k, v in renamed.items())  # the same initial weights otherwise
    assert set(state) - set(renamed) == {f"{n}.{t}" for n in new for t in
                                         ("weight", "bias", "running_mean", "running_var", "num_batches_tracked")}
