"""Qualitative figures: panel count and labels, skipped arms are warned about, the automatic crop is deterministic and
picks the window where two outputs differ most, and the labelled numbers equal the evaluation path's."""
import json

import numpy as np
import pytest
import torch

from srbench import figure
from srbench.data import TEST_SETS
from srbench.efficiency import prepare_arm
from srbench.evaluate import evaluate, upscale
from srbench.metrics import y_metrics

DEV = torch.device("cpu")


def _run(root, arm, seed=1, final=True):
    d = root / arm
    d.mkdir(parents=True)
    res = {s: {"psnr_y": 30.0, "ssim_y": 0.9} for s in TEST_SETS}
    (d / "summary.json").write_text(json.dumps({"method": arm, "seed": seed, "iters": 1, "results": res}))
    if final:
        torch.manual_seed(len(arm))                      # untrained tiny-input models: structure only, never results
        torch.save(prepare_arm(arm).state_dict(), d / "final.pt")


def _item(seed=0, lr_hw=(24, 24)):
    rng = np.random.default_rng(seed)
    lr = rng.integers(0, 256, (*lr_hw, 3), dtype=np.uint8)
    hr = rng.integers(0, 256, (lr_hw[0] * 4, lr_hw[1] * 4, 3), dtype=np.uint8)
    return "img", lr, hr


@pytest.fixture(scope="module")
def runs(tmp_path_factory):
    root = tmp_path_factory.mktemp("runs")
    _run(root, "fp")
    _run(root, "qc")
    _run(root, "ttq", final=False)                       # summary without weights
    _run(root, "attq", seed=2)                           # wrong seed
    return root


def test_missing_arms_are_skipped_with_a_warning(runs, capsys):
    models = figure.arm_models([runs], DEV)
    assert list(models) == ["fp", "qc"]
    out = capsys.readouterr().out
    for arm in ("ttq", "attq", "pttq", "ema_pttq", "esbnn", "cyclebnn", "qc_a32"):
        assert f"WARNING skipping {arm}:" in out
    assert "WARNING skipping fp:" not in out and "WARNING skipping qc:" not in out


def test_grid_has_one_panel_per_output_with_labels(runs):
    models = figure.arm_models([runs], DEV)
    item = _item()
    fig, crop = figure.make_figure("Set5", "img", item, models, DEV, (8, 4, 32, 40), 32, 16)
    assert crop == (8, 4, 32, 40)
    axes = fig.axes
    assert len(axes) == 1 + 1 + 1 + len(models)           # thumbnail, HR, bicubic, arms
    titles = [a.get_title() for a in axes]
    assert titles[1] == "HR" and titles[2].startswith("bicubic\n") and titles[3].startswith("fp\n") and titles[4].startswith("qc\n")
    _, lr, hr = item
    p, s = evaluate(models["fp"], {"img": [item]}, DEV)["img"]
    assert titles[3] == f"fp\n{p:.2f} dB / {s:.4f}"
    from srbench.evaluate import bicubic_upscale
    bp, bs = y_metrics(bicubic_upscale(lr), hr, 4)
    assert titles[2] == f"bicubic\n{bp:.2f} dB / {bs:.4f}"
    assert [im.get_array().shape[:2] for a in axes[1:] for im in a.images] == [(40, 32)] * 4
    assert len(axes[0].patches) == 1                       # the crop box on the thumbnail


def test_upscale_is_the_evaluation_output(runs):
    model = figure.arm_models([runs], DEV)["fp"]
    item = _item(1)
    sr = upscale(model, item[1], DEV)
    assert sr.shape == item[2].shape and sr.dtype == np.uint8
    assert y_metrics(sr, item[2], 4) == pytest.approx(evaluate(model, {"img": [item]}, DEV)["img"])


def test_spread_crop_finds_the_window_where_outputs_differ_and_is_deterministic():
    rng = np.random.default_rng(0)
    hr = rng.integers(0, 256, (96, 128, 3), dtype=np.uint8)
    a = hr.copy()
    b = hr.copy()
    b[32:64, 64:96] = 255 - b[32:64, 64:96]                # only b is wrong, only here
    crop = figure.spread_crop(a, b, hr, 32, 16)
    assert crop == (64, 32, 32, 32)
    assert figure.spread_crop(a, b, hr, 32, 16) == crop
    assert figure.spread_crop(b, a, hr, 32, 16) == crop    # the spread is symmetric


def test_auto_crop_needs_both_compared_arms(runs):
    only_fp = {"fp": figure.arm_models([runs], DEV)["fp"]}
    with pytest.raises(RuntimeError, match="qc"):
        figure.make_figure("Set5", "img", _item(), only_fp, DEV, None, 32, 16)


def test_auto_crop_stated_and_reproducible(runs, capsys):
    models = figure.arm_models([runs], DEV)
    capsys.readouterr()
    crops = [figure.make_figure("Set5", "img", _item(), models, DEV, None, 32, 16)[1] for _ in range(2)]
    assert crops[0] == crops[1]
    assert capsys.readouterr().out.count("auto-crop x=") == 2


def test_crop_and_image_spec_validation():
    with pytest.raises(ValueError):
        figure.crop_image(np.zeros((10, 10, 3), np.uint8), (5, 5, 10, 10))
    assert figure.parse_image("Urban100:img_004") == ("Urban100", "img_004")
    with pytest.raises(ValueError):
        figure.parse_image("img_004")
