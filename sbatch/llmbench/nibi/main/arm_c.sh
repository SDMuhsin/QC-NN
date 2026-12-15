#!/bin/bash
#SBATCH --job-name=llmb-main-c
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=8
#SBATCH --mem=64G
#SBATCH --time=02:30:00
#SBATCH --output=/scratch/sdmuhsin/llmbench/logs/%x-%j.out
# nibi / main / meta-llama/Llama-3.2-1B / arm (C) QC after a fine-tune on commonsense170k, full test sets (22,419 items),
# both metrics (log-likelihood multiple choice = primary, generation = secondary).
# 2600 steps x batch 64 (~1 epoch). Parameters trained: QC latents theta (AdamW lr 0.01331, wd 0.1867, cosine without warmup =
# the r18 CIFAR-10 qc_a32 finals line's qlr / qwd), plus the QC scales and RMSNorms (AdamW lr 2e-5 = full-FT lr, warmup 3 %, cosine, wd 0);
# embeddings / lm_head frozen. No distillation. Smoke (30470589): 1.02 s/step -> ~44 min + eval 2-8 min + load; expected ~55 min. Runs beside arms_abd.sh.
set -euo pipefail

SNAP=/project/def-seokbum/sdmuhsin/qc-nn_llmbench
VENV=/scratch/sdmuhsin/llmbench/venv
OUT=/scratch/sdmuhsin/llmbench/runs/main
MODEL=meta-llama/Llama-3.2-1B
SEED=42
STEPS=2600
BATCH=64
MICRO=16
LR=2e-5
WARMUP=0.03
QLR=0.01331
QWD=0.1867
FREEZE_EMBEDDINGS=1
EVAL_LIMIT=0        # 0 = full test sets
EVAL_BATCH=32

module load StdEnv/2023 arrow/21.0.0 python/3.12.4

export HF_HOME=/scratch/sdmuhsin/llmbench/hf_home
export HF_HUB_OFFLINE=1
export HF_DATASETS_OFFLINE=1
export TRANSFORMERS_OFFLINE=1
export LLMBENCH_DATA_DIR=/scratch/sdmuhsin/llmbench/data
export PYTHONDONTWRITEBYTECODE=1   # project space is read-only on compute nodes
export TOKENIZERS_PARALLELISM=false

nvidia-smi --query-gpu=name,memory.total --format=csv,noheader
cd "$SNAP"
"$VENV/bin/python" -m llmbench run --arm qc_ft --model $MODEL --seed $SEED --steps $STEPS --batch_size $BATCH --micro_batch_size $MICRO --lr $LR --warmup_frac $WARMUP --qlr $QLR --qwd $QWD --freeze_embeddings $FREEZE_EMBEDDINGS --eval_limit $EVAL_LIMIT --eval_batch_size $EVAL_BATCH --out_dir $OUT/qc_ft
