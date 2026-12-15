#!/bin/bash
#SBATCH --job-name=llmb-main-abd
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=8
#SBATCH --mem=64G
#SBATCH --time=02:00:00
#SBATCH --output=/scratch/sdmuhsin/llmbench/logs/%x-%j.out
# nibi / main / meta-llama/Llama-3.2-1B / arms (A) fp zero-shot, (B) QC right after conversion, (D) fp full fine-tune.
# Full test sets (22,419 items, 8 tasks), both metrics: log-likelihood multiple choice (primary, ~1 min per arm) and generation. (D): 2600 steps x batch 64 = 166,400 of commonsense170k's rows (~1 epoch), AdamW lr 2e-5
# (full-FT lr of the commonsense benchmark), warmup 3 %, cosine, wd 0, bf16 autocast over fp32 weights.
# Smoke (30470589): fp_ft 0.57 s/step -> ~25 min; eval 2-8 min per arm; expected total ~50 min on one H100. Runs beside arms_c.sh.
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
"$VENV/bin/python" -m llmbench run --arm fp_zeroshot --model $MODEL --seed $SEED --eval_limit $EVAL_LIMIT --eval_batch_size $EVAL_BATCH --out_dir $OUT/fp_zeroshot
"$VENV/bin/python" -m llmbench run --arm qc_init --model $MODEL --seed $SEED --eval_limit $EVAL_LIMIT --eval_batch_size $EVAL_BATCH --out_dir $OUT/qc_init
"$VENV/bin/python" -m llmbench run --arm fp_ft --model $MODEL --seed $SEED --steps $STEPS --batch_size $BATCH --micro_batch_size $MICRO --lr $LR --warmup_frac $WARMUP --eval_limit $EVAL_LIMIT --eval_batch_size $EVAL_BATCH --out_dir $OUT/fp_ft
