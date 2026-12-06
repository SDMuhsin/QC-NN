"""Scheduling of the grid's jobs over the GPUs.

* A job needs ``slots`` of one GPU (capacity ``GridSpec.gpu_slots``) and ``workers`` of the global dataloader worker
  budget, both set by its cost class; it is placed on the GPU with the most free slots.
* A job starts only when its FP run (teacher / init) has finished; jobs are taken in :func:`expand` order, the first
  one that fits first (a later, smaller job may overtake a blocked one).
* Finished runs are skipped, interrupted runs continue from ``checkpoints/last.pt``, runs that stopped before their
  first checkpoint start over.  A failed run blocks its dependants; running the grid again retries failed runs.
* Job states are written to ``GridSpec.state_path`` after every change.
"""
from __future__ import annotations

import json
import os
import shutil
import signal
import subprocess
import sys
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

from ..config import REPO_ROOT
from ..results.rundir import RunDir
from .jobs import Job
from .spec import GridSpec

PENDING, RUNNING, DONE, FAILED, BLOCKED = "pending", "running", "done", "failed", "blocked"

Command = Callable[[Job, bool], list[str]]


def train_command(job: Job, resume: bool) -> list[str]:
    """``python -m qbench train`` for a fresh run, or ``--resume <run dir>``."""
    base = [sys.executable, "-m", "qbench", "train"]
    return [*base, "--resume", str(job.run_dir)] if resume else [*base, *job.overrides]


class Budget:
    """Free slots per GPU and free dataloader workers."""

    def __init__(self, spec: GridSpec) -> None:
        self.spec = spec
        self.slots = {g: spec.gpu_slots for g in spec.gpus}
        self.workers = spec.worker_budget

    def place(self, job: Job) -> int | None:
        """The GPU with the most free slots that fits ``job`` (None when it does not fit now)."""
        cost = self.spec.cost_classes[job.cost]
        gpu = max(self.slots, key=lambda g: self.slots[g])
        return gpu if self.slots[gpu] >= cost.slots and self.workers >= cost.workers else None

    def take(self, job: Job, gpu: int) -> None:
        """Reserve ``job``'s share on ``gpu``."""
        cost = self.spec.cost_classes[job.cost]
        self.slots[gpu] -= cost.slots
        self.workers -= cost.workers

    def release(self, job: Job, gpu: int) -> None:
        """Return ``job``'s share."""
        cost = self.spec.cost_classes[job.cost]
        self.slots[gpu] += cost.slots
        self.workers += cost.workers


class Scheduler:
    """Runs the jobs of a grid until every job is done, failed or blocked."""

    def __init__(self, spec: GridSpec, jobs: list[Job], command: Command = train_command, poll_s: float = 5.0) -> None:
        self.spec, self.jobs, self.command, self.poll_s = spec, jobs, command, poll_s
        self.budget = Budget(spec)
        self.status: dict[str, str] = {}
        self.info: dict[str, dict[str, Any]] = {}
        self.procs: dict[str, tuple[subprocess.Popen[bytes], int]] = {}
        self.stop = False

    # ------------------------------------------------------------------------------------------- state
    def _finished(self, job: Job) -> bool:
        return RunDir(job.run_dir).is_finished(self.spec.epochs)

    def _save(self) -> None:
        self.spec.root.mkdir(parents=True, exist_ok=True)
        tmp = self.spec.state_path.with_suffix(".tmp")
        tmp.write_text(json.dumps({j.key: {"status": self.status[j.key], **self.info.get(j.key, {})}
                                   for j in self.jobs}, indent=1))
        tmp.replace(self.spec.state_path)

    def _set(self, job: Job, status: str, **info: Any) -> None:
        self.status[job.key] = status
        self.info.setdefault(job.key, {}).update(info)
        self._save()

    # ------------------------------------------------------------------------------------------- launching
    def _start(self, job: Job, gpu: int) -> None:
        run = RunDir(job.run_dir)
        resume = (run.checkpoints / "last.pt").exists()
        if job.run_dir.exists() and not resume:
            shutil.rmtree(job.run_dir)  # stopped before its first checkpoint: start over
        job.log_path.parent.mkdir(parents=True, exist_ok=True)
        cmd = self.command(job, resume)
        env = {**os.environ, "CUDA_VISIBLE_DEVICES": str(gpu), "OMP_NUM_THREADS": "1", "MKL_NUM_THREADS": "1"}
        with open(job.log_path, "ab") as log:
            log.write(f"\n=== {time.strftime('%F %T')} gpu {gpu} {'resume' if resume else 'start'}: "
                      f"{' '.join(cmd)}\n".encode())
            log.flush()
            proc = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT, cwd=REPO_ROOT, env=env)
        self.budget.take(job, gpu)
        self.procs[job.key] = (proc, gpu)
        self._set(job, RUNNING, pid=proc.pid, gpu=gpu, resumed=resume, started=time.time())
        print(f"{time.strftime('%T')} start {job.key} gpu {gpu} pid {proc.pid} ({'resume' if resume else 'new'})",
              flush=True)

    def _reap(self) -> None:
        for job in self.jobs:
            entry = self.procs.get(job.key)
            if entry is None or entry[0].poll() is None:
                continue
            proc, gpu = self.procs.pop(job.key)
            self.budget.release(job, gpu)
            ok = proc.returncode == 0 and self._finished(job)
            self._set(job, DONE if ok else FAILED, returncode=proc.returncode, ended=time.time())
            print(f"{time.strftime('%T')} {'done' if ok else 'FAILED'} {job.key} (exit {proc.returncode})", flush=True)

    def _ready(self, job: Job) -> bool:
        return not job.needs or self.status[job.needs] == DONE

    def _block(self) -> None:
        for job in self.jobs:
            if self.status[job.key] == PENDING and job.needs and self.status[job.needs] in (FAILED, BLOCKED):
                self._set(job, BLOCKED)

    def _launch_ready(self) -> None:
        for job in self.jobs:
            if self.stop or self.status[job.key] != PENDING or not self._ready(job):
                continue
            gpu = self.budget.place(job)
            if gpu is not None:
                self._start(job, gpu)

    # ------------------------------------------------------------------------------------------- main loop
    def run(self) -> dict[str, str]:
        """Run until nothing is pending or running (or :meth:`terminate` was requested); returns job -> status."""
        for job in self.jobs:
            self.status[job.key] = DONE if self._finished(job) else PENDING
        self._save()
        while True:
            self._reap()
            self._block()
            self._launch_ready()
            waiting = any(self.status[j.key] == PENDING and self._ready(j) for j in self.jobs)
            if not self.procs and (self.stop or not waiting):
                break
            time.sleep(self.poll_s)
        return dict(self.status)

    def terminate(self) -> None:
        """Stop launching, send SIGTERM to the running jobs (they resume on the next run)."""
        self.stop = True
        for proc, _ in self.procs.values():
            proc.send_signal(signal.SIGTERM)


def check_not_running(pid_path: Path) -> None:
    """Refuse to start a second scheduler for the same grid."""
    if pid_path.exists():
        try:
            os.kill(int(pid_path.read_text()), 0)
        except (OSError, ValueError):
            return
        raise SystemExit(f"grid already running (pid {pid_path.read_text().strip()}, {pid_path})")
