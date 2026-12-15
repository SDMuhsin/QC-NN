#!/bin/bash
# nibi / main: the two concurrent jobs of the main run (A + B + D, and C). Run from the snapshot root on nibi.
sbatch sbatch/llmbench/nibi/main/arms_abd.sh
sbatch sbatch/llmbench/nibi/main/arm_c.sh
