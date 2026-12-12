#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=qb_kmatch_cifar100_s4
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# k-matched run, seed 4: cifar100 / bnext_tiny / ema_pttq_local_layer_once with method.params.k=0.7.
# Same line as sbatch/qbench/trillium/cifar_ema10_kcal/cifar100/k07.sh except train.seed and model.init (fp_s4 of cifar_ema10);
# the teacher stays fp_s0; same out_root, so the run dir sits next to the seed-0 calibration run.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/d6bb9d3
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
nvidia-smi -L
python -c "import torch; print(torch.__version__, torch.cuda.is_available())"

python -m qbench train data.name=cifar100 model.name=bnext_tiny method.name=ema_pttq_local_layer_once method.params.k=0.7 train.epochs=10 train.seed=4 run.out_root=/scratch/sdmuhsin/qbench_runs/cifar_ema10_k07 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/cifar_ema10/cifar100/bnext_tiny/fp_s4/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/cifar_ema10/cifar100/bnext_tiny/fp_s0/checkpoints/best.pt data.root=/scratch/sdmuhsin/data data.num_workers=4
