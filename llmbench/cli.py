"""``python -m llmbench run``: one arm of the QC-on-Llama commonsense check.

Arms:
  fp_zeroshot  the pretrained model, evaluated as is;
  qc_init      QC right after conversion (no training);
  qc_ft        QC, then a fine-tune on commonsense170k (QC latents + scales + norms; embeddings frozen by default);
  fp_ft        the pretrained model, full fine-tune with the same steps / batch / data.
Every arm ends with the evaluation of all eight tasks (bf16, greedy, the LLM-Adapters protocol) and writes
``results.csv`` (one row per task), ``run.json`` and the per-item predictions into ``--out_dir``.
"""
import argparse
import json
import logging
import os
import time

import torch

from llmbench import data, evaluate, qc_linear, report, train

logger = logging.getLogger("llmbench")
ARMS = ("fp_zeroshot", "qc_init", "qc_ft", "fp_ft")


def _parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="llmbench")
    p.add_argument("command", choices=["run"])
    p.add_argument("--arm", required=True, choices=ARMS)
    p.add_argument("--model", default="meta-llama/Llama-3.2-1B")
    p.add_argument("--out_dir", required=True)
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--eval_limit", type=int, default=0, help="items per task, seeded subsample; 0 = full test sets")
    p.add_argument("--eval_batch_size", type=int, default=32)
    p.add_argument("--mc_limit", type=int, default=0, help="items per task for the log-likelihood metric; 0 = full")
    p.add_argument("--mc_batch_size", type=int, default=32, help="(item, option) sequences per forward")
    p.add_argument("--tasks", default=",".join(data.TASKS))
    p.add_argument("--steps", type=int, default=0)
    p.add_argument("--batch_size", type=int, default=64)
    p.add_argument("--micro_batch_size", type=int, default=16)
    p.add_argument("--cutoff_len", type=int, default=512)
    p.add_argument("--val_size", type=int, default=120)
    p.add_argument("--lr", type=float, default=2e-5)
    p.add_argument("--warmup_frac", type=float, default=0.03)
    p.add_argument("--qlr", type=float, default=0.01331)
    p.add_argument("--qwd", type=float, default=0.1867)
    p.add_argument("--qc_block", type=int, default=8)
    p.add_argument("--freeze_embeddings", type=int, default=1, help="qc_ft: keep embed_tokens / lm_head fixed")
    return p


def main(argv=None) -> None:
    a = _parser().parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    from transformers import AutoModelForCausalLM, AutoTokenizer
    torch.backends.cuda.matmul.allow_tf32 = False
    device = torch.device("cuda")
    os.makedirs(a.out_dir, exist_ok=True)
    t_start = time.time()
    tok = AutoTokenizer.from_pretrained(a.model)
    if tok.pad_token_id is None:
        tok.pad_token = tok.eos_token       # safe: training masks padding by position, generation has a mask
    model = AutoModelForCausalLM.from_pretrained(a.model, torch_dtype=torch.float32).to(device)
    run = {"args": vars(a), "arm": a.arm}
    if a.arm.startswith("qc"):
        run["qc"] = qc_linear.convert_to_qc(model, a.qc_block)
        logger.info("QC conversion: %s", run["qc"])
    if a.arm.endswith("_ft"):
        if a.steps <= 0:
            raise SystemExit("FAIL CLOSED: a fine-tune arm needs --steps > 0.")
        if a.arm == "qc_ft" and a.freeze_embeddings:
            model.get_input_embeddings().weight.requires_grad_(False)
        cfg = train.TrainConfig(steps=a.steps, batch_size=a.batch_size, micro_batch_size=a.micro_batch_size,
                                cutoff_len=a.cutoff_len, lr=a.lr, warmup_frac=a.warmup_frac, qlr=a.qlr, qwd=a.qwd,
                                seed=a.seed)
        rows, val = data.load_train_split(a.steps * a.batch_size + a.val_size, a.val_size, a.seed)
        run["train"] = train.train(model, tok, rows, val, cfg, device)
    if a.arm.startswith("qc"):
        qc_linear.refresh_all(model)
    model.to(torch.bfloat16)
    model.config.use_cache = True
    per_task, rate = evaluate.evaluate_all(model, tok, device, torch.bfloat16, a.eval_limit, a.eval_batch_size,
                                           a.tasks.split(","), os.path.join(a.out_dir, "predictions"),
                                           a.mc_limit, a.mc_batch_size)
    run["summary"] = report.summary(per_task)
    run["eval_items_per_s"] = rate
    run["wall_seconds"] = time.time() - t_start
    logger.info("\n%s", report.format_table(per_task))
    meta = {"arm": a.arm, "model": a.model, "seed": a.seed, "eval_limit": a.eval_limit, "mc_limit": a.mc_limit,
            "steps": a.steps if a.arm.endswith("_ft") else 0}
    train_cols = {f"train_{k}": v for k, v in run.get("train", {}).items()}
    report.write_rows([{**meta, "task": t, **m, **run["summary"], **train_cols}
                       for t, m in per_task.items()], os.path.join(a.out_dir, "results.csv"))
    with open(os.path.join(a.out_dir, "run.json"), "w") as fh:
        json.dump(run, fh, indent=1, default=str)
    logger.info("done in %.0f s", run["wall_seconds"])


if __name__ == "__main__":
    main()
