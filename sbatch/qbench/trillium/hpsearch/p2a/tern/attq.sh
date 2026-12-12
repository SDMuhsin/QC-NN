#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --job-name=hp2a_tern_attq
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# hpsearch p2a, part tern: CIFAR-10 / resnet18 / attq, (t_min, t_max) in {(-1, 0.5) default, (-1.5, 1.0), (-2.0, 1.5)}, 10
# epochs, seed 0, KD on, init / teacher = fp best.pt of p2a/fp.  The three trials run concurrently on the one GPU.
# Sign convention (third_party/attq/rules.py): weight w is zero for mean + t_min*std <= w <= mean + t_max*std, so a
# larger band (t_max - t_min = 1.5 / 2.5 / 3.5 std) is sparser.

SNAP=/project/def-seokbum/sdmuhsin/qc-nn/f28773b
VENV=/scratch/sdmuhsin/qbench_venv
FP=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/fp/cifar10/resnet18/fp_s0/checkpoints/best.pt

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
nproc
nvidia-smi -L
python -c "import torch; print(torch.__version__, torch.cuda.is_available())"

python -m qbench train data.name=cifar10 model.name=resnet18 method.name=attq method.params.t_min=-1.0 method.params.t_max=0.5 run.name=attq_tmin-1.0_tmax0.5 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/tern data.root=/scratch/sdmuhsin/data data.num_workers=4 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=attq method.params.t_min=-1.5 method.params.t_max=1.0 run.name=attq_tmin-1.5_tmax1.0 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/tern data.root=/scratch/sdmuhsin/data data.num_workers=4 &
python -m qbench train data.name=cifar10 model.name=resnet18 method.name=attq method.params.t_min=-2.0 method.params.t_max=1.5 run.name=attq_tmin-2.0_tmax1.5 train.epochs=10 train.seed=0 distill.enabled=true model.init=$FP distill.teacher=$FP run.out_root=/scratch/sdmuhsin/qbench_runs/hpsearch_p2a/tern data.root=/scratch/sdmuhsin/data data.num_workers=4 &
wait
