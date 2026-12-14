#!/bin/bash
# Submit the D2 diagnostic batch (15 jobs, independent; the fp/s100 checkpoint of final/r18_c10_e50 already exists).
cd "$(dirname "$0")" || exit 1
echo "A0/job00.sh $(sbatch --parsable A0/job00.sh)"
echo "A1/job00.sh $(sbatch --parsable A1/job00.sh)"
echo "A2/job00.sh $(sbatch --parsable A2/job00.sh)"
echo "A3/job00.sh $(sbatch --parsable A3/job00.sh)"
echo "A4/job00.sh $(sbatch --parsable A4/job00.sh)"
echo "A5/job00.sh $(sbatch --parsable A5/job00.sh)"
echo "A6/job00.sh $(sbatch --parsable A6/job00.sh)"
echo "A7/job00.sh $(sbatch --parsable A7/job00.sh)"
echo "B0/job00.sh $(sbatch --parsable B0/job00.sh)"
echo "B1/job00.sh $(sbatch --parsable B1/job00.sh)"
echo "B2/job00.sh $(sbatch --parsable B2/job00.sh)"
echo "B3/job00.sh $(sbatch --parsable B3/job00.sh)"
echo "B4/job00.sh $(sbatch --parsable B4/job00.sh)"
echo "B5/job00.sh $(sbatch --parsable B5/job00.sh)"
echo "B6/job00.sh $(sbatch --parsable B6/job00.sh)"
