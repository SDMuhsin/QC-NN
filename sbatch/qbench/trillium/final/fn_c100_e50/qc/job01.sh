#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:40:00
#SBATCH --job-name=fin_fnc100_qc_j01
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / fn_c100_e50 / qc, job 1: seeds 103, 104, 105 (3 concurrent on the one GPU), 50 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run. Needs fp/s100 checkpoint (fp/job00.sh).
# Each train line is its source trial's line (wave2/trials.csv fasternet_t0_bn/qc/t03) with only data.name, train.epochs, train.seed, run.out_root, run.name, model.init/distill.teacher (CIFAR-10 10-epoch fp checkpoint -> cifar100 50-epoch fp seed 100 checkpoint) changed; every value is hardcoded.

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

python -m qbench train data.name=cifar100 model.name=fasternet_t0_bn method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50 run.name=qc/s103 data.num_workers=4 train.seed=103 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s100/checkpoints/best.pt optim.lr=0.2982 optim.weight_decay=0.0006652 method.params.qlr=0.01738 method.params.qwd=0.1451 method.params.ste_scale=0.591 &
python -m qbench train data.name=cifar100 model.name=fasternet_t0_bn method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50 run.name=qc/s104 data.num_workers=4 train.seed=104 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s100/checkpoints/best.pt optim.lr=0.2982 optim.weight_decay=0.0006652 method.params.qlr=0.01738 method.params.qwd=0.1451 method.params.ste_scale=0.591 &
python -m qbench train data.name=cifar100 model.name=fasternet_t0_bn method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50 run.name=qc/s105 data.num_workers=4 train.seed=105 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/fp/s100/checkpoints/best.pt optim.lr=0.2982 optim.weight_decay=0.0006652 method.params.qlr=0.01738 method.params.qwd=0.1451 method.params.ste_scale=0.591 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/qc/s103 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/qc/s103 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/qc/s104 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/qc/s104 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/qc/s105 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c100_e50/cifar100/fasternet_t0_bn/qc/s105 --split test --ckpt last
