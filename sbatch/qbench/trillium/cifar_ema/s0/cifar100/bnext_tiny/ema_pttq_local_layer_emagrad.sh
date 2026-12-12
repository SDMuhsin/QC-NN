#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=qb_ce_s0_cifar100_bnext_tiny_ema_pttq_local_layer_emagrad
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# Run of qbench/configs/grid/trillium_cifar_ema_s0.yaml: cifar100 / bnext_tiny / ema_pttq_local_layer_emagrad.  The python line is that spec's expansion
# (qbench/grid/jobs.py), including data.num_workers=4 (cost class light).  Needs the fp run of the same seed and model
# (teacher and init) to be finished.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/8ae6bbd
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
nvidia-smi -L
python -c "import torch; print(torch.__version__, torch.cuda.is_available())"

python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=ema_pttq_local_layer_emagrad train.epochs=5 train.seed=0 run.out_root=/scratch/sdmuhsin/qbench_runs/cifar_ema distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/cifar_ema/cifar100/bnext_tiny/fp_s0/checkpoints/best.pt data.root=/scratch/sdmuhsin/data data.num_workers=4
