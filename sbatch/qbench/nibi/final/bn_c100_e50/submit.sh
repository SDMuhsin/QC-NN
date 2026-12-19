#!/bin/bash
# Submit the 8 bn_c100_e50 jobs moved from rorqual (all independent: the fp seed 100 checkpoint is already in place).
D=/project/def-seokbum/sdmuhsin/qc-nn-sbatch/qbench/nibi/final/bn_c100_e50
echo "cyclebnn/job03.sh $(sbatch --parsable $D/cyclebnn/job03.sh)"
echo "cyclebnn/job04.sh $(sbatch --parsable $D/cyclebnn/job04.sh)"
echo "esbnn/job00.sh $(sbatch --parsable $D/esbnn/job00.sh)"
echo "esbnn/job01.sh $(sbatch --parsable $D/esbnn/job01.sh)"
echo "esbnn/job02.sh $(sbatch --parsable $D/esbnn/job02.sh)"
echo "fp/job01.sh $(sbatch --parsable $D/fp/job01.sh)"
echo "qc/job02.sh $(sbatch --parsable $D/qc/job02.sh)"
echo "ttq/job00.sh $(sbatch --parsable $D/ttq/job00.sh)"
