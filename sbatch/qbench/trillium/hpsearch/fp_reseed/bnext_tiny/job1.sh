#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_bnext_tiny_fpreseed_j1
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# cifar10_fp / bnext_tiny / fp, reseed job 1: seed 2 of trials t10, t08, t04 (3 concurrent on the one GPU), 10 epochs on cifar10.
# Every value below is hardcoded.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/c0af53f
VENV=/scratch/sdmuhsin/qbench_venv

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

python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=fp train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/fp run.name=fp/t10_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.002434 optim.weight_decay=4.941e-05 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=fp train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/fp run.name=fp/t08_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.0023 optim.weight_decay=4.348e-06 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=fp train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/fp run.name=fp/t04_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.001976 optim.weight_decay=0.0008666 &
wait
