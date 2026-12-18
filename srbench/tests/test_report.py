"""Report aggregation (mean / sd / n, refusal of unfinished runs, seed discovery) and the efficiency counts of a tiny model."""
import json
import math

import pytest
import torch

from srbench.data import TEST_SETS
from srbench.efficiency import arm_efficiency, build_arm, layer_costs, prepare_arm
from srbench.model import PlainUSR
from srbench.report import (IncompleteRun, METRICS, aggregate, find_runs, load_run, seed_count_flags, to_latex,
                            to_markdown, write_report)

BICUBIC = {s: {"psnr_y": 20.0, "ssim_y": 0.5} for s in TEST_SETS}


def _write(root, name, arm, seed, psnr, drop=None, iters=10):
    d = root / name
    d.mkdir(parents=True)
    res = {s: {"psnr_y": psnr + i, "ssim_y": 0.5 + i / 100} for i, s in enumerate(TEST_SETS)}
    if drop:
        del res[drop]
    (d / "summary.json").write_text(json.dumps({"method": arm, "seed": seed, "iters": iters, "results": res}))
    return d


def test_mean_sd_n_over_seeds_discovered_from_summaries(tmp_path):
    _write(tmp_path / "a", "fp", "fp", 1, 30.0)
    _write(tmp_path / "b", "whatever", "fp", 2, 32.0)         # seed and arm come from summary.json, not the path
    _write(tmp_path / "a", "qc", "qc", 1, 29.0)
    runs = find_runs([tmp_path / "a", tmp_path / "b"])
    rows = {r.name: r for r in aggregate(runs, "psnr_y", BICUBIC)}
    assert rows["fp"].n == 2 and rows["fp"].mean["Set5"] == pytest.approx(31.0)
    assert rows["fp"].sd["Set5"] == pytest.approx(math.sqrt(2.0))          # sample sd, n - 1
    assert rows["qc"].n == 1 and math.isnan(rows["qc"].sd["Set5"])
    assert rows["ttq"].n == 0 and math.isnan(rows["ttq"].mean["Set5"])
    assert rows["bicubic"].n is None and rows["bicubic"].mean["Set14"] == 20.0
    flags = seed_count_flags(list(rows.values()))
    assert any(f.startswith("qc: n=1") for f in flags) and any(f.startswith("ttq: no finished run") for f in flags)
    assert not any(f.startswith("fp") for f in flags)


def test_unfinished_run_is_refused(tmp_path):
    _write(tmp_path, "fp", "fp", 1, 30.0, drop="Urban100")
    with pytest.raises(IncompleteRun, match="Urban100"):
        load_run(tmp_path / "fp")
    with pytest.raises(IncompleteRun):
        find_runs([tmp_path])
    (tmp_path / "qc").mkdir()
    with pytest.raises(IncompleteRun, match="no summary.json"):
        load_run(tmp_path / "qc")


def test_directories_without_summary_pass_only_when_allowed(tmp_path):
    _write(tmp_path, "fp", "fp", 1, 30.0)
    (tmp_path / "qc").mkdir()
    with pytest.raises(IncompleteRun):
        find_runs([tmp_path])
    pending = []
    runs = find_runs([tmp_path], allow_unfinished=True, pending=pending)
    assert [r.arm for r in runs] == ["fp"] and pending == [tmp_path / "qc"]


def test_duplicate_arm_and_seed_is_an_error(tmp_path):
    _write(tmp_path / "a", "fp", "fp", 1, 30.0)
    _write(tmp_path / "b", "fp", "fp", 1, 31.0)
    with pytest.raises(ValueError, match="twice"):
        find_runs([tmp_path / "a", tmp_path / "b"])


def test_outputs(tmp_path):
    _write(tmp_path / "r", "fp", "fp", 1, 30.0)
    _write(tmp_path / "r", "ema_pttq", "ema_pttq", 1, 29.0)
    runs = find_runs([tmp_path / "r"])
    rows = aggregate(runs, "ssim_y", BICUBIC)
    assert "0.5000" in to_markdown(rows, "ssim_y")
    tex = to_latex(rows, "psnr_y")
    assert "\\toprule" in tex and "\\midrule" in tex and "\\bottomrule" in tex and "ema\\_pttq" in tex
    text = write_report(runs, tmp_path / "out", BICUBIC, [])
    assert "WARNING" in text                                   # arms without a run
    for metric in METRICS:
        assert all((tmp_path / "out" / f"{metric}.{e}").exists() for e in ("md", "csv", "tex"))
    assert (tmp_path / "out" / "runs.csv").read_text().count("\n") == 3


# --- efficiency on a tiny PlainUSR (every channel count a multiple of the QC block size 8) -----------------------------
HW = (32, 32)


def _tiny():
    return PlainUSR(n_feat=8, im_feat=(8, 8, 8), attn_feat=8)


def _arm(arm):
    """The arm's tiny model with its own prepared weights as the 'trained' state."""
    return build_arm(arm, prepare_arm(arm, _tiny()).state_dict(), _tiny())


def test_fp_counts_dense_macs_and_32_bit_weights():
    model = _arm("fp")
    layers, edge = layer_costs("fp", model, HW)
    assert len(layers) == 25
    first = layers[0]
    assert first.name == "block1.body.0" and first.hw == 32 * 32
    assert first.ops["fp_mac"] == 32 * 32 * 8 * 8 * 3 * 3 and first.weight_bits == 32 * 8 * 8 * 9
    assert edge["macs"] == 32 * 32 * (11 * 3 * 9 + 48 * 11 * 9)


def test_ternary_counts_nonzero_additions_and_two_bit_codes():
    model = _arm("ttq")
    layer = model.get_submodule("block1.body.0")[0]
    kernel = torch.zeros_like(layer.inner.weight)
    kernel[:, 0, 0, 0] = 1.0                                   # one weight per row: no addition needed
    kernel[0, 1, 1, 1] = -0.5                                  # row 0 has two: one addition
    layer.inner.weight.data = kernel
    row = arm_efficiency("ttq", model, "t", hw=HW)
    first = layer_costs("ttq", model, HW)[0][0]
    assert first.ops["ternary_addsub"] == 32 * 32 * 1 and first.weight_bits == 2 * kernel.numel()
    assert row["fp_mac"] == 0 and row["act_bits"] == [32] and row["ternary_addsub"] > 0
    assert row["size_kb_alt"] < row["size_kb"]                 # log2(3) < 2 bits per weight


def test_qc_block_index_bits_and_binary_activations():
    model = _arm("qc")
    layers, _ = layer_costs("qc", model, HW)
    assert layers[0].weight_bits == 9 * 8 and layers[0].act_bits == 1       # 8x72 matrix = 9 blocks of ceil(log2 129) = 8 bits
    one = next(l for l in layers if l.k == 1)
    assert one.weight_bits == 8                                             # a 1x1 conv: one block
    assert arm_efficiency("qc", model, "t", hw=HW)["qc_add_bitact"] > 0
    assert arm_efficiency("qc_a32", _arm("qc_a32"), "t", hw=HW)["act_bits"] == [32]


def test_binary_arms_one_bit_per_weight_and_binary_inputs():
    for arm in ("cyclebnn", "esbnn"):
        row = arm_efficiency(arm, _arm(arm), "t", hw=HW)
        assert row["act_bits"] == [1] and row["xnor_popcount"] > 0 and row["fp_mac"] == 0
        assert row["body_weight_kb"] * 8 * 1024 == row["body_weights"]


def test_qc_alternative_size_is_ten_bits_per_block():
    layers, _ = layer_costs("qc", _arm("qc"), HW)
    assert layers[0].weight_bits_alt == 9 * 10                 # 2 slots x (valid + 3 shift bits + sign)
    one = next(l for l in layers if l.k == 1)
    assert one.weight_bits_alt == 10


def test_unknown_arm_is_refused(tmp_path):
    d = _write(tmp_path, "x", "fp", 1, 30.0)
    s = json.loads((d / "summary.json").read_text())
    s["method"] = "not_an_arm"
    (d / "summary.json").write_text(json.dumps(s))
    with pytest.raises(IncompleteRun, match="not_an_arm"):
        load_run(d)


@pytest.mark.parametrize("bad", [float("nan"), float("inf"), None])
def test_non_finite_value_is_refused(tmp_path, bad):
    d = _write(tmp_path, "fp", "fp", 1, 30.0)
    s = json.loads((d / "summary.json").read_text())
    s["results"]["Set14"]["ssim_y"] = bad
    (d / "summary.json").write_text(json.dumps(s))
    with pytest.raises(IncompleteRun, match="Set14"):
        load_run(d)


def test_main_writes_every_file(tmp_path, monkeypatch, capsys):
    from srbench import report
    _write(tmp_path / "r", "fp", "fp", 1, 30.0)
    _write(tmp_path / "r", "qc", "qc", 2, 29.0)
    (tmp_path / "r" / "ttq").mkdir()
    out = tmp_path / "out"
    argv = ["srbench.report", str(tmp_path / "r"), "--out", str(out), "--no-efficiency", "--no-bicubic"]
    monkeypatch.setattr("sys.argv", argv)
    with pytest.raises(IncompleteRun):                         # a run directory without summary.json
        report.main()
    monkeypatch.setattr("sys.argv", argv + ["--allow-unfinished"])
    assert report.main() == 0
    assert "pending (no summary.json)" in (out / "report.md").read_text()
    assert (out / "psnr_y.tex").exists() and (out / "runs.csv").exists()


def test_efficiency_refuses_untrained_arms_and_pending_rows_have_no_numbers(tmp_path):
    from srbench.efficiency import efficiency_table, to_markdown as eff_markdown, weights_header
    _write(tmp_path, "fp", "fp", 1, 30.0)                      # a finished summary but no final.pt
    with pytest.raises(FileNotFoundError, match="final.pt"):
        efficiency_table([tmp_path], arms=("fp",))
    rows = efficiency_table([tmp_path], arms=("fp",), allow_unfinished=True)
    assert rows == [{"arm": "fp", "weights": "pending"}]
    assert weights_header(rows) == "weights (final.pt of): fp pending"
    assert "pending" in eff_markdown(rows)


@pytest.mark.skipif(not torch.cuda.is_available(), reason="CycleBNN's vendored quantizer calls .cuda()")
def test_cyclebnn_efficiency_with_trained_precision():
    """A trained CycleBNN state carries non-zero ``num_bits`` buffers; the vendored quantizer (``.cuda()`` on its
    minimum scale) then runs in the eval forward and in ``binarized_weight``, so the model must be built on CUDA."""
    state = prepare_arm("cyclebnn", _tiny()).state_dict()
    for k in state:
        if k.endswith("num_bits"):
            state[k] = torch.tensor(4.0)
    row = arm_efficiency("cyclebnn", build_arm("cyclebnn", state, _tiny()), "t", hw=HW)
    assert row["act_bits"] == [1] and row["xnor_popcount"] > 0
