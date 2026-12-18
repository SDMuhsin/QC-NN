"""Body-zero hook, gate recording, aggregation and the refusal on a PSNR mismatch of ``srbench.ablation``."""
import math
from pathlib import Path

import pytest
import torch

from srbench import ablation
from srbench.ablation import AblationRow, PsnrMismatch, ablate_run, aggregate, body_zeroed, gate_recorder, measure
from srbench.model import PlainUSR
from srbench.report import Run


def _tiny() -> PlainUSR:
    torch.manual_seed(0)
    return PlainUSR().eval()


def test_body_zeroed_equals_manual_zeroing_and_restores():
    model, x = _tiny(), torch.rand(1, 3, 16, 16)
    with torch.no_grad():
        full = model(x)
        with body_zeroed(model):
            hooked = model(x)
        h = model.head(x)
        for block, c in ((model.block1, 48), (model.block2, 32), (model.blockm, 16), (model.block3, 32)):
            h = torch.cat([block(h[:, :c]), h[:, c:]], 1)
        manual = model.tail(torch.cat([torch.zeros_like(h[:, :48]), h[:, 48:]], 1))
        assert torch.equal(hooked, manual)
        assert torch.equal(model(x), full)
        assert "forward" not in vars(model.block4)


def test_gate_recorder_one_value_per_call_in_unit_interval():
    model = _tiny()
    with gate_recorder(model) as seen, torch.no_grad():
        model(torch.rand(1, 3, 16, 16))
        model(torch.rand(1, 3, 16, 16))
    assert set(seen) == set(ablation.BLOCKS) and all(len(v) == 2 and all(0 < g < 1 for g in v) for v in seen.values())


def _fake_eval(full, zeroed):
    def fn(model, sets, device):
        return {"Set5": (zeroed if "forward" in vars(model.block4) else full, 0.0)}
    return fn


def test_measure_separates_full_and_zeroed():
    model = _tiny()
    with torch.no_grad():
        full, zeroed, gates = measure(model, None, torch.device("cpu"), _fake_eval(30.0, 28.0))
    assert (full, zeroed) == (30.0, 28.0) and set(gates) == set(ablation.BLOCKS)


def _run(tmp_path: Path, recorded: float) -> Run:
    (tmp_path / "results.csv").write_text(f"set,psnr_y,ssim_y\nSet5,{recorded},0.9\n")
    return Run("fp", 1, tmp_path, {}, 0)


def test_psnr_mismatch_is_an_error(tmp_path, monkeypatch):
    monkeypatch.setattr(ablation, "load_model", lambda run: _tiny())
    fake = _fake_eval(30.0, 28.0)
    row = ablate_run(_run(tmp_path, 30.0004), None, torch.device("cpu"), fake)
    assert row.delta == -2.0
    with pytest.raises(PsnrMismatch):
        ablate_run(_run(tmp_path, 30.01), None, torch.device("cpu"), fake)


def test_aggregate_mean_sd_ddof1_and_n_in_arm_order():
    g = dict.fromkeys(ablation.BLOCKS, 0.5)
    rows = [AblationRow("qc", 1, 30.0, 28.0, g), AblationRow("qc", 2, 32.0, 29.0, g), AblationRow("fp", 1, 31.0, 20.0, g)]
    s = {x.arm: x for x in aggregate(rows)}
    assert [x.arm for x in aggregate(rows)] == list(ablation.ARMS)
    assert s["qc"].n == 2 and s["qc"].zeroed == (28.5, pytest.approx(math.sqrt(0.5)))
    assert s["qc"].delta == (-2.5, pytest.approx(math.sqrt(0.5)))
    assert s["fp"].n == 1 and math.isnan(s["fp"].zeroed[1])
    assert s["ttq"].n == 0 and math.isnan(s["ttq"].zeroed[0])
    assert "| qc | 2 | 28.50 ± 0.71 | -2.50 ± 0.71 |" in ablation.to_markdown(rows)
