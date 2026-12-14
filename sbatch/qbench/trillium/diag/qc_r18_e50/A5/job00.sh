#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=diag_qc_A5
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# diag / qc_r18_e50 / A5 (qc_a32), seeds 200, 201, 202 (3 concurrent on the one GPU), 50 epochs on cifar10, then the official-test evaluation of best and last of each run. Needs fp/s100 checkpoint of final/r18_c10_e50.
# Each train line is the final r18_c10_e50 qc_a32 line (qc_a32/trials.csv resnet18/qc/t02) with train.epochs, train.seed, run.out_root, run.name changed, method.params.diagnostics=true added and the arm overrides at the end of the line; every value is hardcoded.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/874318c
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

python -m qbench train data.name=cifar10 model.name=resnet18 method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50 run.name=qc_a32/A5_s200 data.num_workers=4 train.seed=200 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/r18_c10_e50/cifar10/resnet18/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c10_e50/cifar10/resnet18/fp/s100/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.03254 optim.weight_decay=0.001138 method.params.qlr=0.01331 method.params.qwd=0.1867 method.params.ste_scale=0.5785 method.params.diagnostics=true method.params.theta_warmup_epochs=2 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50 run.name=qc_a32/A5_s201 data.num_workers=4 train.seed=201 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/r18_c10_e50/cifar10/resnet18/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c10_e50/cifar10/resnet18/fp/s100/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.03254 optim.weight_decay=0.001138 method.params.qlr=0.01331 method.params.qwd=0.1867 method.params.ste_scale=0.5785 method.params.diagnostics=true method.params.theta_warmup_epochs=2 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50 run.name=qc_a32/A5_s202 data.num_workers=4 train.seed=202 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/r18_c10_e50/cifar10/resnet18/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c10_e50/cifar10/resnet18/fp/s100/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.03254 optim.weight_decay=0.001138 method.params.qlr=0.01331 method.params.qwd=0.1867 method.params.ste_scale=0.5785 method.params.diagnostics=true method.params.theta_warmup_epochs=2 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50/cifar10/resnet18/qc_a32/A5_s200 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50/cifar10/resnet18/qc_a32/A5_s200 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50/cifar10/resnet18/qc_a32/A5_s201 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50/cifar10/resnet18/qc_a32/A5_s201 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50/cifar10/resnet18/qc_a32/A5_s202 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/diag/qc_r18_e50/cifar10/resnet18/qc_a32/A5_s202 --split test --ckpt last
