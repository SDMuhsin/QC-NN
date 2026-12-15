#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=01:20:00
#SBATCH --job-name=fin_bnc100_attq_j02
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / bn_c100_e50 / attq, job 2: seeds 106, 107, 108 (3 concurrent on the one GPU), 50 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run. Needs fp/s100 checkpoint (fp/job00.sh).
# Each train line is its source trial's line (wave2/trials.csv bnext_tiny/attq/t07) with only data.name, train.epochs, train.seed, run.out_root, run.name, model.init/distill.teacher (CIFAR-10 10-epoch fp checkpoint -> cifar100 50-epoch fp seed 100 checkpoint) changed; every value is hardcoded.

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

python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=attq train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=attq/s106 data.num_workers=4 train.seed=106 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s100/checkpoints/best.pt optim.lr=0.0003247 method.params.t_min=-1.307 method.params.t_max=1.003 &
python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=attq train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=attq/s107 data.num_workers=4 train.seed=107 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s100/checkpoints/best.pt optim.lr=0.0003247 method.params.t_min=-1.307 method.params.t_max=1.003 &
python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=attq train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=attq/s108 data.num_workers=4 train.seed=108 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/fp/s100/checkpoints/best.pt optim.lr=0.0003247 method.params.t_min=-1.307 method.params.t_max=1.003 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/attq/s106 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/attq/s106 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/attq/s107 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/attq/s107 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/attq/s108 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/attq/s108 --split test --ckpt last
