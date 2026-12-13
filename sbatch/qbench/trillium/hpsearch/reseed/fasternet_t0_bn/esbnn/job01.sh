#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_fasternet_t0_bn_esbnn_j01
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / fasternet_t0_bn / esbnn, job 1: runs wave2_scratch:t08 seed 2, wave2_scratch:t15 seed 2, wave2_scratch:t05 seed 2 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=esbnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=esbnn/wave2_scratch_t08_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.002847 method.params.weight_decay_other=0.0003623 method.params.temperature_decay=0.8956 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=esbnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=esbnn/wave2_scratch_t15_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.00244 method.params.weight_decay_other=0.002149 method.params.temperature_decay=0.8578 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=esbnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=esbnn/wave2_scratch_t05_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.001724 method.params.weight_decay_other=0.0009894 method.params.temperature_decay=0.9638 &
wait
