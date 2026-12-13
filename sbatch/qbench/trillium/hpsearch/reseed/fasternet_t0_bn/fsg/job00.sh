#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=03:00:00
#SBATCH --job-name=hp_rs_fasternet_t0_bn_fsg_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / fasternet_t0_bn / fsg, job 0: runs fsg:t02 seed 1 (1 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=fsg train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=fsg/fsg_t02_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt method.params.length=1 method.params.meta_amp=true optim.lr=0.0009635 method.params.fast_lr=0.02638 &
wait
