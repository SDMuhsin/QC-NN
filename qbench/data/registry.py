"""Dataset registry: one :class:`DatasetSpec` per dataset, registered by the modules of this package."""
from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

from torch.utils.data import Dataset

Transform = Callable[..., object]


@dataclass(frozen=True)
class DatasetSpec:
    """Everything the pipeline needs to know about a dataset.

    ``load(root, train)`` returns the official train (``train=True``) or test / val set without a transform; the
    dataset must expose ``targets`` (a sequence of class indices) and a settable ``transform`` attribute, as
    torchvision's ``VisionDataset`` subclasses do.  The transforms return uint8 (C, H, W) arrays.
    """

    name: str
    num_classes: int
    in_chans: int
    image_size: int  # side of the model input after the eval transform
    mean: tuple[float, ...]  # per-channel normalisation, applied on the device (see ``device.py``)
    std: tuple[float, ...]
    load: Callable[[str, bool], Dataset]
    train_transform: Callable[[], Transform]
    eval_transform: Callable[[], Transform]

    @property
    def small_input(self) -> bool:
        """True for 32x32-class inputs (models use their small-input form: 3x3 stride-1 stem, no stem pooling)."""
        return self.image_size <= 64


DATASETS: dict[str, DatasetSpec] = {}


def register(spec: DatasetSpec) -> DatasetSpec:
    """Add ``spec`` to the registry (names are unique)."""
    if spec.name in DATASETS:
        raise KeyError(f"dataset {spec.name!r} is already registered")
    DATASETS[spec.name] = spec
    return spec


def get_dataset_spec(name: str) -> DatasetSpec:
    """Look up a registered dataset."""
    if name not in DATASETS:
        raise KeyError(f"unknown dataset {name!r}; registered: {sorted(DATASETS)}")
    return DATASETS[name]
