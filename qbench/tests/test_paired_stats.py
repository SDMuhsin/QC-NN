"""Paired analysis of the final runs on hand-computable data, and the final-run CSV."""
from __future__ import annotations

import json
import math
from pathlib import Path

import pytest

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
    return [{"method": m, "seed": 100 + i, "test_acc1_best": v, "test_acc1_last": v - 0.1, "best_val_acc1": v,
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


def test_pairing_is_by_seed() -> None:
    rows = _rows({"qc_a32": [1, 2, 3], "ttq": [0, 0, 0]})
    rows[3]["seed"] = 105  # ttq loses seed 100: only seeds 101, 102 pair
    assert compare(rows)[0].n == 2


def test_method_table_and_render() -> None:
    rows = _rows({"ttq": [80, 82], "qc_a32": [81, 83]})
    t = {r["method"]: r for r in method_table(rows)}
    assert t["ttq"]["mean"] == pytest.approx(81) and t["ttq"]["std"] == pytest.approx(math.sqrt(2))
    assert t["ttq"]["last_mean"] == pytest.approx(80.9) and t["ttq"]["sparsity"] == 0.5 and math.isnan(t["qc_a32"]["sparsity"])
    md = render(rows)
    assert "Holm over the 1 available comparisons of the family of 7" in md and "qc_a32 - ttq" in md


def test_final_run_row_and_csv_roundtrip(tmp_path: Path) -> None:
    run = tmp_path / "cifar10" / "resnet18" / "qc" / "s100"
    run.mkdir(parents=True)
    rec = lambda e, m: {"epoch": e, "stage": 1, "val": {"acc1": 50.0 + e}, "epoch_time_s": 2.0, "method": m}  # noqa: E731
    (run / "metrics.jsonl").write_text("".join(json.dumps(rec(e, {"coef_zero": 0.7 + e / 100})) + "\n" for e in range(2)))
    (run / "summary.json").write_text(json.dumps({"best": {"epoch": 1, "val_acc1": 51.0}}))
    (run / "eval_test_best.json").write_text('{"epoch": 1, "stage": 1, "acc1": 49.5, "acc5": 90.0, "method": {"flip_rate": NaN}}')
    (run / "eval_test_last.json").write_text('{"epoch": 1, "stage": 1, "acc1": 49.0, "acc5": 89.0, "method": {}}')
    out = tmp_path / "runs.csv"
    rows = final_runs.collect(tmp_path, "cifar10", "resnet18", ["qc"], [100], out)
    assert rows[0]["elapsed"] == 4.0 and rows[0]["sparsity"] == "" and rows[0]["coef_zero"] == pytest.approx(0.71)
    back = final_runs.read_csv(out)[0]
    assert back["method"] == "qc" and back["seed"] == 100 and back["test_acc1_best"] == 49.5 and math.isnan(back["sparsity"])
