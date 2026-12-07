"""Command-line process behaviour."""
from __future__ import annotations

import os
import signal
import subprocess
import sys
import textwrap
import time
from pathlib import Path

# A process that installs the CLI's SIGTERM handling, starts DataLoader workers whose results are never consumed, prints
# the worker pids and waits.  The batches are numpy arrays (as ``collate_uint8`` makes), pickled through the result
# pipe (tensors would go through shared memory), 1 MB each: more than a pipe holds.
CHILD = textwrap.dedent("""
    import time
    import numpy as np
    from torch.utils.data import DataLoader, Dataset
    from qbench.cli import _exit_on_sigterm

    class Big(Dataset):
        def __len__(self):
            return 1000
        def __getitem__(self, i):
            return np.zeros((256, 1024), np.uint8)

    _exit_on_sigterm()
    it = iter(DataLoader(Big(), batch_size=4, num_workers=2, prefetch_factor=4,
                         collate_fn=np.stack))
    next(it)
    print(" ".join(str(w.pid) for w in it._workers), flush=True)
    while True:
        time.sleep(0.1)
""")


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    stat = Path(f"/proc/{pid}/stat")
    return not (stat.exists() and stat.read_text().split(") ")[1].startswith("Z"))  # a zombie has exited


def test_sigterm_exits_with_the_dataloader_workers() -> None:
    root = Path(__file__).resolve().parents[2]
    proc = subprocess.Popen([sys.executable, "-c", CHILD], cwd=root, stdout=subprocess.PIPE, text=True)
    workers = [int(p) for p in proc.stdout.readline().split()]
    assert len(workers) == 2
    time.sleep(1.0)  # let the workers fill their result pipes
    proc.send_signal(signal.SIGTERM)
    code = proc.wait(timeout=30)
    deadline = time.time() + 15
    while any(_alive(pid) for pid in workers) and time.time() < deadline:
        time.sleep(0.2)
    left = [pid for pid in workers if _alive(pid)]
    for pid in left:  # clean up before failing
        os.kill(pid, signal.SIGKILL)
    assert not left, f"DataLoader workers {left} outlived the SIGTERM'd process"
    assert code == 128 + signal.SIGTERM  # exited through SystemExit, not killed by the signal
