"""Stage-2 activation wiring: every QC-conv input becomes binary, ``qc18b.binact.BinAct`` (``b = 1[x > t_c]`` in
{0, 1}, learnable per-channel threshold ``t_c``, clipped straight-through gradient scaled by ``K``).

The source (``qc18b.binact.binarize`` with ``--preact 1``, the final ``bin`` recipe) wires its CIFAR ResNet-18 so that
(P1) the binarizer takes the place of the nonlinearity in front of the conv and reads its *pre-activation* (thresholds
may go below zero; the ReLU does not cut the straight-through gradient), (P2) convs that read the same tensor share one
binarizer (``b1`` feeds both ``c1`` and the shortcut conv), (P3) paths that enter no QC conv (identity / residual)
stay full precision.  With ReLU in place of ``BinAct`` the rewired network computes the original function (tested).

* **ResNet-18** (torchvision): the source wiring exactly.  Each BasicBlock reads the pre-ReLU block input ``s``:
  ``h = b1(s)``, ``out = bn2(conv2(b2(bn1(conv1(h))))) + (downsample(h) or relu(s))``, pre-ReLU output.  The stem ReLU
  becomes the identity (block 0 applies it on its identity path) and a ReLU moves in front of the global pool.
* **BNext-Tiny**: BNext's own binarizer position.  Every QC conv ``*.binary_conv`` reads
  ``binary_activation(move(x))``; the ``binary_activation`` (Hardtanh, the real-valued stand-in for BNext's sign) is
  replaced by ``BinAct`` reading ``move(x)`` (P1; each binary conv has its own binarizer in BNext).
* **Any other model** (FasterNet-T0): when a QC conv directly follows an activation module inside an
  ``nn.Sequential`` (FasterNet's MLP: conv, BN, GELU, conv), that activation is replaced by ``BinAct`` (P1);
  otherwise a ``BinAct`` is inserted in front of the conv (``nn.Sequential(BinAct, conv)``: partial conv,
  first MLP conv, patch-merging and pre-head convs, whose inputs come from no activation).

``fp_blocks`` (source ``--fp-blocks``): indices into the model's residual blocks (``ModelSpec.blocks``; ResNet-18: the
eight BasicBlocks, as in the source) whose QC convs keep full-precision inputs (the source puts ReLU at ``b1`` / ``b2``;
other models keep their activation).
"""
from __future__ import annotations

from collections.abc import Callable

import torch.nn.functional as F
from torch import Tensor, nn
from torchvision.models.resnet import BasicBlock, ResNet

from qc18b.binact import BinAct

from ...third_party.bnext.bnext import BNext
from .layer import QCConv

ActFactory = Callable[[int], nn.Module]  # channels -> BinAct
_ACTIVATIONS = (nn.ReLU, nn.ReLU6, nn.GELU, nn.Hardtanh, nn.SiLU, nn.PReLU, nn.LeakyReLU)


class PreactBasicBlock(nn.Module):
    """torchvision ``BasicBlock`` with the source's pre-activation binary wiring (``qc18b.binact.PreBlock``)."""

    def __init__(self, block: BasicBlock, b1: nn.Module, b2: nn.Module) -> None:
        super().__init__()
        self.conv1, self.bn1, self.conv2, self.bn2 = block.conv1, block.bn1, block.conv2, block.bn2
        self.downsample = block.downsample
        self.b1, self.b2 = b1, b2

    def forward(self, s: Tensor) -> Tensor:
        h = self.b1(s)
        out = self.bn2(self.conv2(self.b2(self.bn1(self.conv1(h)))))
        return out + (self.downsample(h) if self.downsample is not None else F.relu(s))


def _cin(unit: nn.Module) -> int:
    """Input channels of a QC position: a ``QCConv`` or the ``(QCConv, BatchNorm)`` unit of ``layer.qc_unit``."""
    return unit.cin if isinstance(unit, QCConv) else unit[0].cin


def _parent(model: nn.Module, name: str) -> tuple[nn.Module, str]:
    parent, _, attr = name.rpartition(".")
    return model.get_submodule(parent), attr


def wire_resnet(model: ResNet, fp: Callable[[str], bool], act: ActFactory) -> None:
    """The source's pre-activation wiring (module docstring); ``fp(block_name)``: keep that block's inputs FP."""
    for name, block in list(model.named_modules()):
        if isinstance(block, BasicBlock):
            if not isinstance(block.conv1, QCConv) or not isinstance(block.conv2, QCConv):
                raise ValueError(f"{name}: the pre-activation wiring needs QC convs in every block")
            keep = fp(name)
            b1 = nn.ReLU() if keep else act(block.conv1.cin)
            b2 = nn.ReLU() if keep else act(block.conv2.cin)
            model.set_submodule(name, PreactBasicBlock(block, b1, b2))
    model.relu = nn.Identity()
    model.avgpool = nn.Sequential(nn.ReLU(), model.avgpool)


def wire_bnext(model: BNext, names: list[str], fp: Callable[[str], bool], act: ActFactory) -> None:
    """Replace the ``binary_activation`` feeding every QC conv ``*.binary_conv`` by ``BinAct``."""
    for name in names:
        parent, attr = _parent(model, name)
        if attr != "binary_conv" or not hasattr(parent, "binary_activation"):
            raise ValueError(f"{name}: not a BNext binary-conv position")
        if not fp(name):
            parent.binary_activation = act(_cin(parent.get_submodule(attr)))


def wire_generic(model: nn.Module, names: list[str], fp: Callable[[str], bool], act: ActFactory) -> None:
    """Replace the activation right before each QC conv in an ``nn.Sequential``, else insert ``BinAct`` in front."""
    for name in names:
        if fp(name):
            continue
        parent, attr = _parent(model, name)
        unit = parent.get_submodule(attr)
        if isinstance(parent, nn.Sequential) and attr.isdigit() and int(attr) > 0 \
                and isinstance(parent[int(attr) - 1], _ACTIVATIONS):
            parent[int(attr) - 1] = act(_cin(unit))
        else:
            setattr(parent, attr, nn.Sequential(act(_cin(unit)), unit))


def wire_binary_inputs(model: nn.Module, positions: list[str], blocks: list[str], fp_blocks: list[int],
                       act: ActFactory) -> None:
    """Make the input of the QC conv at every position (the replaced convs' names) binary, except in ``fp_blocks``."""
    bad = [i for i in fp_blocks if not 0 <= i < len(blocks)]
    if bad:
        raise ValueError(f"fp_blocks {bad} out of range: the model has {len(blocks)} residual blocks")
    fp_names = tuple(blocks[i] + "." for i in fp_blocks)

    def fp(name: str) -> bool:
        return (name + ".").startswith(fp_names) if fp_names else False

    if isinstance(model, ResNet):
        wire_resnet(model, fp, act)
    elif isinstance(model, BNext):
        wire_bnext(model, positions, fp, act)
    else:
        wire_generic(model, positions, fp, act)


def make_binact(ste: str, width: float, scale: float, train_thresholds: bool) -> ActFactory:
    """``channels -> qc18b.binact.BinAct(channels, ste, width, scale, train_thresholds)``."""
    return lambda channels: BinAct(channels, ste, width, scale, int(train_thresholds))
