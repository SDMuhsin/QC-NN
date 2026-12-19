#!/bin/bash
# Submit the 6 bn_c10_e50 jobs moved from rorqual (all independent: the cifar10 fp seed 100 checkpoint is already in place).
D=/project/def-seokbum/sdmuhsin/qc-nn-sbatch/qbench/nibi/final/bn_c10_e50
echo "attq/job01.sh $(sbatch --parsable $D/attq/job01.sh)"
echo "attq/job02.sh $(sbatch --parsable $D/attq/job02.sh)"
echo "pttq/job01.sh $(sbatch --parsable $D/pttq/job01.sh)"
echo "ema_pttq/job01.sh $(sbatch --parsable $D/ema_pttq/job01.sh)"
echo "qc_a32/job03.sh $(sbatch --parsable $D/qc_a32/job03.sh)"
echo "esbnn/job02.sh $(sbatch --parsable $D/esbnn/job02.sh)"
