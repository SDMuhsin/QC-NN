"""A run directory for a published pretrained network (evaluated, never trained).

The directory has the layout of a finished one-epoch FP run (``qbench.results.rundir``), so ``qbench eval``,
``model.init`` / ``distill.teacher`` and ``qbench final collect`` treat it like any trained FP run.
"""
from __future__ import annotations

from typing import Any

import torch

from ..config import Config
from ..data import BatchToDevice, build_train_data, get_dataset_spec
from ..methods import build_method
from ..models import build_model, get_model_spec
from ..results.rundir import RunDir, summary_dict
from .checkpoint import save_checkpoint, weights_state
from .evaluate import evaluate
from .trainer import memory_format

WEIGHTS = "IMAGENET1K_V1"


def torchvision_state(model_name: str) -> dict[str, torch.Tensor]:
    """torchvision's published ImageNet-1k weights (``IMAGENET1K_V1``) of ``model_name`` (``resnet18`` only), read
    from the torch hub cache; the first call needs internet (run it on a login node)."""
    if model_name != "resnet18":
        raise KeyError(f"no pretrained weights registered for model {model_name!r} (resnet18 only)")
    from torchvision.models import ResNet18_Weights

    return ResNet18_Weights[WEIGHTS].get_state_dict(progress=False, check_hash=True)


def write_pretrained_run(cfg: Config, device: torch.device, state: dict[str, torch.Tensor]) -> dict[str, Any]:
    """Create ``cfg.run_dir`` holding ``state`` as the single epoch of an FP run, evaluated on the held-out validation
    split; returns the summary."""
    if cfg.method.name != "fp":
        raise ValueError("a pretrained run is an FP run (method.name=fp)")
    run = RunDir.create(cfg)
    spec = get_dataset_spec(cfg.data.name)
    data = build_train_data(cfg.data)
    method = build_method(cfg, get_model_spec(cfg.model.name)).to(device)
    model = build_model(cfg.model.name, spec)
    model.load_state_dict(state)
    model.to(device, memory_format=memory_format(cfg))
    val = evaluate(model, data.val, BatchToDevice(spec, device, cfg.train.channels_last, cfg.data.pin_memory),
                   cfg.train.amp)
    best = {"epoch": 0, "val_acc1": val["acc1"], "val_acc5": val["acc5"], "val_loss": val["loss"]}
    weights = weights_state(model, method, 0, 0)
    save_checkpoint(run.checkpoints / "best.pt", {**weights, "val": best})
    save_checkpoint(run.checkpoints / "last.pt", weights)
    run.log_epoch({"epoch": 0, "stage": 0, "stage_name": method.stages()[0].name, "val": val,
                   "method": method.stats(model), "epoch_time_s": 0.0})
    summary = summary_dict(best, val, 0)
    run.write_json("summary.json", summary)
    run.write_meta("meta.json", {"pretrained": WEIGHTS, "split": data.split_info})
    return summary
