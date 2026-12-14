"""Training: stages -> epochs -> steps, with AMP, distillation, method hooks, validation, checkpoints and resume.

Resume is at epoch granularity from ``checkpoints/last.pt``.  Sample order and augmentation of every epoch are a
function of (``train.seed``, epoch) only, and model / optimizer / scheduler / scaler / method / RNG states are
restored, so a resumed run continues exactly as the uninterrupted run (bit-exact with ``train.deterministic``).
"""
from __future__ import annotations

import json
import math
import time
from typing import Any

import torch
from torch import nn

from ..config import Config
from ..data import BatchToDevice, TrainData, build_train_data
from ..distill import Distiller, build_feature_terms, load_teacher, teacher_path
from ..methods import Method, StepOutput, TrainContext, build_method
from ..models import build_model, get_model_spec
from ..results.rundir import RunDir
from .amp import autocast, grad_scaler
from .checkpoint import load_checkpoint, save_checkpoint
from .evaluate import evaluate
from .metrics import RunningSums, topk_correct
from .seed import rng_state, seed_everything, set_rng_state


def memory_format(cfg: Config) -> torch.memory_format:
    """channels_last or contiguous, per ``train.channels_last``."""
    return torch.channels_last if cfg.train.channels_last else torch.contiguous_format


class Trainer:
    """Trains one run described by a resolved :class:`Config`."""

    def __init__(self, cfg: Config, device: torch.device) -> None:
        self.cfg = cfg
        self.device = device
        seed_everything(cfg.train.seed, cfg.train.deterministic)
        self.data: TrainData = build_train_data(cfg.data)
        self.to_device = BatchToDevice(self.data.spec, device, cfg.train.channels_last, cfg.data.pin_memory)
        self.method: Method = build_method(cfg, get_model_spec(cfg.model.name)).to(device)
        self.stages = self.method.stages()
        self.model: nn.Module = build_model(cfg.model.name, self.data.spec)
        self.targets = self.method.target_layers(self.model)  # before ``prepare`` may wrap or rebuild them
        if cfg.model.init:
            self.method.load_init(self.model, load_checkpoint(cfg.model.init)["model"])
        teacher = load_teacher(cfg, self.data.spec, device) if cfg.distill.enabled else None
        if teacher is not None:
            teacher.to(memory_format=memory_format(cfg))
        self.distiller = Distiller(cfg.distill, teacher,
                                   build_feature_terms(cfg.distill, get_model_spec(cfg.model.name), self.model))
        self.scaler = grad_scaler(cfg.train.amp, device)
        self.ctx = TrainContext(cfg, self.model, device, steps_per_epoch=len(self.data.train), data=self.data,
                                to_device=self.to_device)
        self.best: dict[str, Any] = {"epoch": -1, "val_acc1": -math.inf}

    # ------------------------------------------------------------------------------------------- run
    def fit(self) -> dict[str, Any]:
        """Train all stages; returns the summary (best / last validation metrics)."""
        cfg, method, ctx = self.cfg, self.method, self.ctx
        run = RunDir.create(cfg)
        ckpt = load_checkpoint(run.checkpoints / "last.pt") if cfg.run.resume else None
        start = ckpt["epoch"] + 1 if ckpt else 0
        provenance = {"start_epoch": start, "split": self.data.split_info, "method": method.describe(),
                      "stages": [{"name": s.name, "epochs": s.epochs} for s in self.stages],
                      "teacher": str(teacher_path(cfg)) if cfg.distill.enabled else None}
        if ckpt:
            run.truncate_metrics(start)
            self.best = ckpt["best"]
            run.write_meta(f"resume_{start}.json", provenance)
        first = 0
        for si, stage in enumerate(self.stages):
            last = first + stage.epochs
            self.model = method.prepare(self.model, si).to(self.device, memory_format=memory_format(cfg))
            if si == 0 and not ckpt:
                run.write_meta("meta.json", {**provenance, **self._model_info()})
            if ckpt and si == ckpt["stage"]:
                self.model.load_state_dict(ckpt["model"])
                method.load_state_dict(ckpt["method"])
            if last > start:
                self.distiller.attach(self.model)
                ctx.model, ctx.stage_index, ctx.stage = self.model, si, stage
                ctx.optimizer = method.build_optimizer(self.model, stage.optim)
                ctx.scheduler = method.build_scheduler(ctx.optimizer, stage, ctx.steps_per_epoch)
                if ckpt and first <= start:  # the stage in which training resumes
                    self.scaler.load_state_dict(ckpt["scaler"])
                    set_rng_state(ckpt["rng"])
                if ckpt and si == ckpt["stage"]:  # resuming inside this stage
                    ctx.optimizer.load_state_dict(ckpt["optimizer"])
                    ctx.scheduler.load_state_dict(ckpt["scheduler"])
                else:
                    method.on_stage_start(ctx)
                    if si == 0 and method.evaluates_initial_state():
                        self._log_initial_state(run)
                for epoch in range(max(first, start), last):
                    self._epoch(run, epoch)
            first = last
        return self._summary(run)

    def _model_info(self) -> dict[str, Any]:
        return {"model": {"name": self.cfg.model.name, "small_input": self.data.spec.small_input,
                          "params": sum(p.numel() for p in self.model.parameters()),
                          "target_layers": self.targets}}

    def _log_initial_state(self, run: RunDir) -> None:
        """Epoch -1: the validation record of the network before the first training step (opt-in per method)."""
        val = evaluate(self.model, self.data.val, self.to_device, self.cfg.train.amp)
        run.log_epoch({"epoch": -1, "stage": 0, "stage_name": self.ctx.stage.name, "val": val,
                       "method": self.method.stats(self.model)})

    # ------------------------------------------------------------------------------------------- epoch
    def _epoch(self, run: RunDir, epoch: int) -> None:
        cfg, ctx, method = self.cfg, self.ctx, self.method
        ctx.epoch = epoch
        ctx.global_step = epoch * ctx.steps_per_epoch
        lr = ctx.optimizer.param_groups[0]["lr"]
        t0 = time.time()
        train = self._train_epoch()
        train_s = time.time() - t0
        images = train.pop("images")
        val = evaluate(self.model, self.data.val, self.to_device, cfg.train.amp)
        is_best = ctx.stage.select_best and method.deployable(self.model) and val["acc1"] > self.best["val_acc1"]
        if is_best:
            self.best = {"epoch": epoch, "val_acc1": val["acc1"], "val_acc5": val["acc5"], "val_loss": val["loss"]}
        record = {"epoch": epoch, "stage": ctx.stage_index, "stage_name": ctx.stage.name,
                  "lr_start": lr, "train": train, "val": val,
                  "method": method.stats(self.model), "train_time_s": train_s,
                  "train_img_s": images / train_s, "epoch_time_s": time.time() - t0}
        # Metrics before the checkpoint: a run stopped in between resumes at this epoch and truncates its record.
        run.log_epoch(record)
        run.write_json("summary.json", self._summary_dict(val, epoch))
        self._save(run, epoch, is_best)
        print(f"epoch {epoch} [{ctx.stage.name}] train loss {train['loss']:.4f} acc {train['acc1']:.2f} | "
              f"val loss {val['loss']:.4f} acc1 {val['acc1']:.2f} acc5 {val['acc5']:.2f} | "
              f"{record['train_img_s']:.0f} img/s, {record['epoch_time_s']:.0f} s", flush=True)

    def _train_epoch(self) -> dict[str, float]:
        cfg, ctx, method, model = self.cfg, self.ctx, self.method, self.model
        model.train()
        self.data.set_epoch(cfg.train.seed, ctx.epoch)
        method.on_epoch_start(ctx)
        sums = RunningSums()
        t_log = time.time()
        for step, batch in enumerate(self.data.train):
            x, y = self.to_device(batch)
            ctx.step = step
            method.on_step_start(ctx)
            with autocast(cfg.train.amp, self.device):
                logits = model(x)
                losses = self.distiller.losses(x, logits, y)
                losses.update(method.loss_terms(ctx, StepOutput(x, y, logits)))
            loss = sum(losses.values())
            ctx.optimizer.zero_grad(set_to_none=True)
            self.scaler.scale(loss).backward()
            self.scaler.unscale_(ctx.optimizer)
            method.after_backward(ctx)
            if cfg.train.grad_clip > 0:
                nn.utils.clip_grad_norm_(model.parameters(), cfg.train.grad_clip)
            self.scaler.step(ctx.optimizer)
            self.scaler.update()
            ctx.scheduler.step()
            ctx.global_step += 1
            method.on_step_end(ctx)
            n = len(y)
            (top1,) = topk_correct(logits.detach().float(), y, (1,))
            sums.add(n, loss=loss * n, acc1=100 * top1, **{f"loss_{k}": v * n for k, v in losses.items()})
            if (step + 1) % cfg.train.log_every == 0:
                if not torch.isfinite(loss):
                    raise FloatingPointError(f"non-finite loss at epoch {ctx.epoch} step {step}: {losses}")
                rate = cfg.train.log_every * n / (time.time() - t_log)
                print(f"  epoch {ctx.epoch} step {step + 1}/{ctx.steps_per_epoch} loss {float(loss):.4f} "
                      f"lr {ctx.optimizer.param_groups[0]['lr']:.4g} {rate:.0f} img/s", flush=True)
                t_log = time.time()
        method.on_epoch_end(ctx)
        out = sums.means()
        if not math.isfinite(out["loss"]):
            raise FloatingPointError(f"non-finite mean training loss in epoch {ctx.epoch}")
        out["images"] = sums.count
        return out

    # ------------------------------------------------------------------------------------------- state
    def _save(self, run: RunDir, epoch: int, is_best: bool) -> None:
        ctx = self.ctx
        weights = {"model": self.model.state_dict(), "method": self.method.state_dict(), "stage": ctx.stage_index,
                   "epoch": epoch}
        if is_best:  # first: last.pt records the new best, so a stop in between must not leave best.pt behind it
            save_checkpoint(run.checkpoints / "best.pt", {**weights, "val": self.best})
        save_checkpoint(run.checkpoints / "last.pt",
                        {**weights, "optimizer": ctx.optimizer.state_dict(), "scheduler": ctx.scheduler.state_dict(),
                         "scaler": self.scaler.state_dict(), "rng": rng_state(), "best": self.best})

    def _summary_dict(self, last_val: dict[str, float], epoch: int) -> dict[str, Any]:
        return {"best": self.best, "last": {"epoch": epoch, **{f"val_{k}": v for k, v in last_val.items()}}}

    def _summary(self, run: RunDir) -> dict[str, Any]:
        return json.loads(run.summary.read_text())
