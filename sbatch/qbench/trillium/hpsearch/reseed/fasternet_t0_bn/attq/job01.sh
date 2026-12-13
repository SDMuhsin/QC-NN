#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_fasternet_t0_bn_attq_j01
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / fasternet_t0_bn / attq, job 1: runs wave2:t12 seed 2, wave2:t11 seed 2, wave2:t04 seed 2 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=attq train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=attq/wave2_t12_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.000414 method.params.t_min=-1.35 method.params.t_max=0.9524 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=attq train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=attq/wave2_t11_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.0003785 method.params.t_min=-1.769 method.params.t_max=0.7787 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=attq train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=attq/wave2_t04_s2 data.num_workers=4 train.seed=2 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/fasternet_t0_bn/fp/t16/checkpoints/best.pt optim.lr=0.0006855 method.params.t_min=-1.229 method.params.t_max=1.218 &
wait
