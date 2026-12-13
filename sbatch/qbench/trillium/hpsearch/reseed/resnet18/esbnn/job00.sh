#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_resnet18_esbnn_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / resnet18 / esbnn, job 0: runs wave2_scratch:t16 seed 1, wave2_scratch:t06 seed 1, wave2_scratch:t13 seed 1 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=resnet18 method.name=esbnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=esbnn/wave2_scratch_t16_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt optim.lr=0.001958 method.params.weight_decay_other=0.001045 method.params.temperature_decay=0.8811 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=esbnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=esbnn/wave2_scratch_t06_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt optim.lr=0.001549 method.params.weight_decay_other=0.007169 method.params.temperature_decay=0.8375 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=esbnn train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=esbnn/wave2_scratch_t13_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/resnet18/fp/t11/checkpoints/best.pt optim.lr=0.001386 method.params.weight_decay_other=0.001296 method.params.temperature_decay=0.8956 &
wait
