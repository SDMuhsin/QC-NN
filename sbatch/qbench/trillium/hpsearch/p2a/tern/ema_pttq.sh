#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp2a_tern_ema_pttq
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# hpsearch p2a, part tern: CIFAR-10 / resnet18 / ema_pttq, method.params.k in {1.0, 1.2, 1.4}, 10 epochs, seed 0, KD on,
# init / teacher = fp best.pt of p2a/fp.  The three trials run concurrently on the one GPU.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/f28773b
VENV=/scratch/sdmuhsin/qbench_venv
FP=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/fp/cifar10/resnet18/fp_s0/checkpoints/best.pt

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

python -m qbench train data.name=cifar10 model.name=resnet18 method.name=ema_pttq method.params.k=1.0 run.name=ema_pttq_k1.0 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/tern data.root=/scratch/sdmuhsin/data data.num_workers=4 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=ema_pttq method.params.k=1.2 run.name=ema_pttq_k1.2 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/tern data.root=/scratch/sdmuhsin/data data.num_workers=4 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=ema_pttq method.params.k=1.4 run.name=ema_pttq_k1.4 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/tern data.root=/scratch/sdmuhsin/data data.num_workers=4 &
wait
