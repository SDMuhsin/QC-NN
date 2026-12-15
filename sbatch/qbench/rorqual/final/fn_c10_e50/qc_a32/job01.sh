#!/bin/bash
#SBATCH --account=def-seokbum_gpu
#SBATCH --gpus-per-node=1
#SBATCH --cpus-per-task=12
#SBATCH --mem=64G
#SBATCH --time=00:30:00
#SBATCH --job-name=fin_fnc10_qc_a32_j01
#SBATCH --output=/scratch/sdmuhsin/logs/%x_%j.out

# final / fn_c10_e50 / qc_a32, job 1: seeds 103, 104, 105 (3 concurrent on the one GPU), 50 epochs on cifar10, then the official-test
# evaluation of the best and last checkpoint of each run. Needs fp/s100 checkpoint (fp/job00.sh).
# Each train line is its source trial's line (qc_a32/trials.csv fasternet_t0_bn/qc/t11) with only data.name, train.epochs, train.seed, run.out_root, run.name, model.init/distill.teacher (CIFAR-10 10-epoch fp checkpoint -> cifar10 50-epoch fp seed 100 checkpoint) changed; every value is hardcoded.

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

python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50 run.name=qc_a32/s103 data.num_workers=4 train.seed=103 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/fp/s100/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.1246 optim.weight_decay=0.0004003 method.params.qlr=0.01767 method.params.qwd=0.1419 method.params.ste_scale=0.7895 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50 run.name=qc_a32/s104 data.num_workers=4 train.seed=104 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/fp/s100/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.1246 optim.weight_decay=0.0004003 method.params.qlr=0.01767 method.params.qwd=0.1419 method.params.ste_scale=0.7895 &
python -m qbench train data.name=cifar10 model.name=fasternet_t0_bn method.name=qc train.epochs=50 run.out_root=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50 run.name=qc_a32/s105 data.num_workers=4 train.seed=105 data.root=/scratch/sdmuhsin/data data.num_workers=4 distill.enabled=true model.init=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/fp/s100/checkpoints/best.pt distill.teacher=/scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/fp/s100/checkpoints/best.pt method.params.stage1_fraction=1 optim.lr=0.1246 optim.weight_decay=0.0004003 method.params.qlr=0.01767 method.params.qwd=0.1419 method.params.ste_scale=0.7895 &
wait
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/qc_a32/s103 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/qc_a32/s103 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/qc_a32/s104 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/qc_a32/s104 --split test --ckpt last
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/qc_a32/s105 --split test --ckpt best
python -m qbench eval /scratch/sdmuhsin/qbench_runs/final/fn_c10_e50/cifar10/fasternet_t0_bn/qc_a32/s105 --split test --ckpt last
