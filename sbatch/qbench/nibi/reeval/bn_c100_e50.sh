#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=00:45:00
#SBATCH --job-name=reeval_bnc100_ttq
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# reeval / bn_c100_e50 / ttq: re-score checkpoints/last.pt of seeds 100..109 on val and test with the current code.
# Seeds 100..102 were trained on nibi, seeds 103..109 are byte-identical copies of the rorqual run directories (last.pt sha256 verified after the copy).

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/3f5750d
VENV=$SLURM_TMPDIR/qbench_venv   # node-local venv: the scratch filesystem reads library files far too slowly on compute nodes

module load python/3.12.4
virtualenv --no-download $VENV
source $VENV/bin/activate
pip install --no-index -q torch==2.9.1 torchvision==0.24.1 numpy==2.5.3 pyyaml scipy timm einops pillow tqdm h5py safetensors huggingface_hub torchinfo==1.8.0
cd $SNAP
export PYTHONPATH=$SNAP
export PYTHONDONTWRITEBYTECODE=1   # project space is read-only on compute nodes
export TORCH_HOME=/scratch/sdmuhsin/cache/torch
export MPLCONFIGDIR=/scratch/sdmuhsin/cache/mpl
export XDG_CACHE_HOME=/scratch/sdmuhsin/cache
export TRITON_CACHE_DIR=/scratch/sdmuhsin/cache/triton

cat $SNAP/VERSION
hostname

python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s100
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s101
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s102
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s103
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s104
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s105
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s106
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s107
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s108
python -m qbench reeval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/ttq/s109
