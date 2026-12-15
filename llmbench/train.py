"""The fine-tuning loop: AdamW, gradient accumulation, grad-norm clipping, one pass over the sampled rows.

Parameter groups (one AdamW, one LR multiplier per group):
* QC latents ``theta`` (QCLinear): lr ``qlr``, decoupled weight decay ``qwd``, cosine to 0 without warmup
  (``qc18.train.lr_lambdas``' theta schedule: the benchmark's);
* everything else trainable (QC scales, norms, embeddings / lm_head when unfrozen; for the fp full fine-tune all
  weights): lr ``lr``, no weight decay, linear warmup then cosine (``qc18.train.lr_lambdas``' main schedule).
fp32 parameters, bf16 autocast.
"""
import logging
import time
from dataclasses import dataclass
from typing import Dict, List, Sequence

import torch
from torch.utils.data import DataLoader

from qc18.train import lr_lambdas

from llmbench import data

logger = logging.getLogger("llmbench.train")
MAX_GRAD_NORM = 1.0     # HF Trainer default, as LLM-Adapters' finetune.py


@dataclass(frozen=True)
class TrainConfig:
    steps: int
    batch_size: int = 64
    micro_batch_size: int = 16
    cutoff_len: int = 512
    train_on_inputs: bool = True
    lr: float = 2e-5            # backbone / scales / norms
    warmup_frac: float = 0.03   # of the steps, linear warmup of the main groups
    qlr: float = 0.01331        # theta (QC)
    qwd: float = 0.1867
    seed: int = 0


def make_loader(tokenizer, records: Sequence[Dict[str, str]], cfg: TrainConfig, shuffle: bool) -> DataLoader:
    gen = torch.Generator()
    gen.manual_seed(cfg.seed)
    examples = [data.tokenize_example(tokenizer, r, cfg.cutoff_len, cfg.train_on_inputs) for r in records]
    return DataLoader(examples, batch_size=cfg.micro_batch_size, shuffle=shuffle, generator=gen if shuffle else None,
                      drop_last=False, collate_fn=lambda b: data.collate_right_padded(b, tokenizer.pad_token_id))


def _loss(model, batch, device) -> torch.Tensor:
    batch = {k: v.to(device, non_blocking=True) for k, v in batch.items()}
    with torch.autocast(device_type=device.type, dtype=torch.bfloat16):
        return model(**batch).loss


@torch.no_grad()
def heldout_loss(model, loader, device) -> float:
    model.eval()
    tot, n = 0.0, 0
    for batch in loader:
        tot += float(_loss(model, batch, device)) * len(batch["input_ids"])
        n += len(batch["input_ids"])
    return tot / max(n, 1)


def build_optimizer(model, cfg: TrainConfig):
    """(AdamW, per-group LR lambdas).  Group 0: everything but theta; group 1 (if any): theta."""
    theta = [p for n, p in model.named_parameters() if p.requires_grad and n.endswith("qc.theta")]
    ids = {id(p) for p in theta}
    rest = [p for p in model.parameters() if p.requires_grad and id(p) not in ids]
    main, cosine = lr_lambdas(1, cfg.steps, cfg.warmup_frac)
    groups, lambdas = [{"params": rest, "lr": cfg.lr, "weight_decay": 0.0}], [main]
    if theta:
        groups.append({"params": theta, "lr": cfg.qlr, "weight_decay": cfg.qwd})
        lambdas.append(cosine)
    return torch.optim.AdamW(groups), lambdas


def train(model, tokenizer, train_records: Sequence[Dict[str, str]], val_records: Sequence[Dict[str, str]],
          cfg: TrainConfig, device, log_every: int = 10) -> Dict[str, object]:
    """Train in place for ``cfg.steps`` optimizer steps (one pass; the rows are consumed in order)."""
    if cfg.batch_size % cfg.micro_batch_size:
        raise SystemExit("FAIL CLOSED: batch_size must be a multiple of micro_batch_size.")
    accum = cfg.batch_size // cfg.micro_batch_size
    need = cfg.steps * cfg.batch_size
    if len(train_records) < need:
        raise SystemExit(f"FAIL CLOSED: {cfg.steps} steps x {cfg.batch_size} need {need} rows, got {len(train_records)}.")
    loader = make_loader(tokenizer, train_records[:need], cfg, shuffle=False)
    val_loader = make_loader(tokenizer, val_records, cfg, shuffle=False) if val_records else None
    optimizer, lambdas = build_optimizer(model, cfg)
    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lambdas)
    trainable = [p for g in optimizer.param_groups for p in g["params"]]
    logger.info("steps=%d batch=%d (micro %d x accum %d) trainable tensors %d params %.1fM", cfg.steps,
                cfg.batch_size, cfg.micro_batch_size, accum, len(trainable), sum(p.numel() for p in trainable) / 1e6)
    val_before = heldout_loss(model, val_loader, device) if val_loader else float("nan")
    torch.cuda.reset_peak_memory_stats(device)
    torch.cuda.synchronize(device)
    model.train()
    loss_log: List[float] = []
    window: List[float] = []
    t0 = time.time()
    batches = iter(loader)
    for step in range(1, cfg.steps + 1):
        for _ in range(accum):
            loss = _loss(model, next(batches), device)
            if not torch.isfinite(loss):
                raise FloatingPointError(f"non-finite training loss {float(loss)} at step {step}")
            (loss / accum).backward()
            window.append(float(loss))
        torch.nn.utils.clip_grad_norm_(trainable, MAX_GRAD_NORM)
        optimizer.step()
        scheduler.step()
        optimizer.zero_grad(set_to_none=True)
        if step % log_every == 0 or step == cfg.steps or step == 1:
            loss_log.append(sum(window) / len(window))
            window = []
            logger.info("step %d/%d loss %.4f (%.2f s/step)", step, cfg.steps, loss_log[-1],
                        (time.time() - t0) / step)
    torch.cuda.synchronize(device)
    train_s = time.time() - t0
    val_after = heldout_loss(model, val_loader, device) if val_loader else float("nan")
    logger.info("trained %d steps in %.0f s; held-out loss %.4f -> %.4f", cfg.steps, train_s, val_before, val_after)
    return {"steps": cfg.steps, "train_seconds": train_s, "s_per_step": train_s / cfg.steps,
            "loss_first": loss_log[0], "loss_last": loss_log[-1], "heldout_before": val_before,
            "heldout_after": val_after, "peak_mem_mib": torch.cuda.max_memory_allocated(device) / 2 ** 20,
            "n_trainable": sum(p.numel() for p in trainable)}
