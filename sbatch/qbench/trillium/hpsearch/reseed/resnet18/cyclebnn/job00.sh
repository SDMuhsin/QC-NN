#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_resnet18_cyclebnn_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / resnet18 / cyclebnn, job 0: runs wave2_scratch:t10 seed 1, wave2_scratch:t09 seed 1, wave2_scratch:t16 seed 1 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=resnet18 method.name=cyclebnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=cyclebnn/wave2_scratch_t10_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt optim.lr=0.0007736 optim.weight_decay=3.023e-06 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=cyclebnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=cyclebnn/wave2_scratch_t09_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt optim.lr=0.001042 optim.weight_decay=2.432e-05 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=cyclebnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=cyclebnn/wave2_scratch_t16_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt optim.lr=0.0004168 optim.weight_decay=1.957e-06 &
wait
