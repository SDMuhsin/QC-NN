#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=01:30:00
#SBATCH --job-name=qb_g5_mnist_bnext_tiny_fsg
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# Run of qbench/configs/grid/trillium_mnist5.yaml: mnist / bnext_tiny / fsg.  The python line is that spec's expansion
# (python -m qbench grid <spec> --dry-run lists the jobs; the overrides are those of qbench/grid/jobs.py), including
# data.num_workers=2 (cost class light).  Needs the fp run of the same model (teacher and init) to be finished.
# Time cap 1.5 h: fsg is the slowest method (local 2341 s/epoch for this model; the H100 ran it ~4.6x faster).

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/38ea585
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

python -m qbench train data.name=mnist model.name=bnext_tiny method.name=fsg train.epochs=5 train.seed=0 run.out_root=/scratch/sdmuhsin/qbench_runs/grid5 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/grid5/mnist/bnext_tiny/fp_s0/checkpoints/best.pt data.root=/scratch/sdmuhsin/data method.params.length=1 method.params.meta_amp=true data.num_workers=2
