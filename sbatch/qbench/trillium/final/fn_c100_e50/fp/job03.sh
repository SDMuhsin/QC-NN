#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:20:00
#SBATCH --job-name=fin_fnc100_fp_j03
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / fn_c100_e50 / fp, job 3: seeds 107, 108, 109 (3 concurrent on the one GPU), 50 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run.
# Each train line is its source trial's line (fp/trials.csv fasternet_t0_bn/fp/t16) with only data.name, train.epochs, train.seed, run.out_root, run.name changed; every value is hardcoded.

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

python -m qbench train data.name=cifar100 model.name=fasternet_t0_bn method.name=fp train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50 run.name=fp/s107 data.num_workers=4 train.seed=107 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.07021 optim.weight_decay=0.0002447 &
python -m qbench train data.name=cifar100 model.name=fasternet_t0_bn method.name=fp train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50 run.name=fp/s108 data.num_workers=4 train.seed=108 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.07021 optim.weight_decay=0.0002447 &
python -m qbench train data.name=cifar100 model.name=fasternet_t0_bn method.name=fp train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50 run.name=fp/s109 data.num_workers=4 train.seed=109 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=false optim.lr=0.07021 optim.weight_decay=0.0002447 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s107 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s107 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s108 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s108 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s109 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s109 --split test --ckpt last
