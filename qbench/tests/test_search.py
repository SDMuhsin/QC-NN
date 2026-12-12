"""Random search tooling: sampler, trial validation, generated scripts, collector."""
from __future__ import annotations

import csv
import json
import math
from pathlib import Path

import pytest
import yaml

from qbench.search import collect, generate, load_spec
from qbench.search.sampler import sample
from qbench.search.spec import Dist
from qbench.search.trials import build_all, build_trial

SPEC = {
    "name": "t", "seed": 7, "n_trials": 5, "epochs": 4, "dataset": "cifar10", "models": ["resnet18"],
    "out_root": "/scratch/x/runs", "snapshot": "/project/x/snap",
    "fixed": ["train.seed=0"],
    "model_fixed": {"resnet18": ["model.init=/scratch/x/fp.pt"]},
    "methods": {
        "ttq": {"trials_per_job": 2, "time": "00:10:00", "recipe_trial": ["method.params.t=0.1"],
                "space": {"method.params.t": {"dist": "loguniform", "low": 0.02, "high": 0.4},
                          "optim.lr": {"dist": "loguniform", "low": 1.0e-5, "high": 1.0e-3}}},
        "pttq": {"space": {"optim.weight_decay": {"dist": "choice", "values": [0.0, 1.0e-4]},
                           "optim.momentum": {"dist": "uniform", "low": 0.5, "high": 0.99}}},
    },
}


def write_spec(tmp_path: Path, spec: dict = SPEC) -> Path:
    path = tmp_path / "spec.yaml"
    path.write_text(yaml.safe_dump(spec))
    return path


def test_sampler_deterministic_and_independent_across_methods(tmp_path: Path) -> None:
    a = load_spec(write_spec(tmp_path))
    assert sample(a, "ttq", "resnet18", 3) == sample(a, "ttq", "resnet18", 3)
    assert sample(a, "ttq", "resnet18", 3) != sample(a, "ttq", "resnet18", 4)
    more = {**SPEC, "methods": {**SPEC["methods"], "ttq2": SPEC["methods"]["ttq"]}}
    b = load_spec(write_spec(tmp_path, more))
    assert sample(b, "ttq", "resnet18", 3) == sample(a, "ttq", "resnet18", 3)
    assert sample(b, "ttq2", "resnet18", 3) != sample(a, "ttq", "resnet18", 3)  # method is part of the seed


def test_distributions_within_bounds_and_loguniform_is_uniform_in_log(tmp_path: Path) -> None:
    spec = load_spec(write_spec(tmp_path))
    spec.n_trials = 400
    draws = [sample(spec, "ttq", "resnet18", i) for i in range(1, 400)]
    for d in draws:
        assert 0.02 <= d["method.params.t"] <= 0.4 and 1e-5 <= d["optim.lr"] <= 1e-3
        assert float(f"{d['optim.lr']:.4g}") == d["optim.lr"]  # 4 significant digits
    logs = [math.log(d["method.params.t"]) for d in draws]
    mid = (math.log(0.02) + math.log(0.4)) / 2
    assert abs(sum(x < mid for x in logs) / len(logs) - 0.5) < 0.1  # median of a loguniform is the geometric mean
    pttq = [sample(spec, "pttq", "resnet18", i) for i in range(1, 100)]
    assert {d["optim.weight_decay"] for d in pttq} == {0.0, 1.0e-4}
    assert all(0.5 <= d["optim.momentum"] <= 0.99 for d in pttq)


def test_bad_dists_raise() -> None:
    with pytest.raises(ValueError):
        Dist("loguniform", 0.0, 1.0)
    with pytest.raises(ValueError):
        Dist("uniform", 2.0, 1.0)
    with pytest.raises(ValueError):
        Dist("choice")
    with pytest.raises(ValueError):
        Dist("normal", 0.0, 1.0)


def test_trial_zero_is_recipe_plus_recipe_trial(tmp_path: Path) -> None:
    spec = load_spec(write_spec(tmp_path))
    t0 = build_trial(spec, "ttq", "resnet18", 0)
    assert t0.sampled == {} and "optim.lr" not in " ".join(t0.overrides)
    assert t0.overrides[-1] == "method.params.t=0.1"
    assert "run.name=ttq/t00" in t0.overrides and "train.seed=0" in t0.overrides
    t1 = build_trial(spec, "ttq", "resnet18", 1)
    assert "method.params.t=0.1" not in t1.overrides and set(t1.sampled) == {"method.params.t", "optim.lr"}
    assert build_trial(spec, "pttq", "resnet18", 0).overrides[-1] == "model.init=/scratch/x/fp.pt"


def test_float_override_text_reads_back_as_float(tmp_path: Path) -> None:
    spec = load_spec(write_spec(tmp_path))
    spec.seed = 3
    trials = build_all(spec)  # validate() raises when a sampled value does not resolve unchanged (e.g. "1e-05" string)
    assert any("e-0" in o for t in trials for o in t.overrides)


def test_unknown_keys_fail_loudly(tmp_path: Path) -> None:
    bad = {**SPEC, "methods": {"ttq": {"space": {"method.params.nope": {"dist": "uniform", "low": 0, "high": 1}}}}}
    with pytest.raises(KeyError):
        build_all(load_spec(write_spec(tmp_path, bad)))
    bad = {**SPEC, "methods": {"ttq": {"space": {"optim.nope": {"dist": "uniform", "low": 0, "high": 1}}}}}
    with pytest.raises(KeyError):
        build_all(load_spec(write_spec(tmp_path, bad)))
    with pytest.raises(TypeError):  # unquoted 00:10:00 is a YAML sexagesimal int
        load_spec(write_spec(tmp_path, {**SPEC, "methods": {"ttq": {"time": 600}}}))


def test_generated_scripts_pack_trials_and_are_hardcoded(tmp_path: Path) -> None:
    spec_path = write_spec(tmp_path)
    out = tmp_path / "out"
    assert generate(load_spec(spec_path), out) == 3 + 2  # ttq: 5 trials / 2 per job; pttq: 5 / default 3
    scripts = sorted(out.glob("resnet18/*/job*.sh"))
    assert [p.relative_to(out).as_posix() for p in scripts] == [
        "resnet18/pttq/job00.sh", "resnet18/pttq/job01.sh",
        "resnet18/ttq/job00.sh", "resnet18/ttq/job01.sh", "resnet18/ttq/job02.sh"]
    text = (out / "resnet18/ttq/job00.sh").read_text()
    assert "#SBATCH --job-name=hp_resnet18_ttq_j00" in text and "#SBATCH --time=00:10:00" in text
    assert "SNAP=/project/x/snap" in text and "PYTHONPATH=$SNAP" in text and "cat $SNAP/VERSION" in text
    assert text.count("python -m qbench train") == 2 and text.count(" &\n") == 2 and text.rstrip().endswith("wait")
    assert "run.name=ttq/t00" in text and "run.name=ttq/t01" in text and "data.num_workers=4" in text
    assert (out / "resnet18/ttq/job02.sh").read_text().count("python -m qbench train") == 1
    assert "-c " not in text and "cat /" not in text and "source <(" not in text
    rows = {r["trial_id"]: r for r in csv.DictReader(open(out / "trials.csv"))}
    assert len(rows) == 10 and rows["resnet18/ttq/t00"]["optim.lr"] == ""
    assert rows["resnet18/ttq/t01"]["optim.lr"] and "run.name=ttq/t01" in rows["resnet18/ttq/t01"]["overrides"]


def test_collector_on_fake_run_tree(tmp_path: Path) -> None:
    spec = load_spec(write_spec(tmp_path))
    spec.out_root = str(tmp_path / "runs")

    def fake(method: str, idx: int, epochs: int, best: int, stat: str, value: float) -> None:
        run = tmp_path / "runs" / "cifar10" / "resnet18" / method / f"t{idx:02d}"
        run.mkdir(parents=True)
        recs = [{"epoch": e, "val": {"acc1": 50.0 + e}, "method": {stat: value + e}} for e in range(epochs)]
        (run / "metrics.jsonl").write_text("".join(json.dumps(r) + "\n" for r in recs))
        (run / "summary.json").write_text(json.dumps({"best": {"epoch": best, "val_acc1": 50.0 + best}}))

    fake("ttq", 0, 4, 2, "sparsity", 0.1)       # finished, best epoch 2
    fake("pttq", 1, 2, 1, "plus_one", 0.5)      # running
    rows = {r["trial_id"]: r for r in collect(spec, tmp_path / "res.csv")}
    done = rows["resnet18/ttq/t00"]
    assert (done["status"], done["epochs_done"], done["best_epoch"], done["best_val_acc1"]) == ("done", 4, 2, 52.0)
    assert done["last_val_acc1"] == 53.0 and done["sparsity"] == pytest.approx(2.1) and done["plus_one"] == ""
    part = rows["resnet18/pttq/t01"]
    assert part["status"] == "running" and part["plus_one"] == pytest.approx(1.5)
    assert rows["resnet18/ttq/t03"]["status"] == "missing" and rows["resnet18/ttq/t03"]["epochs_done"] == 0
    assert len(list(csv.DictReader(open(tmp_path / "res.csv")))) == 10
