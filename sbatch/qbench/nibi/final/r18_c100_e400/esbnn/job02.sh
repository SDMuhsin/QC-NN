#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=08:05:00
#SBATCH --job-name=fin_r18c100e400_esbnn_j02
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / r18_c100_e400 / esbnn, job 2: seeds 106, 107, 108 (3 concurrent on the one GPU), 400 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run. Needs fp/s100 checkpoint (fp/job00.sh).
# Each train line is its source trial's line (wave2_scratch/trials.csv resnet18/esbnn/t16) with only data.name, train.epochs, train.seed, run.out_root, run.name, distill.teacher (CIFAR-10 10-epoch fp checkpoint -> cifar100 400-epoch fp seed 100 checkpoint) changed; every value is hardcoded.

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

python -m qbench train data.name=cifar100 model.name=resnet18 method.name=esbnn train.epochs=400 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400 run.name=esbnn/s106 data.num_workers=4 train.seed=106 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt optim.lr=0.001958 method.params.weight_decay_other=0.001045 method.params.temperature_decay=0.8811 &
python -m qbench train data.name=cifar100 model.name=resnet18 method.name=esbnn train.epochs=400 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400 run.name=esbnn/s107 data.num_workers=4 train.seed=107 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt optim.lr=0.001958 method.params.weight_decay_other=0.001045 method.params.temperature_decay=0.8811 &
python -m qbench train data.name=cifar100 model.name=resnet18 method.name=esbnn train.epochs=400 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400 run.name=esbnn/s108 data.num_workers=4 train.seed=108 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt optim.lr=0.001958 method.params.weight_decay_other=0.001045 method.params.temperature_decay=0.8811 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/esbnn/s106 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/esbnn/s106 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/esbnn/s107 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/esbnn/s107 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/esbnn/s108 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/esbnn/s108 --split test --ckpt last
