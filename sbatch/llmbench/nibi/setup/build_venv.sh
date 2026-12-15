#!/bin/bash
#SBATCH --job-name=llmb-venv
#SBATCH --account=def-seokbum_cpu
#SBATCH --cpus-per-task=2
#SBATCH --mem=8G
#SBATCH --time=00:30:00
#SBATCH --output=/scratch/sdmuhsin/llmbench/logs/%x-%j.out
# nibi / setup: the llmbench venv, offline from the Alliance wheelhouse (the login node is loaded, so a short CPU job).
# Pins = the qbench venv's (torch 2.9.1, torchvision 0.24.1, numpy 2.5.3, torchinfo 1.8.0) plus the HF stack (wheelhouse versions).
set -euo pipefail
VENV=/scratch/sdmuhsin/llmbench/venv

module load StdEnv/2023 arrow/21.0.0 python/3.12.4   # pyarrow (for datasets) comes from the arrow module

virtualenv --no-download "$VENV"
"$VENV/bin/pip" install --no-index --upgrade pip
"$VENV/bin/pip" install --no-index torch==2.9.1 torchvision==0.24.1 numpy==2.5.3 torchinfo==1.8.0 \
    transformers accelerate datasets tokenizers huggingface_hub safetensors sentencepiece pandas tqdm \
    scipy pyyaml timm einops h5py packaging mpmath sympy
"$VENV/bin/python" -c "import torch, torchvision, transformers, datasets, timm, einops, yaml, h5py; print(torch.__version__, torchvision.__version__, transformers.__version__, datasets.__version__)"
