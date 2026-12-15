#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:40:00
#SBATCH --job-name=fin_bnc100_fp_j02
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / bn_c100_e50 / fp, job 2: seeds 104, 105, 106 (3 concurrent on the one GPU), 50 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run.
# Each train line is its source trial's line (fp/trials.csv bnext_tiny/fp/t10) with only data.name, train.epochs, train.seed, run.out_root, run.name changed; every value is hardcoded.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/ce0a231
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

python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=fp train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=fp/s104 data.num_workers=4 train.seed=104 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.002434 optim.weight_decay=4.941e-05 &
python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=fp train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=fp/s105 data.num_workers=4 train.seed=105 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.002434 optim.weight_decay=4.941e-05 &
python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=fp train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=fp/s106 data.num_workers=4 train.seed=106 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.002434 optim.weight_decay=4.941e-05 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s104 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s104 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s105 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s105 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s106 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s106 --split test --ckpt last
