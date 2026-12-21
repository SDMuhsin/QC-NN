"""Paired analysis of the final runs on hand-computable data, and the final-run CSV."""
from __future__ import annotations

import json
import math
import subprocess
from pathlib import Path

import pytest

from qbench.config import REPO_ROOT
from qbench.engine.reeval import file_sha256
from qbench.report import final_runs
from qbench.report.paired_stats import COMPARISONS, compare, holm, method_table, paired, render


def test_paired_statistics_by_hand() -> None:
    # differences 1, 2, 3, 2: mean 2, sd sqrt(2/3), t = 2 / (sd / 2) = 4.899 on 3 degrees of freedom
    s = paired([11, 12, 13, 12], [10, 10, 10, 10])
    sd = math.sqrt(2 / 3)
    assert s["n"] == 4 and s["mean_diff"] == pytest.approx(2.0)
    assert s["dz"] == pytest.approx(2 / sd)
    half = 3.182446305 * sd / 2  # t quantile 0.975, 3 df
    assert (s["ci_low"], s["ci_high"]) == (pytest.approx(2 - half), pytest.approx(2 + half))
    assert 0.0162 < s["t_p"] < 0.0164
    assert 0 < s["wilcoxon_p"] <= 1


def test_wilcoxon_exact_all_positive() -> None:
    assert paired([1, 2, 3, 4, 5], [0, 0, 0, 0, 0])["wilcoxon_p"] == pytest.approx(2 / 32)


def test_holm_ordering_monotone_and_cap() -> None:
    adjusted, reject = holm([0.01, 0.04, 0.03])
    assert adjusted == pytest.approx([0.03, 0.06, 0.06]) and reject == [True, False, False]
    adjusted, reject = holm([0.9, 0.001])  # input order kept; capped at 1
    assert adjusted == pytest.approx([0.9, 0.002]) and reject == [False, True]
    assert holm([0.4, 0.6])[0] == pytest.approx([0.8, 0.8])


def _rows(methods: dict[str, list[float]]) -> list[dict]:
    return [{"method": m, "seed": 100 + i, "test_acc1_best": v + 5, "test_acc1_final": v, "best_val_acc1": v,
             "sparsity": 0.5 if m == "ttq" else math.nan, "coef_zero": math.nan}
            for m, vals in methods.items() for i, v in enumerate(vals)]


def test_compare_uses_available_pairs_and_qc_minus_other() -> None:
    rows = _rows({"qc_a32": [81, 82, 83, 82], "ttq": [80, 80, 80, 80], "qc": [70, 71, 72, 71], "esbnn": [69, 69, 69, 69]})
    comps = compare(rows)
    assert [(c.a, c.b) for c in comps] == [("qc_a32", "ttq"), ("qc", "esbnn")]
    assert comps[0].mean_diff == pytest.approx(2.0) and comps[1].mean_diff == pytest.approx(2.0)
    assert len(COMPARISONS) == 7 and ("qc_a32", "fsg") in COMPARISONS
    assert comps[0].t_p == pytest.approx(comps[1].t_p)  # equal p, so both are adjusted by the factor 2
    assert [c.holm_p for c in comps] == pytest.approx([2 * comps[0].t_p] * 2) and [c.reject for c in comps] == [True, True]


def test_analysis_is_on_the_final_accuracy_not_the_validation_selected_one() -> None:
    rows = _rows({"qc_a32": [81, 82, 83], "ttq": [80, 80, 80]})
    for r in rows:
        if r["method"] == "ttq":
            r["test_acc1_best"] = 99.0  # the best-checkpoint column must not enter the comparison
    assert compare(rows)[0].mean_diff == pytest.approx(2.0)
    assert "test_acc1_final" in render(rows)


def test_pairing_is_by_seed() -> None:
    rows = _rows({"qc_a32": [1, 2, 3], "ttq": [0, 0, 0]})
    rows[3]["seed"] = 105  # ttq loses seed 100: only seeds 101, 102 pair
    assert compare(rows)[0].n == 2


def test_method_table_and_render() -> None:
    rows = _rows({"ttq": [80, 82], "qc_a32": [81, 83]})
    t = {r["method"]: r for r in method_table(rows)}
    assert t["ttq"]["mean"] == pytest.approx(81) and t["ttq"]["std"] == pytest.approx(math.sqrt(2))
    assert t["ttq"]["best_mean"] == pytest.approx(86) and t["ttq"]["sparsity"] == 0.5 and math.isnan(t["qc_a32"]["sparsity"])
    md = render(rows)
    assert "Holm over the 1 available comparisons of the family of 7" in md and "qc_a32 - ttq" in md


def _fake_run(root: Path, method: str, reeval: float | None = None, **reeval_fields: object) -> Path:
    """A finished final run ``root/cifar10/resnet18/<method>/s100`` as the trainer and ``qbench eval`` leave it."""
    run = root / "cifar10" / "resnet18" / method / "s100"
    run.mkdir(parents=True)
    rec = lambda e, m: {"epoch": e, "stage": 1, "val": {"acc1": 50.0 + e}, "epoch_time_s": 2.0, "method": m}  # noqa: E731
    (run / "metrics.jsonl").write_text("".join(json.dumps(rec(e, {"coef_zero": 0.7 + e / 100})) + "\n" for e in range(2)))
    (run / "summary.json").write_text(json.dumps({"best": {"epoch": 1, "val_acc1": 51.0}, "last": {"epoch": 1}}))
    (run / "eval_test_best.json").write_text('{"epoch": 1, "stage": 1, "acc1": 49.5, "acc5": 90.0, "method": {"flip_rate": NaN}}')
    (run / "eval_test_last.json").write_text('{"epoch": 1, "stage": 1, "acc1": 49.0, "acc5": 89.0, "method": {}}')
    if reeval is not None:
        (run / "checkpoints").mkdir()
        (run / "checkpoints" / "last.pt").write_bytes(b"the checkpoint that was scored")
        data = {"epoch": 1, "stage": 1, "qbench_dirty": False, "sha256": file_sha256(run / "checkpoints" / "last.pt"), "test": {"acc1": reeval}, "val": {"acc1": 1.0}, **reeval_fields}
        (run / "reeval.json").write_text(json.dumps(data))
    return run


def test_final_run_row_and_csv_roundtrip(tmp_path: Path) -> None:
    _fake_run(tmp_path, "qc")
    out = tmp_path / "runs.csv"
    rows = final_runs.collect(tmp_path, "cifar10", "resnet18", ["qc"], [100], out)
    assert rows[0]["elapsed"] == 4.0 and rows[0]["sparsity"] == "" and rows[0]["coef_zero"] == pytest.approx(0.71)
    back = final_runs.read_csv(out)[0]
    assert back["method"] == "qc" and back["seed"] == 100 and back["test_acc1_best"] == 49.5 and math.isnan(back["sparsity"])
    assert back["test_acc1_final"] == 49.0 and math.isnan(back["test_acc1_reeval"])  # not ttq: the run's own last evaluation


def test_final_accuracy_of_ttq_is_its_reeval_and_the_old_fields_stay(tmp_path: Path) -> None:
    _fake_run(tmp_path, "ttq", reeval=60.5)
    row = final_runs.read_run(tmp_path / "cifar10" / "resnet18" / "ttq" / "s100", "ttq", 100)
    assert row["test_acc1_final"] == row["test_acc1_reeval"] == 60.5
    assert row["test_acc1_last"] == 49.0 and row["test_acc1_best"] == 49.5


def test_final_accuracy_of_ttq_without_reeval_is_an_error(tmp_path: Path) -> None:
    path = _fake_run(tmp_path, "ttq")
    with pytest.raises(FileNotFoundError, match="reeval"):
        final_runs.read_run(path, "ttq", 100)
    final_runs.read_run(_fake_run(tmp_path, "attq"), "attq", 100)  # other methods need none


def _with_meta(path: Path, commit: str | None, command0: str = "x", dirty: bool = False) -> Path:
    (path / "meta.json").write_text(json.dumps({"command": [command0], "git": {"commit": commit, "dirty": dirty}}))
    return path


def _git(*args: str) -> str:
    return subprocess.run(["git", "-C", str(REPO_ROOT), *args], capture_output=True, text=True, check=True).stdout.strip()


needs_git = pytest.mark.skipif(not (REPO_ROOT / ".git").exists(), reason="git-dependent: REPO_ROOT is a snapshot without .git")


@needs_git
def test_ttq_trained_before_the_kernel_fix_needs_its_reeval_and_after_it_does_not(tmp_path: Path) -> None:
    before = _with_meta(_fake_run(tmp_path / "a", "ttq"), _git("rev-parse", final_runs.KERNEL_FIX + "^"))
    with pytest.raises(FileNotFoundError, match="reeval"):
        final_runs.read_run(before, "ttq", 100)
    after = _with_meta(_fake_run(tmp_path / "b", "ttq"), final_runs.KERNEL_FIX)
    row = final_runs.read_run(after, "ttq", 100)
    assert row["test_acc1_final"] == row["test_acc1_last"] == 49.0 and math.isnan(row["test_acc1_reeval"])


@needs_git
def test_ttq_snapshot_commit_is_read_from_the_command_path_and_a_dirty_or_unknown_one_is_refused(tmp_path: Path) -> None:
    snap = f"/project/x/{final_runs.KERNEL_FIX[:7]}/qbench/__main__.py"
    run = _with_meta(_fake_run(tmp_path / "a", "ttq"), None, snap)
    assert final_runs.trained_after_kernel_fix(final_runs.RunDir(run))
    assert not final_runs.trained_after_kernel_fix(final_runs.RunDir(_with_meta(_fake_run(tmp_path / "b", "ttq"), final_runs.KERNEL_FIX, dirty=True)))
    assert not final_runs.trained_after_kernel_fix(final_runs.RunDir(_with_meta(_fake_run(tmp_path / "c", "ttq"), None, "/p/notahash/qbench/__main__.py")))
    assert not final_runs.trained_after_kernel_fix(final_runs.RunDir(_fake_run(tmp_path / "d", "ttq")))  # no meta.json
    absent = "0123456789abcdef0123456789abcdef01234567"  # well-formed hex, not a commit of this repo: fail closed
    assert final_runs.resolve_commit(absent) is None and not final_runs.commit_has_kernel_fix(absent)
    assert not final_runs.trained_after_kernel_fix(final_runs.RunDir(_with_meta(_fake_run(tmp_path / "e", "ttq"), absent)))
    assert not final_runs.commit_has_kernel_fix(absent[:7])


@pytest.mark.parametrize("stale", [{"epoch": 0}, {"stage": 0}])
def test_stale_reeval_is_an_error(tmp_path: Path, stale: dict) -> None:
    path = _fake_run(tmp_path, "ttq", reeval=60.5, **stale)
    with pytest.raises(ValueError, match="stale"):
        final_runs.read_run(path, "ttq", 100)


@pytest.mark.parametrize("dirty", [True, None])
def test_reeval_from_a_dirty_or_unattributed_qbench_tree_is_an_error(tmp_path: Path, dirty: object) -> None:
    path = _fake_run(tmp_path, "ttq", reeval=60.5, qbench_dirty=dirty)
    with pytest.raises(ValueError, match="uncommitted"):
        final_runs.read_run(path, "ttq", 100)


def test_reeval_of_a_replaced_checkpoint_is_an_error(tmp_path: Path) -> None:
    """Epoch and stage still match, but ``last.pt`` is no longer the file the re-evaluation scored."""
    path = _fake_run(tmp_path, "ttq", reeval=60.5)
    (path / "checkpoints" / "last.pt").write_bytes(b"a different checkpoint")
    with pytest.raises(ValueError, match="stale"):
        final_runs.read_run(path, "ttq", 100)


@pytest.mark.parametrize("fields", [{"epoch": 0}, {"qbench_dirty": True}, {"sha256": "0" * 64}])
def test_other_methods_ignore_reeval_json_entirely(tmp_path: Path, fields: dict) -> None:
    path = _fake_run(tmp_path, "pttq", reeval=60.5, **fields)
    row = final_runs.read_run(path, "pttq", 100)
    assert row["test_acc1_final"] == 49.0 and math.isnan(row["test_acc1_reeval"])
