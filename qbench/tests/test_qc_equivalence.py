"""QC method vs this repository's originals (qc18 / qc18b): conv, binary activations, the full training update.

The reference side uses only the original code: ``qc18.model.QCResNet18`` + ``qc18b.binact.binarize`` (``--preact 1``),
``qc18.train.make_optimizers`` / ``train_loss`` / ``recal_bn`` (the trainer's own functions) with the final flags of
``qc18b/final.sh`` / ``final_bin.sh``.  Our side is the benchmark's model (torchvision ResNet-18, small-input form) with
``method.name=qc`` and ``quantize_first=true`` (the source's stem conv is QC too), driven like the engine does.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import subprocess
import sys
from pathlib import Path

import pytest
import torch
import torch.nn.functional as F
from torch import nn

import qc18.train
from qbench import config as config_mod
from qbench.config import REPO_ROOT, Config
from qbench.data import get_dataset_spec
from qbench.distill import Distiller
from qbench.methods import build_method
from qbench.methods.qc import QCConv, qc_layers
from qbench.methods.qc.method import QCMethod, recalibrate_bn
from qbench.models import build_model, get_model_spec
from qc18.data import prep, split
from qc18.model import QCResNet18
from qc18.qcconv import QCConv2d
from qc18b.binact import BinAct, binarize

REFACTOR_BASE = "9422175"  # last commit before qc18/train.py's make_optimizers / train_loss / lr_lambdas extraction
FINAL = dict(mode="signed", b=8, estimator="ste", qopt="adam", qwd=0.1, qlr=1e-2, lr=0.1, wd=5e-4, warmup=2.0,
             relax="none", kd=0.5, kd_t=4.0)  # qc18b/final.sh s8kd + final_bin.sh (qc18.train defaults otherwise)


@pytest.fixture(autouse=True)
def deterministic_cudnn(monkeypatch: pytest.MonkeyPatch) -> None:
    """Deterministic cuDNN kernels: both sides then compute every conv gradient the same way."""
    monkeypatch.setattr(torch.backends.cudnn, "deterministic", True)
    monkeypatch.setattr(torch.backends.cudnn, "benchmark", False)


# ---------------------------------------------------------------------------------------------- name mapping
def _ours(name: str) -> str:
    """qc18 QCResNet18 parameter / buffer name -> the benchmark ResNet-18's (after QC's stage-2 wiring)."""
    parts = name.split(".")
    if parts[0] == "stem":
        return {"conv": "conv1", "bn": "bn1"}[parts[1]] + "." + ".".join(parts[2:])
    if parts[0] == "blocks":
        i = int(parts[1])
        prefix = f"layer{i // 2 + 1}.{i % 2}"
        sub = {"c1.conv": "conv1", "c1.bn": "bn1", "c2.conv": "conv2", "c2.bn": "bn2", "sc.conv": "downsample.0",
               "sc.bn": "downsample.1"}.get(".".join(parts[2:4]))
        rest = parts[4:] if sub else parts[3:]
        return ".".join([prefix, sub or parts[2], *rest])
    return name


def _copy_into(ours: nn.Module, ref: nn.Module) -> None:
    """Load every reference tensor into its counterpart (the two state dicts have the same tensors)."""
    state = {_ours(k): v for k, v in ref.state_dict().items()}
    missing, unexpected = ours.load_state_dict(state, strict=False)
    assert not unexpected and not missing, (missing, unexpected)


def _cfg(epochs: int, *extra: str) -> Config:
    return config_mod.resolve(overrides=["method.name=qc", "model.name=resnet18", "data.name=cifar10",
                                         f"train.epochs={epochs}", "method.quantize_first=true", *extra])


def _ours_model(method: QCMethod, stage: int, device: torch.device) -> nn.Module:
    model = build_model("resnet18", get_dataset_spec("cifar10"))
    for s in range(stage + 1):
        model = method.prepare(model, s)
    return model.to(device)


def _ref_model(stage: int, device: torch.device) -> nn.Module:
    model = QCResNet18("signed", 8, "ste", 1.0, num_classes=10).to(device)
    if stage == 1:
        model = binarize(model, "clip", 1.0, compile=False, act=True, k=0.6, preact=1)
        with torch.no_grad():  # nonzero thresholds, so that their placement matters
            for m in model.modules():
                if isinstance(m, BinAct):
                    m.t.uniform_(-0.5, 0.5)
    return model


def _pairs(ours: nn.Module, ref: nn.Module) -> list[tuple[str, torch.Tensor, torch.Tensor]]:
    mine = dict(ours.named_parameters())
    return [(n, p, mine[_ours(n)]) for n, p in ref.named_parameters()]


# ---------------------------------------------------------------------------------------------- refactor proof
def _load_base_train(tmp: Path) -> object:
    """``qc18/train.py`` as of :data:`REFACTOR_BASE`, imported as a module of the ``qc18`` package."""
    source = subprocess.run(["git", "-C", str(REPO_ROOT), "show", f"{REFACTOR_BASE}:qc18/train.py"],
                            capture_output=True, text=True)
    if source.returncode:
        pytest.skip(f"git history with {REFACTOR_BASE} not available")
    path = tmp / "src" / "qc18" / "train.py"  # its REPO (two levels up) must not contain the run directories
    path.parent.mkdir(parents=True)
    path.write_text(source.stdout)
    spec = importlib.util.spec_from_file_location("qc18._train_base", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _run_main(module: object, out: Path, args: list[str], monkeypatch: pytest.MonkeyPatch) -> dict:
    def tiny_split(dev: str):  # noqa: ANN202
        (xtr, ytr), (xva, yva) = split(dev)
        return (xtr[:640], ytr[:640]), (xva[:256], yva[:256])

    with monkeypatch.context() as m:
        m.setattr(module, "split", tiny_split)
        m.setattr(sys, "argv", ["train", *args, "--out", str(out), "--compile", "0", "--recal", "256"])
        module.main()
    return {k: torch.load(out / f"{k}.pt", map_location="cpu") for k in ("best", "last")}


@pytest.mark.parametrize("args", [["--mode", "signed", "--b", "8", "--estimator", "ste", "--qwd", "0.1"],
                                  ["--mode", "dense"]], ids=["s8", "dense"])
def test_qc18_train_refactor_is_code_motion(args: list[str], tmp_path: Path, cuda: torch.device,
                                            monkeypatch: pytest.MonkeyPatch) -> None:
    """qc18/train.py before / after the extraction train bit-identically (2 epochs, KD from a dense teacher)."""
    base = _load_base_train(tmp_path)
    teacher = tmp_path / "teacher.pt"
    torch.manual_seed(1)
    torch.save({"args": {"mode": "dense"}, "state": QCResNet18("dense").state_dict(), "val": 0.0}, teacher)
    common = [*args, "--epochs", "2", "--bs", "128", "--kd", "0.5", "--kd-t", "4", "--teacher", str(teacher)]
    runs = [_run_main(mod, tmp_path / tag, common, monkeypatch) for tag, mod in (("base", base), ("new", qc18.train))]
    for ckpt in ("best", "last"):
        a, b = runs[0][ckpt], runs[1][ckpt]
        assert a["epoch"] == b["epoch"] and a["val"] == b["val"]
        for k, v in a["state"].items():
            assert torch.equal(v, b["state"][k]), (ckpt, k)
    strip = lambda h: [{k: v for k, v in e.items() if not k.startswith("sec")} for e in h]  # noqa: E731
    hist = [json.loads((tmp_path / tag / "metrics.json").read_text())["history"] for tag in ("base", "new")]
    assert strip(hist[0]) == strip(hist[1])


# ---------------------------------------------------------------------------------------------- layers
@pytest.mark.parametrize("cin, cout, k, stride", [(64, 128, 3, 2), (3, 64, 3, 1), (64, 128, 1, 2), (10, 10, 3, 1)])
def test_qc_conv_matches_qcconv2d(cin: int, cout: int, k: int, stride: int) -> None:
    """Init (= the source projection of the FP weight), hard coefficients, forward and gradients equal QCConv2d's."""
    torch.manual_seed(0)
    conv = nn.Conv2d(cin, cout, k, stride, k // 2, bias=False)
    ours = QCConv(conv, 8, "ste", 1.0)
    rows = -(-cout // 8) * 8
    ref = QCConv2d(cin, rows, k, stride, k // 2, mode="signed", b=8, estimator="ste")
    theta = QCConv2d.circulant_projection(F.pad(conv.weight.detach(), (0, 0, 0, 0, 0, 0, 0, rows - cout)), 8)
    assert torch.equal(ours.theta, theta / theta.std())
    with torch.no_grad():
        ref.theta.copy_(ours.theta)
        ref.refresh()
    assert torch.equal(ours.v, ref.v)
    x = torch.randn(4, cin, 16, 16, requires_grad=True)
    for training in (True, False):
        ours.train(training), ref.train(training)
        xa, xb = x.detach().clone().requires_grad_(), x.detach().clone().requires_grad_()
        ya, yb = ours(xa), ref(xb)[:, :cout]
        assert torch.equal(ya, yb)
        g = torch.randn_like(ya)
        (ya * g).sum().backward()
        (yb * g).sum().backward()
        assert torch.equal(xa.grad, xb.grad)
        if training:
            assert torch.equal(ours.theta.grad, ref.theta.grad)
        ours.zero_grad(), ref.zero_grad()


def test_binary_wiring_matches_qc18b(cuda: torch.device) -> None:
    """Stage-2 network = qc18b's pre-activation binarized ResNet-18: logits, every BinAct output (in {0, 1}), and the
    gradients of the thresholds, latents and BatchNorm parameters."""
    torch.manual_seed(0)
    ref = _ref_model(1, cuda)
    method = build_method(_cfg(4), get_model_spec("resnet18"))
    ours = _ours_model(method, 1, cuda)
    _copy_into(ours, ref)
    outs: dict[str, list[torch.Tensor]] = {"ref": [], "ours": []}
    for tag, model in (("ref", ref), ("ours", ours)):
        for m in model.modules():
            if isinstance(m, BinAct):
                m.register_forward_hook(lambda mod, i, o, tag=tag: outs[tag].append(o))
    x, y = torch.randn(8, 3, 32, 32, device=cuda), torch.randint(0, 10, (8,), device=cuda)
    la, lb = ref(x), ours(x)
    assert torch.equal(la, lb)
    assert len(outs["ref"]) == len(outs["ours"]) == 16
    for a, b in zip(outs["ref"], outs["ours"]):
        assert torch.equal(a, b) and bool(((a == 0) | (a == 1)).all())
    F.cross_entropy(la, y).backward()
    F.cross_entropy(lb, y).backward()
    for name, p, q in _pairs(ours, ref):
        assert torch.equal(p.grad, q.grad), name


# ---------------------------------------------------------------------------------------------- full update
def _ref_teacher(device: torch.device) -> nn.Module:
    torch.manual_seed(5)
    return QCResNet18("dense", num_classes=10).to(device).eval().requires_grad_(False)


def _ours_teacher(ref_teacher: nn.Module, device: torch.device) -> nn.Module:
    teacher = build_model("resnet18", get_dataset_spec("cifar10"))
    teacher.load_state_dict({_ours(k): v for k, v in ref_teacher.state_dict().items()})
    return teacher.to(device).eval().requires_grad_(False)


@pytest.mark.parametrize("stage", [0, 1], ids=["s8kd", "bin"])
@pytest.mark.parametrize("amp", [False, True], ids=["fp32", "bf16"])
def test_full_update_matches_qc18_trainer(stage: int, amp: bool, cuda: torch.device) -> None:
    """4 steps (warmup -> cosine) of the whole update: forward, KD loss, backward, SGD + AdamW, LR schedules."""
    epochs, spe = 2, 10  # warmup int(min(2, 2 / 10) * 10) = 2 steps, then the cosine
    torch.manual_seed(0)
    ref = _ref_model(stage, cuda)
    a = argparse.Namespace(**FINAL, epochs=epochs)
    opts, scheds, _ = qc18.train.make_optimizers(ref, a, spe)
    ref_teacher = _ref_teacher(cuda)

    cfg = _cfg(2 * epochs)
    method = build_method(cfg, get_model_spec("resnet18"))
    ours = _ours_model(method, stage, cuda)
    _copy_into(ours, ref)
    distiller = Distiller(cfg.distill, _ours_teacher(ref_teacher, cuda))
    st = method.stages()[stage]
    assert (st.epochs, st.optim.lr, st.optim.weight_decay, st.optim.nesterov, st.sched.warmup_epochs) == \
        (epochs, a.lr, a.wd, True, a.warmup)
    optimizer = method.build_optimizer(ours, st.optim)
    scheduler = method.build_scheduler(optimizer, st, spe)

    ac = lambda: torch.autocast("cuda", torch.bfloat16, enabled=amp)  # noqa: E731
    gen = torch.Generator(device=cuda).manual_seed(3)
    for step in range(4):
        x = torch.randn(16, 3, 32, 32, device=cuda, generator=gen)
        y = torch.randint(0, 10, (16,), device=cuda, generator=gen)
        with ac():
            out = ref(x)
            with torch.no_grad():
                tout = ref_teacher(x)
        loss_ref = qc18.train.train_loss(out, y, tout, a.kd, a.kd_t)
        for o in opts:
            o.zero_grad(set_to_none=True)
        loss_ref.backward()
        for o, s in zip(opts, scheds):
            o.step()
            s.step()

        with ac():
            logits = ours(x)
            loss = sum(distiller.losses(x, logits, y).values())
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        optimizer.step()
        scheduler.step()

        assert torch.equal(out, logits), step
        assert torch.equal(loss_ref, loss), step
        assert [g["lr"] for o in opts for g in o.param_groups] == [g["lr"] for g in optimizer.param_groups], step
        for name, p, q in _pairs(ours, ref):
            assert torch.equal(p.grad, q.grad) and torch.equal(p, q), (step, name)
    ref.refresh()
    for layer in [m for _, m in qc_layers(ours)]:
        layer.refresh()
    for k, v in ref.state_dict().items():
        assert torch.equal(v, ours.state_dict()[_ours(k)]), k


def test_bn_recalibration_matches_recal_bn(cuda: torch.device) -> None:
    """End-of-epoch BatchNorm recalibration equals qc18.train.recal_bn on the same images (batches of 500)."""
    torch.manual_seed(0)
    ref = _ref_model(1, cuda)
    method = build_method(_cfg(4), get_model_spec("resnet18"))
    ours = _ours_model(method, 1, cuda)
    _copy_into(ours, ref)
    images = torch.randint(0, 256, (1000, 32, 32, 3), dtype=torch.uint8, device=cuda)
    qc18.train.recal_bn(ref, images)
    recalibrate_bn(ours, (prep(images[i:i + 500]) for i in range(0, 1000, 500)))
    for k, v in ref.state_dict().items():
        assert torch.equal(v, ours.state_dict()[_ours(k)]), k
