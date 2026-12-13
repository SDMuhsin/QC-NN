#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_bnext_tiny_ema_pttq_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / bnext_tiny / ema_pttq, job 0: runs refine:t02 seed 1, refine:t07 seed 1, wave2:t02 seed 1 (3 concurrent on the one GPU), 10 epochs on cifar10.
# Each line is its source trial's line with only train.seed, run.out_root and run.name changed; every value is hardcoded.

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

python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=ema_pttq train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=ema_pttq/refine_t02_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt optim.lr=1.815e-05 method.params.k=1.195 method.params.beta=0.9168 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=ema_pttq train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=ema_pttq/refine_t07_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt optim.lr=1.268e-05 method.params.k=1.111 method.params.beta=0.8111 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=ema_pttq train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=ema_pttq/wave2_t02_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt optim.lr=1.503e-05 method.params.k=1.233 method.params.beta=0.8145 &
wait
