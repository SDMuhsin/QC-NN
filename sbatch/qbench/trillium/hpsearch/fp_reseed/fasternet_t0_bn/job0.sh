#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_fasternet_t0_bn_fpreseed_j0
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# cifar10_fp / fasternet_t0_bn / fp, reseed job 0: seed 1 of trials t13, t16, t02 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=fp train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/fp run.name=fp/t13_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.1253 optim.weight_decay=2.398e-05 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=fp train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/fp run.name=fp/t16_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.07021 optim.weight_decay=0.0002447 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=fp train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/fp run.name=fp/t02_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.06807 optim.weight_decay=6.024e-05 &
wait
