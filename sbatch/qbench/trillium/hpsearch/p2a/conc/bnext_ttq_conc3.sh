#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp2a_conc_bnext_ttq3
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# hpsearch p2a, part conc: CIFAR-10 / bnext_tiny / ttq, method.params.t in {0.05, 0.15, 0.3}, 10 epochs, seed 0, KD on,
# init / teacher = fp best.pt of p2a/fp.  Three trials concurrently on the one GPU (second-model ttq calibration point +
# concurrency measurement; compare with bnext_ttq_alone.sh).  Prints the wall time, nproc and the GPU memory per process.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/f28773b
VENV=/scratch/sdmuhsin/qbench_venv
FP=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/fp/cifar10/bnext_tiny/fp_s0/checkpoints/best.pt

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
echo NPROC $(nproc)
nvidia-smi -L
python -c "import torch; print(torch.__version__, torch.cuda.is_available())"

echo WALL_START $(date +%s)
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=ttq method.params.t=0.05 run.name=ttq_t0.05 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/conc/conc3 data.root=/scratch/sdmuhsin/data data.num_workers=4 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=ttq method.params.t=0.15 run.name=ttq_t0.15 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/conc/conc3 data.root=/scratch/sdmuhsin/data data.num_workers=4 &
python -m qbench train data.name=cifar10 model.name=bnext_tiny method.name=ttq method.params.t=0.3 run.name=ttq_t0.3 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/conc/conc3 data.root=/scratch/sdmuhsin/data data.num_workers=4 &
sleep 60
echo GPU_PROCS
nvidia-smi --query-compute-apps=pid,used_memory --format=csv
wait
echo WALL_END $(date +%s)
