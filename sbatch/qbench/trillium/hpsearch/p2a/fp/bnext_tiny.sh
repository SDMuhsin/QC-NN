#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp2a_fp_bnext_tiny
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# hpsearch p2a, part fp: CIFAR-10 / bnext_tiny / fp, 10 epochs, seed 0, recipe defaults, distillation off.  Init / teacher
# of every later bnext_tiny run of p2a.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/f28773b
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
nproc
nvidia-smi -L
python -c "import torch; print(torch.__version__, torch.cuda.is_available())"

python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=fp train.epochs=10 train.seed=0 distill.enabled=false run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/fp data.root=/scratch/sdmuhsin/data data.num_workers=4
