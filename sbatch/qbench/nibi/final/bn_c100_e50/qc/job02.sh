#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=03:00:00
#SBATCH --job-name=fin_bnc100_qc_j02
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / bn_c100_e50 / qc, job 2: seeds 106, 107, 108 (3 concurrent on the one GPU), 50 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run. Needs the cifar100 fp seed 100 checkpoint.
# Each train line is its source trial's line (wave2/trials.csv bnext_tiny/qc/t16) with only data.name, train.epochs, train.seed, run.out_root, run.name, model.init/distill.teacher (CIFAR-10 10-epoch fp checkpoint -> cifar100 50-epoch fp seed 100 checkpoint) changed; every value is hardcoded.
# Moved from rorqual (same job, seeds, commit ce0a231 and python lines; only the account, GPU type, time limit and the
# fp seed 100 checkpoint path changed; that checkpoint is rorqual's file copied byte-identical).

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/ce0a231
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

python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=qc/s106 data.num_workers=4 train.seed=106 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_inits/bn_c100_e50/fp_s100_best.pt distill.teacher=/scratch/sdmuhsin/qbench_inits/bn_c100_e50/fp_s100_best.pt optim.lr=0.001868 optim.weight_decay=0.04028 method.params.qlr=0.01926 method.params.qwd=0.1249 method.params.ste_scale=0.54 &
python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=qc/s107 data.num_workers=4 train.seed=107 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_inits/bn_c100_e50/fp_s100_best.pt distill.teacher=/scratch/sdmuhsin/qbench_inits/bn_c100_e50/fp_s100_best.pt optim.lr=0.001868 optim.weight_decay=0.04028 method.params.qlr=0.01926 method.params.qwd=0.1249 method.params.ste_scale=0.54 &
python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/bn_c100_e50 run.name=qc/s108 data.num_workers=4 train.seed=108 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_inits/bn_c100_e50/fp_s100_best.pt distill.teacher=/scratch/sdmuhsin/qbench_inits/bn_c100_e50/fp_s100_best.pt optim.lr=0.001868 optim.weight_decay=0.04028 method.params.qlr=0.01926 method.params.qwd=0.1249 method.params.ste_scale=0.54 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/qc/s106 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/qc/s106 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/qc/s107 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/qc/s107 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/qc/s108 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/bn_c100_e50/cifar100/bnext_tiny/qc/s108 --split test --ckpt last
