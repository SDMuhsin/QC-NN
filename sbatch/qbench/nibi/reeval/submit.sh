#!/bin/bash
# Submit the three ttq reeval jobs on nibi (all independent).
D=/project/def-seokbum/sdmuhsin/qc-nn-sbatch/qbench/nibi/reeval
echo "bn_c10_e50 $(sbatch --parsable $D/bn_c10_e50.sh)"
echo "fn_c10_e50 $(sbatch --parsable $D/fn_c10_e50.sh)"
echo "bn_c100_e50 $(sbatch --parsable $D/bn_c100_e50.sh)"
