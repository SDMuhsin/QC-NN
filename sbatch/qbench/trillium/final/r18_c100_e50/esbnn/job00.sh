#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:40:00
#SBATCH --job-name=fin_r18c100_esbnn_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / r18_c100_e50 / esbnn, job 0: seeds 100, 101, 102 (3 concurrent on the one GPU), 50 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run. Needs fp/s100 checkpoint (fp/job00.sh).
# Each train line is its source trial's line (wave2_scratch/trials.csv resnet18/esbnn/t16) with only data.name, train.epochs, train.seed, run.out_root, run.name, distill.teacher (CIFAR-10 10-epoch fp checkpoint -> cifar100 50-epoch fp seed 100 checkpoint) changed; every value is hardcoded.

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

python -m qbench train data.name=cifar100 model.name=resnet18 method.name=esbnn train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e50 run.name=esbnn/s100 data.num_workers=4 train.seed=100 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/fp/s100/checkpoints/best.pt optim.lr=0.001958 method.params.weight_decay_other=0.001045 method.params.temperature_decay=0.8811 &
python -m qbench train data.name=cifar100 model.name=resnet18 method.name=esbnn train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e50 run.name=esbnn/s101 data.num_workers=4 train.seed=101 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/fp/s100/checkpoints/best.pt optim.lr=0.001958 method.params.weight_decay_other=0.001045 method.params.temperature_decay=0.8811 &
python -m qbench train data.name=cifar100 model.name=resnet18 method.name=esbnn train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e50 run.name=esbnn/s102 data.num_workers=4 train.seed=102 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/fp/s100/checkpoints/best.pt optim.lr=0.001958 method.params.weight_decay_other=0.001045 method.params.temperature_decay=0.8811 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/esbnn/s100 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/esbnn/s100 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/esbnn/s101 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/esbnn/s101 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/esbnn/s102 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e50/cifar100/resnet18/esbnn/s102 --split test --ckpt last
