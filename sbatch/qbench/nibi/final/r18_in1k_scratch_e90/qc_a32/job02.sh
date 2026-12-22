#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=24:00:00
#SBATCH --job-name=fin_r18in1ks90_qc_a32_j02
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / r18_in1k_scratch_e90 / qc_a32 (qc with stage1_fraction=1), seed 102: 90 epochs on imagenet FROM SCRATCH (no
# model.init: qbench's default torchvision resnet18 initialisation), then the official-val (test) evaluation of the best
# and last checkpoint.
# The train line is r18_in1k_e30/qc_a32/job02.sh's line with only model.init removed, train.epochs=90 and run.out_root changed.
# distill.teacher stays the pretrained fp/s100 checkpoint of r18_in1k_e30 (must exist; no fp run is trained here).

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/f7484c4
VENV=/scratch/sdmuhsin/qbench_venv
DATA=$SLURM_TMPDIR/imagenet
ROOT=/scratch/sdmuhsin/qbench_runs/final/r18_in1k_scratch_e90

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

python -m qbench train data.name=imagenet model.name=resnet18 method.name=qc train.epochs=90 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_in1k_scratch_e90 run.name=qc_a32/s102 data.num_workers=11 train.seed=102 data.root=$DATA data.batch_size=128 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_in1k_e30/imagenet/resnet18/fp/s100/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.03254 optim.weight_decay=0.001138 method.params.qlr=0.01331 method.params.qwd=0.1867 method.params.ste_scale=0.5785
python -m qbench eval $ROOT/imagenet/resnet18/qc_a32/s102 --split test --ckpt best
python -m qbench eval $ROOT/imagenet/resnet18/qc_a32/s102 --split test --ckpt last
