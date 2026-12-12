#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --partition=debug
#SBATCH --gpus-per-node=1
#SBATCH --time=00:15:00
#SBATCH --job-name=qb_smoke_qc_kd_r18_2ep
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/38ea585
VENV=/scratch/sdmuhsin/qbench_venv
OUT_ROOT=/scratch/sdmuhsin/qbench_runs/smoke
DATA_ROOT=/scratch/sdmuhsin/data
EPOCHS=2   # QC's two stages (s8kd, bin) need train.epochs >= 2: 1 epoch each
NUM_WORKERS=8   # 24 cores per GPU quarter node; MNIST is tiny
INIT=$OUT_ROOT/mnist/resnet18/fp_s0/checkpoints/best.pt   # FP run = init and (default) KD teacher

module load python/3.12.4
source $VENV/bin/activate
cd $SNAP
export PYTHONPATH=$SNAP
export PYTHONDONTWRITEBYTECODE=1   # project space is read-only on compute nodes
export TORCH_HOME=/scratch/sdmuhsin/cache/torch
export MPLCONFIGDIR=/scratch/sdmuhsin/cache/mpl
export XDG_CACHE_HOME=/scratch/sdmuhsin/cache
export TRITON_CACHE_DIR=/scratch/sdmuhsin/cache/triton

cat $SNAP/VERSION
hostname
nvidia-smi -L
python -c "import torch; print(torch.__version__, torch.cuda.is_available())"

python -m qbench train data.name=mnist model.name=resnet18 method.name=qc train.epochs=$EPOCHS train.seed=0 run.out_root=$OUT_ROOT distill.enabled=true model.init=$INIT data.root=$DATA_ROOT data.num_workers=$NUM_WORKERS
