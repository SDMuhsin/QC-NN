#!/usr/bin/env bash
# Block (silently) until an Alliance Slurm job leaves the queue, or ~3 min pass (sub-agent harness backgrounds
# foreground calls after 180 s).
# Usage: scripts/alliance_wait.sh <host> <jobid>
# Prints ONE line: "<STATE> <elapsed>" when done (COMPLETED/FAILED/TIMEOUT/...), or "WAITING <state>" on timeout.
# Exit 0 = job finished (any terminal state), 3 = still running (re-issue), 2 = ssh socket down (stop, ask user).
set -u
H="$1"; J="$2"
ssh -O check "$H" 2>/dev/null || { echo "SOCKET_DOWN $H"; exit 2; }
ssh "$H" "timeout 165 bash -c 'while squeue -h -j $J 2>/dev/null | grep -q .; do sleep 40; done'; \
  if squeue -h -j $J 2>/dev/null | grep -q .; then echo WAITING \$(squeue -h -j $J -o %T); exit 3; fi; \
  sacct -X -n -P -j $J -o State,Elapsed | head -1 | tr '|' ' '"
