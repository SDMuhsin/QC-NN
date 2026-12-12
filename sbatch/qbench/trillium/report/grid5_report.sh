#!/bin/bash
# Submit ONLY after every run of qbench/configs/grid/trillium_mnist5.yaml (27 MNIST cells) has finished: `qbench grid`
# launches any unfinished run (here, inside this capped GPU job, deliberately not on the login node).  With all runs
# finished it starts nothing and only writes the scheduler state; `qbench report` then writes the summary CSV / MD
# into the spec's out_root (scratch).
#SBATCH --account=def-seokbum
#SBATCH --partition=debug
#SBATCH --gpus-per-node=1
#SBATCH --time=00:15:00
#SBATCH --job-name=qb_g5_report
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/38ea585
VENV=/scratch/sdmuhsin/qbench_venv
SPEC=qbench/configs/grid/trillium_mnist5.yaml
OUT_ROOT=/scratch/sdmuhsin/qbench_runs/grid5   # = out_root of the spec
NAME=trillium_mnist5                           # = name of the spec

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

python -m qbench grid $SPEC
python -m qbench report $SPEC
cat $OUT_ROOT/grid_${NAME}_summary.csv
