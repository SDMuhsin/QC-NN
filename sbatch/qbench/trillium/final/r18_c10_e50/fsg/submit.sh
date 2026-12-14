#!/bin/bash
# Submit the 10 fsg final jobs (seeds 100-109). The fp seed-100 checkpoint they need already exists, so no dependency.
cd "$(dirname "$0")" || exit 1
echo "fsg/job00.sh $(sbatch --parsable job00.sh)"
echo "fsg/job01.sh $(sbatch --parsable job01.sh)"
echo "fsg/job02.sh $(sbatch --parsable job02.sh)"
echo "fsg/job03.sh $(sbatch --parsable job03.sh)"
echo "fsg/job04.sh $(sbatch --parsable job04.sh)"
echo "fsg/job05.sh $(sbatch --parsable job05.sh)"
echo "fsg/job06.sh $(sbatch --parsable job06.sh)"
echo "fsg/job07.sh $(sbatch --parsable job07.sh)"
echo "fsg/job08.sh $(sbatch --parsable job08.sh)"
echo "fsg/job09.sh $(sbatch --parsable job09.sh)"
