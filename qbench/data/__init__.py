"""Datasets: registry, transforms, held-out validation split and loaders."""
from . import cifar, imagenet, mnist  # noqa: F401  (register the datasets)
from .device import BatchToDevice, collate_uint8
from .loaders import TrainData, build_test_loader, build_train_data, unaugmented_train_loader
from .registry import DATASETS, DatasetSpec, get_dataset_spec, register

__all__ = ["DATASETS", "BatchToDevice", "DatasetSpec", "TrainData", "build_test_loader", "build_train_data",
           "collate_uint8", "get_dataset_spec", "register", "unaugmented_train_loader"]
