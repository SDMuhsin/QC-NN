"""``qbench reeval``: a ttq checkpoint saved before the kernel fix re-evaluates to the accuracy of the training forward."""
from __future__ import annotations

import json
from pathlib import Path

import pytest
import torch

from qbench import config as config_mod
from qbench.config import Config
from qbench.data import BatchToDevice, build_test_loader, get_dataset_spec
from qbench.engine import reeval
from qbench.engine.checkpoint import load_checkpoint, save_checkpoint
from qbench.engine.evaluate import evaluate
from qbench.engine.run_eval import evaluate_run
from qbench.engine.trainer import Trainer
from qbench.methods import build_method
from qbench.methods.ternary import ternary_layers
from qbench.models import build_model, get_model_spec

CPU = torch.device("cpu")


def _ttq_run(synth_cfg: Config) -> Config:
    cfg = config_mod.resolve(overrides=[
        "method.name=ttq", "data.name=synthetic", "data.batch_size=32", "data.eval_batch_size=60", "data.num_workers=0",
        "data.val_per_class=20", "model.name=resnet18", "train.epochs=2", "train.deterministic=true",
        "train.log_every=1000", f"run.out_root={synth_cfg.run.out_root}", "optim.lr=0.05"])
    Trainer(cfg, CPU).fit()
    return cfg


def _model(cfg: Config, state: dict) -> torch.nn.Module:
    method = build_method(cfg, get_model_spec(cfg.model.name))
    model = method.prepare(build_model(cfg.model.name, get_dataset_spec(cfg.data.name)), 0)
    model.load_state_dict(state)
    return model


def _test_loss_acc(cfg: Config, model: torch.nn.Module) -> dict[str, float]:
    spec = get_dataset_spec(cfg.data.name)
    return evaluate(model, build_test_loader(cfg.data), BatchToDevice(spec, CPU, False, False), cfg.train.amp)


def test_old_format_ttq_checkpoint_reevaluates_to_the_training_forward(synth_cfg: Config) -> None:
    cfg = _ttq_run(synth_cfg)
    run = cfg.run_dir
    trained_val = json.loads((run / "metrics.jsonl").read_text().splitlines()[-1])["val"]  # the training forward
    trained = load_checkpoint(run / "checkpoints" / "last.pt")
    # the checkpoint as the buggy code saved it: the unnormalised kernel {-w_n, 0, +w_p} of every layer
    old = dict(trained["model"])
    for name, layer in ternary_layers(_model(cfg, trained["model"])):
        w_p, w_n = layer._bind()
        assert float(max(w_p, w_n)) != 1.0, "the scales never left 1: the test would not tell the two apart"
        old[f"{name}.inner.weight"] = layer.quantized(w_p, w_n)
    save_checkpoint(run / "checkpoints" / "last.pt", {**trained, "model": old})
    before = {p.name: p.read_bytes() for p in run.iterdir() if p.is_file()}

    result = reeval.reeval_run(run, CPU, require_clean=False)

    assert result["val"]["acc1"] == pytest.approx(trained_val["acc1"]) and result["val"]["loss"] == pytest.approx(trained_val["loss"])
    assert isinstance(result["qbench_dirty"], bool)  # qbench/-scoped, as collect requires it to be False
    assert result["checkpoint"] == "last" and result["epoch"] == trained["epoch"] and "commit" in result["git"]
    # the number the old code reported: the unnormalised kernel used as the forward weight
    buggy_model = _model(cfg, trained["model"])
    for name, layer in ternary_layers(buggy_model):
        layer.inner.weight.data.copy_(old[f"{name}.inner.weight"])
    buggy = _test_loss_acc(cfg, buggy_model)
    assert result["test"]["loss"] == pytest.approx(_test_loss_acc(cfg, _model(cfg, trained["model"]))["loss"])
    assert result["test"]["loss"] != pytest.approx(buggy["loss"])
    # the run's own records are untouched and a second run changes nothing
    again = reeval.reeval_run(run, CPU, require_clean=False)
    assert again == result == json.loads((run / reeval.FILE).read_text())
    assert all((run / name).read_bytes() == data for name, data in before.items())
    evaluate_run(run, "test", "last", CPU)  # `qbench eval` writes its own file, not reeval.json
    assert json.loads((run / reeval.FILE).read_text()) == result


def test_reeval_refuses_a_dirty_qbench_tree(synth_cfg: Config, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(reeval, "dirty_files", lambda repo, subdir: [" M qbench/x.py"])
    with pytest.raises(RuntimeError, match="uncommitted"):
        reeval.reeval_run(synth_cfg.run_dir, CPU)
    assert not (synth_cfg.run_dir / reeval.FILE).exists()
