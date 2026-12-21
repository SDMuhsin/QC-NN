#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=00:15:00
#SBATCH --job-name=smk_e400_qcfp6
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# smoke for final/r18_c100_e400/qc_fp6 (new config method.params.fp_blocks=[6]): no CIFAR-100 ResNet-18 fp checkpoint is needed
# from outside: a 2-epoch fp run (seed 100, the fp/job00 line with train.epochs=2) is trained first and serves as init and teacher
# of the qc_fp6 line (the final qc line with train.epochs=2, one epoch per stage, fp_blocks=[6], seed 100), then the same official-test
# evaluation of best and last. The eval JSON holds the method statistics: binary_inputs / nonbinary_input_frac prove which QC convs
# read non-binary inputs in stage 2.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/3f5750d
VENV=$SLURM_TMPDIR/qbench_venv   # node-local venv: the scratch filesystem reads library files far too slowly on compute nodes
ROOT=/scratch/sdmuhsin/qbench_runs/smoke/e400_qcfp6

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

python -m qbench train data.name=cifar100 model.name=resnet18 method.name=fp train.epochs=2 run.out_root=$ROOT run.name=fp/s100 data.num_workers=4 train.seed=100 data.root=/scratch/sdmuhsin/data distill.enabled=false optim.lr=0.03724 optim.weight_decay=0.001649
python -m qbench eval $ROOT/cifar100/resnet18/fp/s100 --split test --ckpt best
python -m qbench train data.name=cifar100 model.name=resnet18 method.name=qc train.epochs=2 run.out_root=$ROOT run.name=qc_fp6/s100 data.num_workers=4 train.seed=100 data.root=/scratch/sdmuhsin/data distill.enabled=true model.init=$ROOT/cifar100/resnet18/fp/s100/checkpoints/best.pt distill.teacher=$ROOT/cifar100/resnet18/fp/s100/checkpoints/best.pt 'method.params.fp_blocks=[6]' optim.lr=0.1523 optim.weight_decay=0.0008387 method.params.qlr=0.01931 method.params.qwd=0.05113 method.params.ste_scale=0.5948
python -m qbench eval $ROOT/cifar100/resnet18/qc_fp6/s100 --split test --ckpt best
python -m qbench eval $ROOT/cifar100/resnet18/qc_fp6/s100 --split test --ckpt last
