#!/bin/bash
# Submit the whole r18_in1k_scratch_e90 batch (6 independent jobs; the teacher checkpoint of r18_in1k_e30/fp/s100 must exist).
D=/project/def-seokbum/sdmuhsin/qc-nn-sbatch/qbench/nibi/final/r18_in1k_scratch_e90
echo "qc/job00.sh $(sbatch --parsable $D/qc/job00.sh)"
echo "qc/job01.sh $(sbatch --parsable $D/qc/job01.sh)"
echo "qc/job02.sh $(sbatch --parsable $D/qc/job02.sh)"
echo "qc_a32/job00.sh $(sbatch --parsable $D/qc_a32/job00.sh)"
echo "qc_a32/job01.sh $(sbatch --parsable $D/qc_a32/job01.sh)"
echo "qc_a32/job02.sh $(sbatch --parsable $D/qc_a32/job02.sh)"
