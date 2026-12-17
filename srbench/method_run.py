"""Train PlainUSR-M x4 with one of the benchmark's quantization methods (``srbench.methods``).

``python -m srbench.method_run --method ttq --out runs/srbench/ttq --iters 150000 --init runs/srbench/fp/final.pt``
(arms: fp, qc_a32, qc, ttq, attq, pttq, ema_pttq, esbnn, cyclebnn; ``--lr`` is the backbone Adam lr; ``--seed`` seeds torch,
numpy, python and the patch sampling, and is written to ``summary.json``)

The loop is qbench's trainer step by step (stages, per-stage optimizer and scheduler, the method's hooks around every
step and chunk), with L1 on SR patches instead of cross entropy.  No resume: a crashed run restarts.
"""
from __future__ import annotations

import argparse
import json
import time
from pathlib import Path

import torch

from qbench.engine.seed import seed_everything
from qbench.methods.base import StepOutput, TrainContext

from .data import TEST_SETS, Prefetcher, load_div2k
from .evaluate import Sets, evaluate, load_sets, write_results
from .methods import ARMS, FROM_FP, SRQC, build_sr_method, make_config, stabilize_softpool
from .model import PlainUSR
from .provenance import code_version


def final_evaluation(model: torch.nn.Module, sets: Sets, device: torch.device, out: Path,
                     final_sets: tuple[str, ...] = TEST_SETS) -> dict[str, dict[str, float]]:
    """The run's final evaluation (``results.csv`` in ``out``); the ``results`` entry of ``summary.json``.  Also used by
    ``srbench.reeval``."""
    res = evaluate(model, {n: sets[n] for n in final_sets}, device)
    write_results(out / "results.csv", res)
    return {k: {"psnr_y": v[0], "ssim_y": v[1]} for k, v in res.items()}


def run(method_name: str, out: Path, iters: int, init: Path | None, device: str, chunk: int = 1000, lr: float = 5e-4,
        batch: int = 32, patch: int = 64, seed: int = 1, warmup: int = 200, eval_every: int = 10000,
        log_every: int = 100, train_images: int | None = None, final_sets: tuple[str, ...] = TEST_SETS) -> dict:
    if (method_name in FROM_FP) != (init is not None):
        raise ValueError(f"{method_name}: {'needs' if method_name in FROM_FP else 'must not have'} --init")
    out.mkdir(parents=True, exist_ok=True)
    dev = torch.device(device)
    seed_everything(seed, deterministic=False)         # python / numpy / torch; cuDNN autotuning on
    torch.backends.cuda.matmul.allow_tf32 = torch.backends.cudnn.allow_tf32 = True
    cfg = make_config(method_name, iters, chunk, lr, warmup)
    method = build_sr_method(cfg).to(dev)
    model = PlainUSR().to(dev)
    if init is not None:
        method.load_init(model, torch.load(init, map_location=dev))
    stabilize_softpool(model)
    sets = load_sets()
    hr, lr_imgs = load_div2k(limit=train_images)
    SRQC.recal_source = (hr, lr_imgs)
    data = Prefetcher(hr, lr_imgs, batch, patch, seed * 100003, dev)
    ctx = TrainContext(cfg, model, dev, steps_per_epoch=chunk, to_device=lambda b: tuple(
        t.to(dev).float().div_(255.0) for t in b))
    log = open(out / "eval_log.csv", "a")
    t0, first = time.time(), 0
    for si, stage in enumerate(method.stages()):
        model = method.prepare(model, si).to(dev)
        ctx.model, ctx.stage_index, ctx.stage = model, si, stage
        ctx.optimizer = method.build_optimizer(model, stage.optim)
        ctx.scheduler = method.build_scheduler(ctx.optimizer, stage, chunk)
        method.on_stage_start(ctx)
        print(f"stage {stage.name}: {stage.epochs} chunks of {chunk}, params "
              f"{sum(p.numel() for p in model.parameters())}", flush=True)
        for epoch in range(first, first + stage.epochs):
            ctx.epoch, ctx.global_step = epoch, epoch * chunk
            model.train()
            method.on_epoch_start(ctx)
            for step in range(chunk):
                ctx.step = step
                method.on_step_start(ctx)
                x, y = data.next()
                pred = model(x)
                loss = (pred - y).abs().mean()
                loss = loss + sum(method.loss_terms(ctx, StepOutput(x, y, pred)).values())
                ctx.optimizer.zero_grad(set_to_none=True)
                loss.backward()
                method.after_backward(ctx)
                if cfg.train.grad_clip > 0:
                    torch.nn.utils.clip_grad_norm_(model.parameters(), cfg.train.grad_clip)
                ctx.optimizer.step()
                ctx.scheduler.step()
                ctx.global_step += 1
                method.on_step_end(ctx)
                if ctx.global_step % log_every == 0:
                    if not torch.isfinite(loss):
                        raise FloatingPointError(f"non-finite loss at iteration {ctx.global_step}")
                    print(f"it {ctx.global_step} loss {loss.item():.5f} lr {ctx.optimizer.param_groups[0]['lr']:.2e} "
                          f"{(time.time() - t0) / log_every:.4f} s/it mem "
                          f"{torch.cuda.max_memory_allocated(dev) / 2**30 if dev.type == 'cuda' else 0:.2f} GiB", flush=True)
                    t0 = time.time()
            method.on_epoch_end(ctx)
            it = ctx.global_step
            if it % eval_every == 0 or it == iters:
                res = evaluate(model, {"Set5": sets["Set5"]}, dev)
                log.write(f"{it},{res['Set5'][0]:.4f},{res['Set5'][1]:.5f},{loss.item():.5f}\n")
                log.flush()
                print(f"eval it {it} Set5 PSNR {res['Set5'][0]:.3f} SSIM {res['Set5'][1]:.4f}", flush=True)
                t0 = time.time()
        first += stage.epochs
    torch.save(model.state_dict(), out / "final.pt")
    results = final_evaluation(model, sets, dev, out, final_sets)
    summary = {"method": method_name, "iters": iters, "chunk": chunk, "lr": lr, "batch": batch, "patch": patch,
               "seed": seed, "code": code_version(), "init": str(init) if init else None, "method_params": method.describe()["params"],
               "deployable": bool(method.deployable(model)), "stats": method.stats(model),
               "results": results}
    (out / "summary.json").write_text(json.dumps(summary, indent=1, default=float))
    print("final", json.dumps(summary["results"]), flush=True)
    return summary


def main() -> None:
    p = argparse.ArgumentParser(prog="srbench.method_run")
    p.add_argument("--method", choices=ARMS, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--iters", type=int, required=True)
    p.add_argument("--init", type=Path, default=None)
    p.add_argument("--device", default="cuda:0")
    p.add_argument("--seed", type=int, default=1, help="seeds torch / numpy / python and the patch sampling")
    p.add_argument("--lr", type=float, default=5e-4, help="backbone Adam learning rate")
    p.add_argument("--final-sets", nargs="+", default=list(TEST_SETS), choices=TEST_SETS)
    p.add_argument("--chunk", type=int, default=1000)
    p.add_argument("--warmup", type=int, default=200)
    p.add_argument("--eval-every", type=int, default=10000)
    p.add_argument("--log-every", type=int, default=100)
    p.add_argument("--train-images", type=int, default=None)
    a = p.parse_args()
    run(a.method, a.out, a.iters, a.init, a.device, chunk=a.chunk, lr=a.lr, seed=a.seed, warmup=a.warmup, eval_every=a.eval_every,
        log_every=a.log_every, train_images=a.train_images, final_sets=tuple(a.final_sets))


if __name__ == "__main__":
    main()
