"""A pretrained-weights run directory behaves like a finished FP run (CPU, synthetic data)."""
from __future__ import annotations

import json

import pytest
import torch

from qbench import config as config_mod
from qbench.config import Config
from qbench.data import get_dataset_spec
from qbench.engine.checkpoint import load_checkpoint
from qbench.engine.pretrained import torchvision_state, write_pretrained_run
from qbench.engine.run_eval import evaluate_run
from qbench.models import build_model
from qbench.report import final_runs

CPU = torch.device("cpu")


def test_pretrained_run_is_a_finished_fp_run(synth_cfg: Config) -> None:
    cfg = synth_cfg
    cfg.train.amp = "off"
    cfg.run.name = "fp/s100"
    torch.manual_seed(0)
    state = build_model(cfg.model.name, get_dataset_spec(cfg.data.name)).state_dict()
    summary = write_pretrained_run(cfg, CPU, state)
    run = cfg.run_dir
    assert summary["best"]["epoch"] == 0 and json.loads((run / "summary.json").read_text()) == summary
    assert json.loads((run / "meta.json").read_text())["pretrained"] == "IMAGENET1K_V1"
    for name in ("best", "last"):
        ckpt = load_checkpoint(run / "checkpoints" / f"{name}.pt")
        assert ckpt["stage"] == 0 and ckpt["epoch"] == 0
        assert all(torch.equal(ckpt["model"][k], v) for k, v in state.items())  # the weights, unchanged
    test = evaluate_run(run, "test", "best", CPU)
    assert test["epoch"] == 0 and 0 <= test["acc1"] <= 100
    evaluate_run(run, "test", "last", CPU)
    row = final_runs.read_run(run, "fp", 100)
    assert row["test_acc1_best"] == test["acc1"] and row["elapsed"] == 0 and row["best_epoch"] == 0


def test_pretrained_run_refuses_a_quantized_method(synth_cfg: Config) -> None:
    cfg = config_mod.resolve(overrides=["method.name=ttq", f"run.out_root={synth_cfg.run.out_root}"])
    with pytest.raises(ValueError):
        write_pretrained_run(cfg, CPU, {})


def test_torchvision_weights_exist_for_resnet18_only() -> None:
    with pytest.raises(KeyError):
        torchvision_state("bnext_tiny")
