"""Anomaly checker and report on synthetic metrics."""
from __future__ import annotations

import math
from pathlib import Path

import yaml

from qbench.grid import expand, load_spec
from qbench.report import RunSummary, check, collect, write_report
from qbench.report.collect import Epoch, method_stats
from qbench.results.rundir import RunDir


def _run(method: str = "ttq", kd: bool = False, accs: tuple[float, ...] = (50, 60, 70), train: float | None = None,
         stage: tuple[int, ...] | None = None, secs: float = 10.0, num_classes: int = 10, status: str = "done",
         stats: dict[str, float] | None = None, dataset: str = "cifar10", model: str = "resnet18",
         finite: bool = True, select: tuple[bool, ...] = (True,) * 99) -> RunSummary:
    stages = stage or (0,) * len(accs)
    history = [Epoch(i, stages[i], a, a + 5 if train is None else train) for i, a in enumerate(accs)]
    return RunSummary(dataset, model, method, kd, num_classes, 3, status, history, secs, stats or {}, finite,
                      *max(((e.epoch, e.val_acc) for e in history if select[e.epoch]), key=lambda t: t[1],
                           default=(-1, math.nan)))


def _rules(runs: list[RunSummary]) -> set[tuple[str, str]]:
    return {(a.run, a.rule) for a in check(runs)}


def test_clean_grid_has_no_anomalies() -> None:
    runs = [_run("fp", accs=(60, 70, 80)), _run("ttq", accs=(50, 60, 70)), _run("ttq", True, accs=(55, 65, 72))]
    assert check(runs) == []


def test_missing_failed_incomplete_and_nan_runs() -> None:
    runs = [_run("fp"), _run("ttq", accs=(), status="missing"), _run("pttq", accs=(40,), status="failed"),
            _run("attq", accs=(40, 50), status="done"), _run("qc", status="running", accs=(40,)), _run("fsg", status="pending", accs=()),
            _run("esbnn", finite=False)]
    got = _rules(runs)
    assert {("cifar10/resnet18/ttq", "missing"), ("cifar10/resnet18/pttq", "failed"),
            ("cifar10/resnet18/attq", "incomplete"), ("cifar10/resnet18/esbnn", "non-finite")} <= got
    assert not any(rule == "incomplete" and run.endswith(("/qc", "/fsg")) for run, rule in got)  # queued / running


def test_done_run_without_a_selectable_epoch_is_flagged() -> None:
    assert ("cifar10/resnet18/esbnn", "no-best") in _rules([_run("esbnn", select=(False,) * 3)])
    assert ("cifar10/resnet18/esbnn", "no-best") not in _rules([_run("esbnn")])


def test_chance_and_above_fp_and_train_val_gap() -> None:
    runs = [_run("fp", accs=(60, 70, 80)), _run("ttq", accs=(10, 11, 11.5)), _run("pttq", accs=(80, 81, 82)),
            _run("attq", accs=(50, 60, 70), train=100.5)]
    got = _rules(runs)
    assert ("cifar10/resnet18/ttq", "chance") in got and ("cifar10/resnet18/pttq", "above-fp") in got
    assert ("cifar10/resnet18/attq", "train-val-gap") in got
    assert ("cifar10/resnet18/fp", "chance") not in got and ("cifar10/resnet18/fp", "above-fp") not in got
    # the chance level follows the number of classes: 1 % + 2 points
    assert not [a for a in check([_run("ttq", accs=(3.5,), num_classes=100)]) if a.rule == "chance"]
    assert [a for a in check([_run("ttq", accs=(3.0,), num_classes=100)]) if a.rule == "chance"]


def test_kd_gap_either_way_and_epoch_drop_within_a_stage_only() -> None:
    runs = [_run("fp", accs=(90, 95, 99)), _run("ttq", accs=(40, 50, 55)), _run("ttq", True, accs=(70, 71, 72)),
            _run("pttq", accs=(80, 82, 83)), _run("pttq", True, accs=(50, 51, 52)),
            _run("qc", accs=(60, 20, 70)), _run("attq", accs=(70, 71, 30), stage=(0, 0, 1))]
    got = _rules(runs)
    assert ("cifar10/resnet18/ttq_kd", "kd-gap") in got and ("cifar10/resnet18/pttq_kd", "kd-gap") in got
    assert ("cifar10/resnet18/qc", "epoch-drop") in got and ("cifar10/resnet18/attq", "epoch-drop") not in got


def test_stat_checks_ternary_binary_inputs_and_qc_proof() -> None:
    runs = [_run("ttq", stats={"ternary_max_distinct": 4.0}), _run("pttq", stats={"ternary_max_distinct": 3.0}),
            _run("qc", stats={"nonbinary_input_frac": 0.01, "qc_proof": 1.0}),
            _run("qc", True, stats={"qc_proof": 0.0, "nonbinary_input_frac": 0.0})]
    got = _rules(runs)
    assert ("cifar10/resnet18/ttq", "ternary") in got and ("cifar10/resnet18/pttq", "ternary") not in got
    assert ("cifar10/resnet18/qc", "binary-input") in got and ("cifar10/resnet18/qc_kd", "qc-proof") in got


def test_epoch_time_outliers_are_relative_to_the_same_dataset_and_model() -> None:
    runs = [_run(m, secs=s) for m, s in (("ttq", 10), ("pttq", 12), ("attq", 11), ("fsg", 100))]
    runs.append(_run("fsg", secs=100, model="bnext_tiny"))  # alone in its cell: its own median
    got = _rules(runs)
    assert got == {("cifar10/resnet18/fsg", "slow")}


def test_method_stats_headlines_are_the_logged_weighted_scalars() -> None:
    stats = {"sparsity/a": 0.2, "sparsity/b": 0.4, "sparsity": 0.25, "ones": 0.3, "plus_one": 0.5, "other": 1.0}
    assert method_stats(stats) == {"sparsity": 0.25, "plus_one": 0.5, "ones": 0.3}


def test_best_is_the_trainers_not_the_max_over_epochs(tmp_path: Path) -> None:
    raw = {"name": "t", "out_root": str(tmp_path), "datasets": ["mnist"], "models": ["resnet18"], "methods": ["ttq"],
           "epochs": 3}
    (tmp_path / "spec.yaml").write_text(yaml.safe_dump(raw))
    spec = load_spec(tmp_path / "spec.yaml")
    run = RunDir(expand(spec)[0].run_dir)
    run.path.mkdir(parents=True)
    for e, acc in enumerate((90.0, 97.0, 95.0)):  # epoch 1 is not selectable / deployable: the trainer's best is 2
        run.log_epoch({"epoch": e, "stage": 0, "train": {"acc1": acc + 1}, "val": {"acc1": acc},
                       "method": {"sparsity": 0.1 * e}, "epoch_time_s": 4.0})
    run.write_json("summary.json", {"best": {"epoch": 2, "val_acc1": 95.0}})
    got = collect(spec, expand(spec))[0]
    assert got.best_acc == 95.0 and got.best_epoch == 2 and got.stats["sparsity"] == 0.2 and got.last_acc == 95.0


def test_collect_and_write_report_from_run_directories(tmp_path: Path) -> None:
    raw = {"name": "t", "out_root": str(tmp_path), "datasets": ["mnist"], "models": ["resnet18"], "methods": ["ttq"],
           "epochs": 2}
    (tmp_path / "spec.yaml").write_text(yaml.safe_dump(raw))
    spec = load_spec(tmp_path / "spec.yaml")
    jobs = expand(spec)
    run = RunDir(jobs[0].run_dir)  # fp: finished
    run.path.mkdir(parents=True)
    run.write_json("summary.json", {"best": {"epoch": 1, "val_acc1": 95.0}})
    for e, acc in enumerate((90.0, 95.0)):
        run.log_epoch({"epoch": e, "stage": 0, "train": {"acc1": acc + 1}, "val": {"acc1": acc}, "method": {},
                       "epoch_time_s": 4.0})
    runs = collect(spec, jobs)
    assert [r.status for r in runs] == ["missing"] * 3 and runs[0].best_acc == 95.0 and runs[0].s_per_epoch == 4.0
    md, csv_path = write_report(spec, runs, check(runs))
    text = md.read_text()
    assert "## ANOMALIES (" in text and "mnist/resnet18/ttq" in text and "95.00" in text
    assert csv_path.read_text().splitlines()[0].startswith("dataset,model,method,kd,status")
