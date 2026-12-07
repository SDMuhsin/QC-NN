"""End-to-end training on the synthetic dataset: outputs, evaluation, exact resume, multi-stage methods, KD, init."""
from __future__ import annotations

import dataclasses
import itertools
import json
from pathlib import Path

import pytest
import torch
from torch import nn

from qbench.config import Config
from qbench.engine.checkpoint import load_checkpoint
from qbench.engine.run_eval import evaluate_run
from qbench.engine.trainer import Trainer
from qbench.methods import METHODS, Method, Stage, StepOutput, TrainContext, register, replace_layers


def _with(cfg: Config, **sections: dict) -> Config:
    """Copy of ``cfg`` with fields of the named sections replaced."""
    return dataclasses.replace(cfg, **{k: dataclasses.replace(getattr(cfg, k), **v) for k, v in sections.items()})


class Interrupt(Exception):
    """Simulated crash."""


def _train_interrupted(cfg: Config, device: torch.device, after_epoch: int, monkeypatch: pytest.MonkeyPatch) -> None:
    original = Trainer._epoch

    def epoch_then_crash(self: Trainer, run, epoch: int) -> None:
        original(self, run, epoch)
        if epoch == after_epoch:
            raise Interrupt

    with monkeypatch.context() as m:
        m.setattr(Trainer, "_epoch", epoch_then_crash)
        with pytest.raises(Interrupt):
            Trainer(cfg, device).fit()
    Trainer(_with(cfg, run={"resume": True}), device).fit()


def _assert_same_run(a: Path, b: Path) -> None:
    sa, sb = load_checkpoint(a / "checkpoints/last.pt"), load_checkpoint(b / "checkpoints/last.pt")
    for k, v in sa["model"].items():
        assert torch.equal(v, sb["model"][k]), k
    strip = lambda r: {k: v for k, v in r.items() if "time" not in k and "img_s" not in k}  # noqa: E731
    ra = [strip(json.loads(x)) for x in (a / "metrics.jsonl").read_text().splitlines()]
    rb = [strip(json.loads(x)) for x in (b / "metrics.jsonl").read_text().splitlines()]
    assert ra == rb


def test_train_writes_run_and_evaluates(synth_cfg: Config, cuda: torch.device) -> None:
    summary = Trainer(synth_cfg, cuda).fit()
    run = synth_cfg.run_dir
    for f in ("config.yaml", "meta.json", "metrics.jsonl", "summary.json", "checkpoints/best.pt",
              "checkpoints/last.pt"):
        assert (run / f).exists(), f
    meta = json.loads((run / "meta.json").read_text())
    assert {"commit", "dirty"} <= meta["git"].keys() and meta["split"]["val_size"] == 80
    assert summary["best"]["val_acc1"] > 50  # 4 classes: chance is 25 %
    for split in ("val", "test"):
        res = evaluate_run(run, split, "best", cuda)
        assert (run / f"eval_{split}_best.json").exists() and res["acc1"] > 50
    assert evaluate_run(run, "val", "best", cuda)["acc1"] == summary["best"]["val_acc1"]


def test_resume_is_exact(synth_cfg: Config, cuda: torch.device, monkeypatch: pytest.MonkeyPatch) -> None:
    Trainer(_with(synth_cfg, run={"name": "full"}), cuda).fit()
    _train_interrupted(_with(synth_cfg, run={"name": "resumed"}), cuda, 0, monkeypatch)
    _assert_same_run(synth_cfg.run_dir.parent / "full", synth_cfg.run_dir.parent / "resumed")


def test_resume_after_stop_between_metrics_and_checkpoint_is_exact(synth_cfg: Config, cuda: torch.device,
                                                                    monkeypatch: pytest.MonkeyPatch) -> None:
    """A run stopped after logging an epoch but before checkpointing it redoes that epoch: no record lost or repeated."""
    Trainer(_with(synth_cfg, run={"name": "full"}), cuda).fit()
    cfg = _with(synth_cfg, run={"name": "resumed"})
    original = Trainer._save

    def save_or_stop(self: Trainer, run, epoch: int, is_best: bool) -> None:
        if epoch == 1:
            raise Interrupt
        original(self, run, epoch, is_best)

    with monkeypatch.context() as m:
        m.setattr(Trainer, "_save", save_or_stop)
        with pytest.raises(Interrupt):
            Trainer(cfg, cuda).fit()
    assert len((cfg.run_dir / "metrics.jsonl").read_text().splitlines()) == 2
    Trainer(_with(cfg, run={"resume": True}), cuda).fit()
    _assert_same_run(synth_cfg.run_dir.parent / "full", cfg.run_dir)


def test_only_deployable_epochs_can_be_best(synth_cfg: Config, cuda: torch.device,
                                            monkeypatch: pytest.MonkeyPatch) -> None:
    calls = itertools.count()  # deployable() is asked once per epoch
    monkeypatch.setattr(Method, "deployable", lambda self, model: next(calls) >= 1)
    cfg = _with(synth_cfg, train={"epochs": 3})
    Trainer(cfg, cuda).fit()
    best = json.loads((cfg.run_dir / "summary.json").read_text())["best"]
    records = [json.loads(x) for x in (cfg.run_dir / "metrics.jsonl").read_text().splitlines()]
    assert best["epoch"] == max(range(1, 3), key=lambda e: records[e]["val"]["acc1"])
    assert load_checkpoint(cfg.run_dir / "checkpoints/best.pt")["epoch"] == best["epoch"]


def test_best_checkpoint_is_written_before_last(synth_cfg: Config, cuda: torch.device,
                                                monkeypatch: pytest.MonkeyPatch) -> None:
    import qbench.engine.trainer as trainer_mod
    original = trainer_mod.save_checkpoint

    def stop_at_last(path, state) -> None:
        if path.name == "last.pt" and state["epoch"] == 1:
            raise Interrupt
        original(path, state)

    monkeypatch.setattr(trainer_mod, "save_checkpoint", stop_at_last)
    cfg = _with(synth_cfg, train={"epochs": 3})
    with pytest.raises(Interrupt):
        Trainer(cfg, cuda).fit()
    last, best = (load_checkpoint(cfg.run_dir / "checkpoints" / f"{n}.pt") for n in ("last", "best"))
    assert last["epoch"] == 0 and best["epoch"] >= last["best"]["epoch"]  # best.pt is never behind what last.pt claims


class _Scaled(nn.Conv2d):
    """Stage-1 layer of the two-stage test method: a conv with a learned output scale."""

    def __init__(self, conv: nn.Conv2d) -> None:
        super().__init__(conv.in_channels, conv.out_channels, conv.kernel_size, conv.stride, conv.padding,
                         bias=conv.bias is not None)
        self.scale = nn.Parameter(torch.ones(()))

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return super().forward(x) * self.scale


@dataclasses.dataclass
class _TwoStageParams:
    reg: float = 1e-3


class _TwoStage(Method):
    """Stage 0 FP, stage 1 swaps the body convs for ``_Scaled`` (weights copied in on_stage_start) + an L2 term."""

    name = "_twostage"
    Params = _TwoStageParams

    def stages(self) -> list[Stage]:
        c = self.cfg
        return [Stage("dense", 1, c.optim, c.sched), Stage("scaled", 1, dataclasses.replace(c.optim, lr=0.01),
                                                             c.sched)]

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        if stage == 1:
            self._old = {n: model.get_submodule(n) for n in self.target_layers(model)}
            replace_layers(model, list(self._old), lambda n, m: _Scaled(m).to(m.weight.device))
        return model

    def on_stage_start(self, ctx: TrainContext) -> None:
        if ctx.stage_index == 1:
            for n, old in self._old.items():
                ctx.model.get_submodule(n).load_state_dict({**old.state_dict(), "scale": torch.ones(())})

    def loss_terms(self, ctx: TrainContext, out: StepOutput) -> dict[str, torch.Tensor]:
        if ctx.stage_index == 0:
            return {}
        scales = torch.stack([m.scale for m in ctx.model.modules() if isinstance(m, _Scaled)])
        return {"reg": self.params.reg * (scales - 1).pow(2).sum()}

    def stats(self, model: nn.Module) -> dict[str, float]:
        return {"scaled_layers": float(sum(isinstance(m, _Scaled) for m in model.modules()))}


if _TwoStage.name not in METHODS:
    register(_TwoStage)


def test_multistage_method_and_resume_across_stages(synth_cfg: Config, cuda: torch.device,
                                                     monkeypatch: pytest.MonkeyPatch) -> None:
    cfg = _with(synth_cfg, method={"name": "_twostage"})
    Trainer(_with(cfg, run={"name": "full"}), cuda).fit()
    run = cfg.run_dir.parent / "full"
    recs = [json.loads(x) for x in (run / "metrics.jsonl").read_text().splitlines()]
    assert [r["stage_name"] for r in recs] == ["dense", "scaled"]
    assert recs[0]["method"]["scaled_layers"] == 0 and recs[1]["method"]["scaled_layers"] == 19
    assert "loss_reg" in recs[1]["train"] and recs[1]["lr_start"] == pytest.approx(0.01)
    assert evaluate_run(run, "val", "last", cuda)["acc1"] == recs[1]["val"]["acc1"]
    _train_interrupted(_with(cfg, run={"name": "resumed"}), cuda, 0, monkeypatch)  # crash at the stage boundary
    _assert_same_run(run, cfg.run_dir.parent / "resumed")


def test_kd_and_init_from_teacher(synth_cfg: Config, cuda: torch.device) -> None:
    Trainer(_with(synth_cfg, run={"name": "fp_s0"}), cuda).fit()
    teacher = synth_cfg.run_dir.parent / "fp_s0" / "checkpoints" / "best.pt"
    student = Trainer(_with(synth_cfg, distill={"enabled": True}, model={"init": str(teacher)}), cuda)
    t_state = load_checkpoint(teacher)["model"]
    assert all(torch.equal(v.cpu(), t_state[k]) for k, v in student.model.state_dict().items())
    assert not any(p.requires_grad for p in student.distiller.teacher.parameters())
    student.fit()
    rec = json.loads((synth_cfg.run_dir.parent / "fp_kd_s0" / "metrics.jsonl").read_text().splitlines()[0])
    assert {"loss_ce", "loss_kd"} <= rec["train"].keys()
    assert not student.distiller.teacher.training
