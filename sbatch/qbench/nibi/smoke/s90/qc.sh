#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=00:30:00
#SBATCH --job-name=smk_s90
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# smoke for r18_in1k_scratch_e90/qc: the same train line from scratch, but 3 train images per class and 2 epochs (qc's two
# stages), then the same official-val evaluation of best and last.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/f7484c4
VENV=/scratch/sdmuhsin/qbench_venv
DATA=$SLURM_TMPDIR/imagenet
ROOT=/scratch/sdmuhsin/smoke/s90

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

python -m qbench train data.name=imagenet model.name=resnet18 method.name=qc train.epochs=2 data.train_per_class=3 run.out_root=/scratch/sdmuhsin/smoke/s90 run.name=qc/s100 data.num_workers=11 train.seed=100 data.root=$DATA data.batch_size=128 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_in1k_e30/imagenet/resnet18/fp/s100/checkpoints/best.pt optim.lr=0.1523 optim.weight_decay=0.0008387 method.params.qlr=0.01931 method.params.qwd=0.05113 method.params.ste_scale=0.5948
python -m qbench eval $ROOT/imagenet/resnet18/qc/s100 --split test --ckpt best
python -m qbench eval $ROOT/imagenet/resnet18/qc/s100 --split test --ckpt last
