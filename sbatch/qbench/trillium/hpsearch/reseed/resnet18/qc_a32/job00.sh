#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_resnet18_qc_a32_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / resnet18 / qc_a32, job 0: runs qc_a32:t08 seed 1, t09 seed 1, t02 seed 1 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=resnet18 method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc_a32/qc_a32_t08_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.1523 optim.weight_decay=0.0008387 method.params.qlr=0.01931 method.params.qwd=0.05113 method.params.ste_scale=0.5948 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc_a32/qc_a32_t09_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.02278 optim.weight_decay=0.0009256 method.params.qlr=0.01286 method.params.qwd=0.2394 method.params.ste_scale=0.4302 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc_a32/qc_a32_t02_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.03254 optim.weight_decay=0.001138 method.params.qlr=0.01331 method.params.qwd=0.1867 method.params.ste_scale=0.5785 &
wait
