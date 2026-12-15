#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=00:30:00
#SBATCH --job-name=fin_r18in1k_fp_j00
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / r18_in1k_e30 / fp: the torchvision pretrained ResNet-18 (IMAGENET1K_V1) as fp seed 100 (evaluated, not trained;
# it is also model.init and distill.teacher of every other run), then its official-val (test) evaluation of the best and
# last checkpoint.  The torch cache holds the weights (/scratch/sdmuhsin/cache/torch, fetched on the login node).

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/f7484c4
VENV=/scratch/sdmuhsin/qbench_venv
DATA=$SLURM_TMPDIR/imagenet
ROOT=/scratch/sdmuhsin/qbench_runs/final/r18_in1k_e30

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
mkdir -p $DATA
tar -b 8192 -xf /scratch/sdmuhsin/imagenet/ImageNet_val.tar -C $DATA
tar -b 8192 -xf /scratch/sdmuhsin/imagenet/ImageNet_train.tar -C $DATA

python -m qbench pretrained data.name=imagenet model.name=resnet18 method.name=fp run.out_root=$ROOT run.name=fp/s100 data.num_workers=11 train.seed=100 data.root=$DATA data.batch_size=128
python -m qbench eval $ROOT/imagenet/resnet18/fp/s100 --split test --ckpt best
python -m qbench eval $ROOT/imagenet/resnet18/fp/s100 --split test --ckpt last
