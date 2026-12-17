"""Seeds: method_run's --seed (recorded, deterministic first batch / first step), the run queue's seed layout and shared
fp init, the re-evaluation of finished runs (refuses uncommitted code, keeps superseded copies), the code version."""
import json
import subprocess
from pathlib import Path

import numpy as np
import pytest
import torch

from srbench import method_run, provenance, reeval, runqueue
from srbench.data import TEST_SETS, Prefetcher
from srbench.methods import ARMS, FROM_FP
from srbench.model import PlainUSR


def _tiny_sets(names=("Set5",)):
    rng = np.random.default_rng(0)
    item = ("a", rng.integers(0, 256, (8, 8, 3), dtype=np.uint8), rng.integers(0, 256, (32, 32, 3), dtype=np.uint8))
    return {n: [item] for n in names}


def _train(tmp_path, seed, monkeypatch, capsys):
    monkeypatch.setattr(method_run, "load_sets", lambda: _tiny_sets())
    summary = method_run.run("fp", tmp_path / f"s{seed}", 4, None, "cpu", chunk=2, batch=2, seed=seed, warmup=1,
                             eval_every=100, log_every=1, train_images=4, final_sets=("Set5",))
    first = next(l for l in capsys.readouterr().out.splitlines() if l.startswith("it 1 "))
    return summary, first.split()[3]                               # the loss of the first step


def test_seed_is_recorded_and_fixes_the_first_step(tmp_path, monkeypatch, capsys):
    a, loss_a = _train(tmp_path / "a", 2, monkeypatch, capsys)
    b, loss_b = _train(tmp_path / "b", 2, monkeypatch, capsys)
    c, loss_c = _train(tmp_path / "c", 3, monkeypatch, capsys)
    assert (a["seed"], c["seed"]) == (2, 3)
    assert json.loads((tmp_path / "a" / "s2" / "summary.json").read_text())["seed"] == 2
    assert loss_a == loss_b and loss_a != loss_c


def test_prefetcher_first_batch_depends_on_seed_only():
    rng = np.random.default_rng(1)
    hr = [rng.integers(0, 256, (256, 256, 3), dtype=np.uint8) for _ in range(3)]
    lr = [h[::4, ::4] for h in hr]
    first = lambda seed: Prefetcher(hr, lr, 4, 16, seed, torch.device("cpu")).next()
    (x1, y1), (x2, y2), (x3, _) = first(5), first(5), first(6)
    assert torch.equal(x1, x2) and torch.equal(y1, y2) and not torch.equal(x1, x3)


def test_queue_layout_seeds_and_shared_fp_init(tmp_path):
    main, seeds = tmp_path / "main", tmp_path / "seeds"
    (main / "fp").mkdir(parents=True)
    (main / "fp" / "final.pt").write_bytes(b"")
    jobs = runqueue.build_jobs(main, seeds, list(runqueue.SEED_ORDER), [2, 3], smoke=False)
    assert len(jobs) == 18 and [j.name for j in jobs[:2]] == ["s2/cyclebnn", "s3/cyclebnn"]
    for j in jobs:
        arm, seed = j.cmd[j.cmd.index("--method") + 1], j.cmd[j.cmd.index("--seed") + 1]
        assert j.out == seeds / f"s{seed}" / arm and j.after is None
        assert j.cmd[j.cmd.index("--iters") + 1] == str(runqueue.ITERS[arm])
        assert ("--init" in j.cmd) == (arm in FROM_FP)
        if arm in FROM_FP:
            assert j.cmd[j.cmd.index("--init") + 1] == str(main / "fp" / "final.pt")


def test_queue_seed_1_keeps_the_main_layout_and_waits_for_fp(tmp_path):
    jobs = runqueue.build_jobs(tmp_path / "main", tmp_path / "seeds", list(runqueue.ORDER), [1], smoke=False)
    assert [j.out for j in jobs] == [tmp_path / "main" / a for a in runqueue.ORDER]
    assert jobs[0].after is None and all(j.after == tmp_path / "main" / "fp" / "final.pt" for j in jobs if j.name in FROM_FP)
    with pytest.raises(FileNotFoundError):                      # nothing trains the fp init
        runqueue.build_jobs(tmp_path / "main", tmp_path / "seeds", ["ttq"], [2], smoke=False)


def test_every_arm_is_in_the_seed_order():
    assert sorted(runqueue.SEED_ORDER) == sorted(ARMS)


def _fake_run(root):
    d = root / "run"
    d.mkdir(parents=True)
    torch.save(PlainUSR().state_dict(), d / "final.pt")
    old = {"psnr_y": 1.0, "ssim_y": 0.1}
    (d / "summary.json").write_text(json.dumps({"method": "fp", "seed": 1, "results": {"Set5": old}}))
    (d / "results.csv").write_text("set,psnr_y,ssim_y\nSet5,1.0000,0.10000\n")
    return d


def _patch_reeval(monkeypatch, dirty):
    monkeypatch.setattr(reeval, "load_sets", lambda: _tiny_sets(TEST_SETS))
    monkeypatch.setattr(reeval, "code_version", lambda: {"commit": "abc", "dirty": dirty,
                                                         "dirty_files": ["srbench/x.py"] if dirty else []})


def test_reeval_refuses_a_dirty_tree_and_touches_nothing(tmp_path, monkeypatch):
    d = _fake_run(tmp_path)
    _patch_reeval(monkeypatch, dirty=True)
    before = {p.name: p.read_bytes() for p in d.iterdir()}
    with pytest.raises(RuntimeError, match="uncommitted"):
        reeval.reeval(d, "cpu")
    assert {p.name: p.read_bytes() for p in d.iterdir()} == before


def test_reeval_keeps_superseded_copies_and_records_the_commit(tmp_path, monkeypatch):
    d = _fake_run(tmp_path)
    _patch_reeval(monkeypatch, dirty=False)
    old_summary, old_csv = (d / "summary.json").read_bytes(), (d / "results.csv").read_bytes()
    out = reeval.reeval(d, "cpu")
    assert (d / "summary_superseded.json").read_bytes() == old_summary and (d / "results_superseded.csv").read_bytes() == old_csv
    new = json.loads((d / "summary.json").read_text())
    assert new["reeval"]["commit"] == "abc" and not new["reeval"]["dirty"] and new["results"] == out["results"]
    assert new["results"]["Set5"]["psnr_y"] != 1.0 and new["seed"] == 1 and new["method"] == "fp"
    assert (d / "results.csv").read_bytes() != old_csv and "Set5" in (d / "results.csv").read_text()
    with pytest.raises(FileExistsError):                        # a second re-evaluation never overwrites the first copies
        reeval.reeval(d, "cpu")
    assert (d / "summary_superseded.json").read_bytes() == old_summary


def test_code_version_flags_uncommitted_changes_in_the_benchmark_dirs_only(tmp_path, monkeypatch):
    git = lambda *a: subprocess.run(["git", "-c", "user.email=t@t", "-c", "user.name=t", *a], cwd=tmp_path, check=True,
                                    capture_output=True)
    git("init", "-q")
    for d in ("qbench", "srbench", "other"):
        (tmp_path / d).mkdir()
        (tmp_path / d / "m.py").write_text("x = 1\n")
    git("add", "-A")
    git("commit", "-qm", "c")
    monkeypatch.setattr(provenance, "REPO", tmp_path)
    clean = provenance.code_version()
    assert not clean["dirty"] and len(clean["commit"]) == 40
    (tmp_path / "other" / "m.py").write_text("x = 2\n")
    assert not provenance.code_version()["dirty"]
    (tmp_path / "qbench" / "new.py").write_text("y = 1\n")      # untracked counts
    assert provenance.code_version()["dirty_files"] == ["qbench/new.py"]
