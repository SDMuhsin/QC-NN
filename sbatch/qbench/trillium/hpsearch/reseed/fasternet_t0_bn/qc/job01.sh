#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_fasternet_t0_bn_qc_j01
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / fasternet_t0_bn / qc, job 1: runs wave2:t03 seed 2, wave2:t16 seed 2, wave2:t09 seed 2 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc/wave2_t03_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.2982 optim.weight_decay=0.0006652 method.params.qlr=0.01738 method.params.qwd=0.1451 method.params.ste_scale=0.591 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc/wave2_t16_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.08916 optim.weight_decay=0.0001166 method.params.qlr=0.007565 method.params.qwd=0.1666 method.params.ste_scale=0.7586 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc/wave2_t09_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.05182 optim.weight_decay=0.0005774 method.params.qlr=0.01105 method.params.qwd=0.04729 method.params.ste_scale=0.7993 &
wait
