"""Grid spec expansion, scheduling budget and scheduler behaviour (with stub commands instead of training)."""
from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest
import yaml

from qbench import config as config_mod
from qbench.config import REPO_ROOT
from qbench.grid import Job, expand, load_spec
from qbench.grid.scheduler import DONE, FAILED, BLOCKED, Budget, Scheduler
from qbench.grid.spec import GridSpec

BATCH_128 = {("imagenet", "bnext_tiny", "esbnn"), ("imagenet", "bnext_tiny", "cyclebnn")}
SMOKE5 = REPO_ROOT / "qbench" / "configs" / "grid" / "smoke5.yaml"


def _spec(tmp_path: Path, **kw) -> GridSpec:
    raw = {"name": "t", "out_root": str(tmp_path), "datasets": ["mnist"], "models": ["resnet18", "bnext_tiny"],
           "methods": ["ttq", "cyclebnn"], "epochs": 2, "init_from_fp": ["ttq"], "gpus": [0, 1], "gpu_slots": 2,
           "worker_budget": 4, "cost_classes": {"light": {"slots": 1, "workers": 1}, "heavy": {"slots": 2, "workers": 2}},
           "rules": [{"cost": "heavy", "method": "cyclebnn"}, {"model": "bnext_tiny", "set": ["data.batch_size=8"]}], **kw}
    path = tmp_path / "spec.yaml"
    path.write_text(yaml.safe_dump(raw))
    return load_spec(path)


def test_smoke5_expands_to_108_unique_kd_runs_with_fp_first() -> None:
    jobs = expand(load_spec(SMOKE5))
    assert len(jobs) == 108 == len({j.key for j in jobs}) == len({j.run_dir for j in jobs})
    assert all(j.method == "fp" for j in jobs[:12]) and all(j.method != "fp" for j in jobs[12:])
    assert all(j.kd for j in jobs[12:])


def test_distill_defaults_to_off_and_on_and_rejects_empty_or_repeated(tmp_path: Path) -> None:
    jobs = expand(_spec(tmp_path))
    methods = [j for j in jobs if j.method != "fp"]
    assert sum(j.kd for j in methods) == sum(not j.kd for j in methods) > 0
    for bad in ([], [True, True]):
        with pytest.raises(ValueError, match="distill"):
            _spec(tmp_path, distill=bad)


def test_job_names_dirs_and_overrides_equal_the_resolved_train_config() -> None:
    spec = load_spec(SMOKE5)
    for job in expand(spec):
        cfg = config_mod.resolve(overrides=list(job.overrides))
        assert cfg.run_dir == job.run_dir and (cfg.data.name, cfg.model.name) == (job.dataset, job.model)
        assert cfg.method.name == job.method and cfg.distill.enabled == job.kd and cfg.train.epochs == 5
        assert cfg.data.batch_size == (128 if (job.dataset, job.model, job.method) in BATCH_128 else
                                       config_mod.resolve(overrides=[f"data.name={job.dataset}"]).data.batch_size)
        assert cfg.data.train_per_class == (100 if job.dataset == "imagenet" else 0)
        assert (cfg.method.params.get("length"), cfg.method.params.get("meta_amp")) == \
            ((1, True) if job.method == "fsg" else (None, None))
        fp_best = str(job.run_dir.parents[0] / "fp_s0" / "checkpoints" / "best.pt")
        assert cfg.model.init == (fp_best if job.method in spec.init_from_fp else "")
        assert bool(job.needs) == (job.kd or job.method in spec.init_from_fp)


def test_smoke5_cost_classes_follow_the_measured_memory() -> None:
    spec = load_spec(SMOKE5)
    cost = {(j.dataset, j.model, j.method): j.cost for j in expand(spec)}
    assert cost[("mnist", "resnet18", "ttq")] == cost[("cifar10", "bnext_tiny", "qc")] == "light"
    assert cost[("cifar100", "resnet18", "fsg")] == "fsg_small" and cost[("mnist", "bnext_tiny", "fsg")] == "fsg_bnext"
    assert cost[("imagenet", "bnext_tiny", "fsg")] == "full" and cost[("imagenet", "resnet18", "qc")] == "img"
    assert cost[("imagenet", "bnext_tiny", "fp")] == "img_bnext" and cost[("imagenet", "resnet18", "esbnn")] == "img_wide"


def test_budget_places_on_the_emptier_gpu_and_respects_slots_and_workers(tmp_path: Path) -> None:
    spec = _spec(tmp_path)
    light, heavy = (next(j for j in expand(spec) if j.cost == c) for c in ("light", "heavy"))
    budget = Budget(spec)
    budget.take(heavy, budget.place(heavy))  # a whole GPU (2 slots) and 2 of 4 workers
    assert budget.place(light) == 1
    budget.take(light, 1)
    budget.take(light, 1)
    assert budget.place(light) is None  # GPU 1 full; GPU 0 full; no workers left either
    budget.release(heavy, 0)
    assert budget.place(light) == 0


def test_spec_rejects_a_class_that_can_never_run(tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="never run"):
        _spec(tmp_path, cost_classes={"light": {"slots": 3, "workers": 1}}, rules=[])


def _stub(tmp_path: Path, fail: set[str] = frozenset()):
    """A command that writes the run's metrics like a finished run (or exits 1 for ``fail``)."""
    code = ("import sys, json, pathlib, os; d = pathlib.Path(sys.argv[1]); d.mkdir(parents=True, exist_ok=True); "
            "(d / 'checkpoints').mkdir(exist_ok=True); (d / 'checkpoints' / 'last.pt').write_text('x'); "
            "(d / 'checkpoints' / 'best.pt').write_text('x'); "
            "(d / 'metrics.jsonl').write_text(''.join(json.dumps({'epoch': e}) + '\\n' for e in range(2))); "
            "print(os.environ['CUDA_VISIBLE_DEVICES'])")

    def command(job: Job, resume: bool) -> list[str]:
        if job.key in fail:
            return [sys.executable, "-c", "raise SystemExit(1)"]
        return [sys.executable, "-c", code, str(job.run_dir)]
    return command


def test_scheduler_runs_fp_first_skips_finished_and_blocks_after_a_failure(tmp_path: Path) -> None:
    spec = _spec(tmp_path)
    jobs = expand(spec)
    fp_fail = "mnist/bnext_tiny/fp_s0"
    status = Scheduler(spec, jobs, _stub(tmp_path, {fp_fail}), poll_s=0.05).run()
    assert status[fp_fail] == FAILED
    blocked = {j.key for j in jobs if j.needs == fp_fail}
    assert blocked and all(status[k] == BLOCKED for k in blocked)
    assert all(status[j.key] == DONE for j in jobs if j.key != fp_fail and j.key not in blocked)
    state = json.loads(spec.state_path.read_text())
    assert state[fp_fail]["status"] == FAILED and state[fp_fail]["returncode"] == 1
    assert {state[j.key]["gpu"] for j in jobs if state[j.key]["status"] == DONE} == {0, 1}
    # second invocation: finished runs are skipped, the failed FP run is retried (and now succeeds)
    again = Scheduler(spec, jobs, _stub(tmp_path), poll_s=0.05)
    assert set(again.run().values()) == {DONE}
    assert all("started" not in again.info.get(j.key, {}) for j in jobs if j.key not in {fp_fail, *blocked})


def test_scheduler_resumes_from_a_checkpoint_and_restarts_without_one(tmp_path: Path) -> None:
    spec = _spec(tmp_path, methods=["ttq"], models=["resnet18"])
    jobs = expand(spec)
    fp, ttq = jobs[0], jobs[1]
    (fp.run_dir / "checkpoints").mkdir(parents=True)
    (fp.run_dir / "checkpoints" / "last.pt").write_text("x")
    (ttq.run_dir).mkdir(parents=True)
    (ttq.run_dir / "stale.txt").write_text("x")
    seen: dict[str, bool] = {}
    inner = _stub(tmp_path)

    def command(job: Job, resume: bool) -> list[str]:
        seen[job.key] = resume
        return inner(job, resume)
    Scheduler(spec, jobs, command, poll_s=0.05).run()
    assert seen[fp.key] is True and seen[ttq.key] is False and not (ttq.run_dir / "stale.txt").exists()
