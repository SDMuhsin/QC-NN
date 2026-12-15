"""Evaluate a causal LM on the eight commonsense test sets with the LLM-Adapters protocol."""
import json
import logging
import os
import time
from typing import Dict, Sequence, Tuple

from llmbench import data, generate, mc, report

logger = logging.getLogger("llmbench.evaluate")


def evaluate_all(model, tokenizer, device, autocast_dtype, limit: int, batch_size: int,
                 tasks: Sequence[str] = tuple(data.TASKS), pred_dir: str = "", mc_limit: int = 0,
                 mc_batch_size: int = 32) -> Tuple[Dict[str, Dict[str, float]], Dict[str, float]]:
    """Returns (per-task metrics, per-task generation items/s).  Two metrics per task: multiple-choice
    log-likelihood (PRIMARY, `llmbench.mc`, on `mc_limit` items) and generation (secondary, csr-comparable, on
    `limit` items).  A limit > 0 keeps the same seeded subsample of every task for every arm; 0 = the full test set.
    `pred_dir`: where each task's per-item predictions are written (empty = nowhere)."""
    import torch
    per_task: Dict[str, Dict[str, float]] = {}
    rate: Dict[str, float] = {}
    for name in tasks:
        records = data.load_eval_set(name, limit)
        if device.type == "cuda":
            torch.cuda.synchronize(device)
        t0 = time.time()
        mc_records = data.load_eval_set(name, mc_limit)
        mc_items = mc.score_task_mc(model, tokenizer, mc_records, mc_batch_size, device)
        if device.type == "cuda":
            torch.cuda.synchronize(device)
        mc_dt = time.time() - t0
        t0 = time.time()
        items = generate.score_task(model, tokenizer, records, data.TASKS[name].keywords, batch_size,
                                    autocast_dtype, device)
        if device.type == "cuda":
            torch.cuda.synchronize(device)
        dt = time.time() - t0
        per_task[name] = report.task_metrics(items, report.chance_level(records))
        per_task[name].update(mc.mc_metrics(mc_items))
        per_task[name].update({"mc_n": len(mc_records), "mc_chance": report.chance_level(mc_records),
                               "eval_seconds": dt, "mc_seconds": mc_dt})
        rate[name] = len(records) / dt
        logger.info("%-14s MC(n=%5d) norm %.4f raw %.4f chance %.3f %.1f s | gen(n=%5d) acc %.4f floor %.3f "
                    "parse %.3f %.1f s (%.1f items/s)", name, len(mc_records), per_task[name]["mc_acc_norm"],
                    per_task[name]["mc_acc_raw"], per_task[name]["mc_chance"], mc_dt, len(records),
                    per_task[name]["accuracy"], per_task[name]["floor"], per_task[name]["parse_rate"], dt, rate[name])
        if pred_dir:
            os.makedirs(pred_dir, exist_ok=True)
            with open(os.path.join(pred_dir, f"{name}.json"), "w") as fh:
                json.dump({"generation": items, "mc": mc_items}, fh)
    return per_task, rate
