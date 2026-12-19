#!/bin/bash
# submit the six ttq reeval jobs (run on the trillium login node from this directory)
sbatch r18_c10_e50.sh
sbatch r18_c100_e50.sh
sbatch r18_mnist_e50.sh
sbatch fn_c100_e50.sh
sbatch fn_mnist_e50.sh
sbatch bn_mnist_e50.sh
