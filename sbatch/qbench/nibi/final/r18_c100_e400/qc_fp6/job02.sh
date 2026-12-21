#!/bin/bash
#SBATCH --account=rrg-seokbum_gpu
#SBATCH --gpus-per-node=h100:1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=06:10:00
#SBATCH --job-name=fin_r18c100e400_qc_fp6_j02
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / r18_c100_e400 / qc_fp6, job 2: seeds 106, 107, 108 (3 concurrent on the one GPU), 400 epochs on cifar100, then the official-test
# evaluation of the best and last checkpoint of each run. Needs fp/s100 checkpoint (fp/job00.sh).
# Each train line is its source trial's line (wave2/trials.csv resnet18/qc/t08) with only data.name, train.epochs, train.seed, run.out_root, run.name, model.init/distill.teacher (CIFAR-10 10-epoch fp checkpoint -> cifar100 400-epoch fp seed 100 checkpoint) changed; every value is hardcoded.
# qc_fp6 = qc with method.params.fp_blocks=[6]: the first stage-4 block keeps full-precision inputs (accelerator config).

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

python -m qbench train data.name=cifar100 model.name=resnet18 method.name=qc train.epochs=400 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400 run.name=qc_fp6/s106 data.num_workers=4 train.seed=106 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt 'method.params.fp_blocks=[6]' optim.lr=0.1523 optim.weight_decay=0.0008387 method.params.qlr=0.01931 method.params.qwd=0.05113 method.params.ste_scale=0.5948 &
python -m qbench train data.name=cifar100 model.name=resnet18 method.name=qc train.epochs=400 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400 run.name=qc_fp6/s107 data.num_workers=4 train.seed=107 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt 'method.params.fp_blocks=[6]' optim.lr=0.1523 optim.weight_decay=0.0008387 method.params.qlr=0.01931 method.params.qwd=0.05113 method.params.ste_scale=0.5948 &
python -m qbench train data.name=cifar100 model.name=resnet18 method.name=qc train.epochs=400 run.out_root=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400 run.name=qc_fp6/s108 data.num_workers=4 train.seed=108 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/fp/s100/checkpoints/best.pt 'method.params.fp_blocks=[6]' optim.lr=0.1523 optim.weight_decay=0.0008387 method.params.qlr=0.01931 method.params.qwd=0.05113 method.params.ste_scale=0.5948 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/qc_fp6/s106 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/qc_fp6/s106 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/qc_fp6/s107 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/qc_fp6/s107 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/qc_fp6/s108 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/r18_c100_e400/cifar100/resnet18/qc_fp6/s108 --split test --ckpt last
