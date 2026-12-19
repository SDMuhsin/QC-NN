#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=reeval_bnmnist_ttq
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reeval / bn_mnist_e50 / ttq: re-score checkpoints/last.pt of seeds 100..109 on val and test with the current code.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/3f5750d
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

python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s100
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s101
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s102
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s103
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s104
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s105
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s106
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s107
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s108
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_mnist_e50/mnist/bnext_tiny/ttq/s109
