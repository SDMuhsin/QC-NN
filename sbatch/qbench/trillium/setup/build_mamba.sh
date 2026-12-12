#!/bin/bash
#SBATCH --account=def-seokbum
#SBATCH --job-name=build_mamba
#SBATCH --nodes=1
#SBATCH --gpus-per-node=1
#SBATCH --time=00:30:00
#SBATCH --output=/scratch/sdmuhsin/logs/build_mamba_%j.out

# Settings
VENV=/scratch/sdmuhsin/qbench_venv
SRC=/scratch/sdmuhsin/src/mamba
export MAMBA_FORCE_BUILD=TRUE
export MAMBA_SKIP_CUDA_BUILD=FALSE
export TORCH_CUDA_ARCH_LIST=9.0
export MAX_JOBS=16

module load python/3.12.4 gcc/12.3 cuda/12.6
source $VENV/bin/activate

pip install --no-index --no-build-isolation --no-deps $SRC

python -c "
import torch, transformers
print('torch', torch.__version__, 'transformers', transformers.__version__)
from mamba_ssm import Mamba
m = Mamba(d_model=16).cuda()
y = m(torch.randn(2, 8, 16, device='cuda'))
print(tuple(y.shape))
print('MAMBA_OK')
"
