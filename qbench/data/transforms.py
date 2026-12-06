"""Standard per-dataset augmentation (train) and preprocessing (eval), producing uint8 CHW arrays.

Normalisation (``ToTensor`` scaling to [0, 1] then ``Normalize(mean, std)``, same operations in the same order) runs
on the GPU in :class:`qbench.data.device.BatchToDevice`; workers ship compact uint8 batches (see ``device.py``).

* MNIST: zero-pad 28x28 -> 32x32 (as LeNet-5), no augmentation.  The padding gives every model the same 32x32
  small-input geometry; BNext's stride-2 blocks need even feature sizes (a 28x28 input reaches 7x7, where its
  AvgPool2d shortcut gives 3x3 and its stride-2 conv 4x4).
* CIFAR-10 / CIFAR-100: random crop 32 with 4-pixel zero padding + horizontal flip.
* ImageNet: RandomResizedCrop(224) + horizontal flip; eval Resize(256) + CenterCrop(224) (torchvision reference
  recipe, bilinear).
"""
from __future__ import annotations

import numpy as np
from PIL import Image
from torchvision import transforms as T

MNIST_MEAN, MNIST_STD = (0.1307,), (0.3081,)
CIFAR10_MEAN, CIFAR10_STD = (0.4914, 0.4822, 0.4465), (0.2470, 0.2435, 0.2616)
CIFAR100_MEAN, CIFAR100_STD = (0.5071, 0.4865, 0.4409), (0.2673, 0.2564, 0.2762)
IMAGENET_MEAN, IMAGENET_STD = (0.485, 0.456, 0.406), (0.229, 0.224, 0.225)


def to_chw_uint8(img: Image.Image) -> np.ndarray:
    """PIL image -> uint8 array of shape (C, H, W)."""
    a = np.asarray(img, dtype=np.uint8)
    return a[None] if a.ndim == 2 else np.ascontiguousarray(a.transpose(2, 0, 1))


def mnist_eval() -> T.Compose:
    """Pad to 32x32."""
    return T.Compose([T.Pad(2), to_chw_uint8])


def cifar_train() -> T.Compose:
    """Random 4-pixel-padded crop + horizontal flip."""
    return T.Compose([T.RandomCrop(32, padding=4), T.RandomHorizontalFlip(), to_chw_uint8])


def cifar_eval() -> T.Compose:
    """No preprocessing besides normalisation."""
    return T.Compose([to_chw_uint8])


def imagenet_train() -> T.Compose:
    """RandomResizedCrop(224) + horizontal flip."""
    return T.Compose([T.RandomResizedCrop(224), T.RandomHorizontalFlip(), to_chw_uint8])


def imagenet_eval() -> T.Compose:
    """Resize(256) + CenterCrop(224)."""
    return T.Compose([T.Resize(256), T.CenterCrop(224), to_chw_uint8])
