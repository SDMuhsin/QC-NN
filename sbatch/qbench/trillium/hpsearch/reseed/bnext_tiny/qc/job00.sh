#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp_rs_bnext_tiny_qc_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reseed / bnext_tiny / qc, job 0: runs wave2:t06 seed 1, wave2:t16 seed 1, wave2:t02 seed 1 (3 concurrent on the one GPU), 10 epochs on cifar10.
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

python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc/wave2_t06_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt optim.lr=0.000935 optim.weight_decay=0.01714 method.params.qlr=0.01678 method.params.qwd=0.2152 method.params.ste_scale=0.5896 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc/wave2_t16_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt optim.lr=0.001868 optim.weight_decay=0.04028 method.params.qlr=0.01926 method.params.qwd=0.1249 method.params.ste_scale=0.54 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=qc train.epochs=10 run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch/reseed run.name=qc/wave2_t02_s1 data.num_workers=4 train.seed=1 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/hpsearch/fp/cifar10/bnext_tiny/fp/t10/checkpoints/best.pt optim.lr=0.001633 optim.weight_decay=0.0006135 method.params.qlr=0.01796 method.params.qwd=0.04697 method.params.ste_scale=0.5184 &
wait
