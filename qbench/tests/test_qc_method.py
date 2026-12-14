"""QC inside the framework: recipe, stages, layer swap and wiring on every model, QC proof and binary inputs after
training, resume across the stage boundary, statistics; the shared block-level distillation terms."""
from __future__ import annotations

import json
import math

import pytest
import torch
from torch import nn

import qc18b.distill
from qbench import config as config_mod
from qbench.config import Config
from qbench.data import get_dataset_spec
from qbench.distill import BlockAttentionTerm, BlockFeatureTerm, Distiller, build_feature_terms
from qbench.engine.run_eval import evaluate_run
from qbench.engine.trainer import Trainer
from qbench.methods import build_method
from qbench.methods.qc import QCConv, qc_layers, qc_proof
from qbench.methods.qc.wiring import wire_binary_inputs
from qbench.models import build_model, get_model_spec
from qbench.tests.test_engine import _assert_same_run, _train_interrupted, _with
from qc18.model import QCResNet18
from qc18b.binact import binarize

MODELS = ["resnet18", "bnext_tiny", "fasternet_t0", "fasternet_t0_bn"]


def _method(model_name: str, epochs: int = 5, *extra: str):  # noqa: ANN202
    cfg = config_mod.resolve(overrides=["method.name=qc", f"model.name={model_name}", "data.name=cifar10",
                                        f"train.epochs={epochs}", *extra])
    return cfg, build_method(cfg, get_model_spec(model_name))


def _prepared(model_name: str, stage: int, device: torch.device, *extra: str):  # noqa: ANN202
    _, method = _method(model_name, 5, *extra)
    model = build_model(model_name, get_dataset_spec("cifar10")).to(device)
    for s in range(stage + 1):
        model = method.prepare(model, s).to(device)
    return method, model


def _conv_inputs(model: nn.Module, x: torch.Tensor) -> dict[str, torch.Tensor]:
    """The input of every QC conv in one forward."""
    seen: dict[str, torch.Tensor] = {}
    handles = [layer.register_forward_pre_hook(lambda m, i, n=name: seen.__setitem__(n, i[0]))
               for name, layer in qc_layers(model)]
    model(x)
    for h in handles:
        h.remove()
    return seen


def test_recipe_and_stages() -> None:
    cfg, method = _method("resnet18")
    assert (cfg.optim.name, cfg.optim.lr, cfg.optim.momentum, cfg.optim.nesterov, cfg.optim.weight_decay) == \
        ("sgd", 0.1, 0.9, True, 5e-4)
    assert (cfg.sched.name, cfg.sched.warmup_epochs, cfg.sched.min_lr) == ("cosine", 2.0, 0.0)
    assert (cfg.distill.enabled, cfg.distill.alpha, cfg.distill.temperature) == (True, 0.5, 4.0)
    p = method.params
    assert (p.b, p.estimator, p.qlr, p.qwd, p.ste, p.ste_scale, p.fp_blocks, p.bn_opt, p.bn_recal_images) == \
        (8, "ste", 1e-2, 0.1, "clip", 0.6, [], "sgd", 10_000)
    assert [(s.name, s.epochs) for s in method.stages()] == [("s8kd", 2), ("bin", 3)]
    assert [s.epochs for s in _method("resnet18", 2)[1].stages()] == [1, 1]
    assert [s.epochs for s in _method("resnet18", 3, "method.params.stage1_fraction=1.0")[1].stages()] == [3]
    with pytest.raises(ValueError):
        _method("resnet18", 1)[1].stages()
    with pytest.raises(ValueError):
        _method("resnet18", 4, "method.params.estimator=hard")


@pytest.mark.parametrize("model_name", MODELS)
def test_layer_swap_is_qc(model_name: str, cuda: torch.device) -> None:
    """Every target conv becomes a QC conv (proof passes), followed by a new BatchNorm only where none reads it."""
    _, method = _method(model_name)
    model = build_model(model_name, get_dataset_spec("cifar10"))
    targets = method.target_layers(model)
    model = method.prepare(model, 0).to(cuda)
    layers = qc_layers(model)
    for _, layer in layers:
        proof = qc_proof(layer)
        assert proof["max_shifts"] <= 2
    units = sorted(n for n in targets if isinstance(model.get_submodule(n), nn.Sequential))
    assert [n for n, _ in layers] == [n + ".0" if n in units else n for n in targets]
    if model_name == "fasternet_t0":  # partial convs, second MLP convs, pre-head conv
        assert len(units) == 27 and all(n.endswith(("partial_conv3", "mlp.3", "avgpool_pre_head.1")) for n in units)
        assert all(isinstance(model.get_submodule(n)[1], nn.BatchNorm2d) for n in units)
        assert {layer.out_channels for _, layer in layers if layer.out_channels != layer.cout} == {10, 20}
    else:
        assert units == []
    y = model(torch.randn(2, 3, 32, 32, device=cuda))
    assert y.shape == (2, 10) and torch.isfinite(y).all()


def test_qc_proof_rejects_non_qc() -> None:
    layer = QCConv(nn.Conv2d(16, 16, 3, 1, 1, bias=False), 8, "ste", 1.0)
    with torch.no_grad():
        layer.v[0, 0] = torch.tensor([1.0, -1, 1, 0, 0, 0, 0, 0])  # three shifts in one block
    with pytest.raises(ValueError, match="shifts > 2"):
        qc_proof(layer)


def test_preact_wiring_with_relu_is_the_same_network(cuda: torch.device) -> None:
    """The source's check: with ReLU in place of BinAct the rewired ResNet-18 computes the stage-1 function."""
    method, model = _prepared("resnet18", 0, cuda)
    model.eval()
    x = torch.randn(4, 3, 32, 32, device=cuda)
    before = model(x)
    wire_binary_inputs(model, method.positions, get_model_spec("resnet18").blocks(model), [], lambda c: nn.ReLU())
    assert torch.equal(before, model(x))


@pytest.mark.parametrize("model_name", MODELS)
def test_every_qc_conv_input_is_binary(model_name: str, cuda: torch.device) -> None:
    method, model = _prepared(model_name, 1, cuda)
    x = torch.randn(4, 3, 32, 32, device=cuda)
    for mode in (True, False):
        model.train(mode)
        inputs = _conv_inputs(model, x)
        assert len(inputs) == len(qc_layers(model))
        for name, v in inputs.items():
            assert bool(((v == 0) | (v == 1)).all()), name
    stats = method.stats(model)
    assert stats["binary_inputs"] == len(qc_layers(model)) and stats["nonbinary_input_frac"] == 0.0
    assert 0 < stats["ones"] < 1 and stats["qc_proof"] == 1.0


@pytest.mark.parametrize("model_name", MODELS)
def test_fp_blocks_keep_full_precision_inputs(model_name: str, cuda: torch.device) -> None:
    method, model = _prepared(model_name, 1, cuda, "method.params.fp_blocks=[1]")
    block = get_model_spec(model_name).blocks(build_model(model_name, get_dataset_spec("cifar10")))[1] + "."
    model.eval()  # the statistics are measured on the deployed (eval-mode) network
    with torch.no_grad():
        inputs = _conv_inputs(model, torch.randn(4, 3, 32, 32, device=cuda))
    fp = {n for n in inputs if n.startswith(block)}
    assert fp and method.stats(model)["binary_inputs"] == len(inputs) - len(fp)
    for name, v in inputs.items():
        assert bool(((v == 0) | (v == 1)).all()) != (name in fp), name


def test_optimizer_groups_and_schedules(cuda: torch.device) -> None:
    """SGD [FP conv / linear weights (decay), rest] + AdamW [theta]; warmup + cosine vs cosine only."""
    cfg, method = _method("resnet18", 4)
    model = build_model("resnet18", get_dataset_spec("cifar10"))
    for s in (0, 1):
        model = method.prepare(model, s).to(cuda)
    stage = method.stages()[1]
    opt = method.build_optimizer(model, stage.optim)
    decay, other, theta = (g["params"] for g in opt.param_groups)
    assert decay == [model.conv1.weight, model.fc.weight]
    assert {id(p) for p in theta} == {id(layer.theta) for _, layer in qc_layers(model)}
    assert len(decay) + len(other) + len(theta) == len(list(model.parameters()))
    assert [type(o).__name__ for o in opt.optimizers] == ["SGD", "AdamW"]
    assert opt.optimizers[1].defaults["weight_decay"] == 0.1 and opt.optimizers[0].defaults["nesterov"]
    sched = method.build_scheduler(opt, stage, 100)  # 2 epochs: warmup int(min(2, 0.2) * 100) = 20 steps
    lrs = []
    for _ in range(200):
        lrs.append([g["lr"] for g in opt.param_groups])
        opt.step()
        sched.step()
    cosine = lambda t: 0.5 * (1 + math.cos(math.pi * t / 200))  # noqa: E731  (over all steps, not shifted)
    assert lrs[0][0] == pytest.approx(0.1 / 20) and lrs[19][0] == pytest.approx(0.1)
    assert lrs[20][0] == pytest.approx(0.1 * cosine(20)) and lrs[20][1] == lrs[20][0]
    assert lrs[0][2] == 1e-2 and lrs[20][2] == pytest.approx(1e-2 * cosine(20))
    adam = _method("resnet18", 4, "method.params.bn_opt=adam")[1].build_optimizer(model, stage.optim)
    assert [type(o).__name__ for o in adam.optimizers] == ["SGD", "Adam", "AdamW"]


@pytest.mark.parametrize("model_name", MODELS)
def test_trained_network_is_qc_with_binary_inputs(model_name: str, synth_cfg: Config, cuda: torch.device) -> None:
    """After both stages: every QC conv passes the proof, every QC-conv input is in {0, 1} (eval), stats logged."""
    cfg = _with(synth_cfg, model={"name": model_name}, method={"name": "qc"},
                optim={"nesterov": True, "lr": 0.05})
    trainer = Trainer(cfg, cuda)
    trainer.fit()
    model = trainer.model.eval()
    for _, layer in qc_layers(model):
        qc_proof(layer)
    with torch.no_grad():
        inputs = _conv_inputs(model, torch.randn(8, 3, 32, 32, device=cuda))
    assert len(inputs) == len(qc_layers(model)) == len(trainer.targets)
    assert all(bool(((v == 0) | (v == 1)).all()) for v in inputs.values())
    records = [json.loads(x) for x in (cfg.run_dir / "metrics.jsonl").read_text().splitlines()]
    assert [r["stage_name"] for r in records] == ["s8kd", "bin"]
    assert all(r["method"]["qc_proof"] == 1.0 and 0 <= r["method"]["flip_rate"] <= 1 for r in records)
    assert "ones" not in records[0]["method"] and records[1]["method"]["nonbinary_input_frac"] == 0.0
    assert json.loads((cfg.run_dir / "summary.json").read_text())["best"]["epoch"] == 1  # binary stage only


def test_interrupted_run_resumes_exactly_across_stages(synth_cfg: Config, cuda: torch.device,
                                                       monkeypatch: pytest.MonkeyPatch) -> None:
    cfg = _with(synth_cfg, method={"name": "qc", "params": {"bn_recal_images": 200}}, optim={"nesterov": True})
    Trainer(_with(cfg, run={"name": "full"}), cuda).fit()
    _train_interrupted(_with(cfg, run={"name": "resumed"}), cuda, 0, monkeypatch)  # crash at the stage boundary
    full = cfg.run_dir.parent / "full"
    _assert_same_run(full, cfg.run_dir.parent / "resumed")
    last = json.loads((full / "metrics.jsonl").read_text().splitlines()[-1])
    assert evaluate_run(full, "val", "last", cuda)["acc1"] == last["val"]["acc1"]


# ---------------------------------------------------------------------------------------------- opt-in experiment knobs
def _knob_run(cfg: Config, device: torch.device, monkeypatch: pytest.MonkeyPatch, name: str, **params):  # noqa: ANN202
    """Train ``cfg`` (2 epochs = one per stage) with method params ``params``; returns the metrics records and, per
    epoch, ``(momentum-carrying parameters at epoch start, theta before, theta after)``."""
    cfg = _with(cfg, method={"name": "qc", "params": {"bn_recal_images": 200, **params}}, optim={"nesterov": True},
                run={"name": name})
    seen: dict[int, tuple] = {}
    original = Trainer._epoch

    def spy(self: Trainer, run, epoch: int) -> None:
        theta = lambda: torch.cat([layer.theta.detach().flatten().clone() for _, layer in qc_layers(self.model)])  # noqa: E731
        before = theta()
        carried = len(self.ctx.optimizer.optimizers[0].state)
        original(self, run, epoch)
        seen[epoch] = (carried, before, theta())

    with monkeypatch.context() as m:  # undone per run: spies must not stack
        m.setattr(Trainer, "_epoch", spy)
        Trainer(cfg, device).fit()
    records = [json.loads(x) for x in (cfg.run_dir / "metrics.jsonl").read_text().splitlines()]
    return records, seen


def test_knob_defaults_are_the_source_recipe() -> None:
    p = _method("resnet18")[1].params
    assert (p.theta_warmup_epochs, p.carry_state, p.freeze_theta_bin, p.bin_qlr_mult, p.diagnostics) == \
        (0.0, False, False, 1.0, False)
    from qc18.train import lr_lambdas
    from qbench.methods.qc.optim import qc_lr_lambdas
    opt = type("Opt", (), {"param_groups": [0, 1, 2]})()
    source, ours = lr_lambdas(40, 7, 2.0), qc_lr_lambdas(opt, 40, 7, 2.0)
    assert all(ours[0](t) == source[0](t) and ours[1](t) == source[0](t) and ours[2](t) == source[1](t) for t in range(0, 280, 3))
    with pytest.raises(ValueError):
        _method("resnet18", 4, "method.params.bin_qlr_mult=-1")


def test_theta_warmup_ramps_theta_lr_each_stage(cuda: torch.device) -> None:
    """K1: theta lr = qlr * (t + 1) / N for the first N = int(warmup * spe) steps of every stage, then the cosine."""
    method, model = _prepared("resnet18", 1, cuda, "method.params.theta_warmup_epochs=0.5")
    for s, epochs in ((0, 2), (1, 3)):  # stages of 5 epochs, 100 steps each; theta warmup 50 steps
        method._stage = s
        opt = method.build_optimizer(model, method.stages()[s].optim)
        sched = method.build_scheduler(opt, method.stages()[s], 100)
        lrs = []
        for _ in range(100):
            lrs.append((opt.param_groups[-1]["lr"], opt.param_groups[0]["lr"]))
            sched.step()
        assert lrs[0][0] == pytest.approx(1e-2 / 50) and lrs[49][0] == pytest.approx(1e-2)
        assert lrs[50][0] == pytest.approx(1e-2 * 0.5 * (1 + math.cos(math.pi * 50 / (100 * epochs))))
        assert lrs[0][1] == pytest.approx(0.1 / (20, 30)[s])  # the main warmup (int(min(2, E / 10) * 100) steps) is untouched


def test_bin_stage_theta_lr_multiplier_and_freeze(cuda: torch.device) -> None:
    """K4 / K3: stage 2's theta lr is scaled by ``bin_qlr_mult`` (0 with ``freeze_theta_bin``); stage 1 is not."""
    for extra, scale in ((("method.params.bin_qlr_mult=0.1",), 0.1), (("method.params.freeze_theta_bin=true",), 0.0),
                         ((), 1.0)):
        method, model = _prepared("resnet18", 1, cuda, *extra)
        for s, expected, epochs in ((0, 1.0, 2), (1, scale, 3)):
            method._stage = s
            opt = method.build_optimizer(model, method.stages()[s].optim)
            sched = method.build_scheduler(opt, method.stages()[s], 100)
            assert opt.param_groups[-1]["lr"] == pytest.approx(1e-2 * expected)
            sched.step()
            assert opt.param_groups[-1]["lr"] == pytest.approx(
                1e-2 * expected * 0.5 * (1 + math.cos(math.pi / (100 * epochs))))


def test_frozen_theta_and_multiplier_in_a_run(synth_cfg: Config, cuda: torch.device,
                                              monkeypatch: pytest.MonkeyPatch) -> None:
    _, base = _knob_run(synth_cfg, cuda, monkeypatch, "base")
    _, frozen = _knob_run(synth_cfg, cuda, monkeypatch, "frozen", freeze_theta_bin=True)
    _, small = _knob_run(synth_cfg, cuda, monkeypatch, "small", bin_qlr_mult=0.01)
    assert not torch.equal(base[1][1], base[1][2])  # default: theta moves in stage 2
    assert torch.equal(frozen[1][1], frozen[1][2])  # frozen: bit-identical through the whole stage
    assert torch.equal(frozen[0][1], base[0][1]) and torch.equal(frozen[1][1], base[1][1])  # stage 1 untouched
    d_small, d_base = (r[1][2] - r[1][1] for r in (small, base))
    assert 0 < float(d_small.norm()) < 0.5 * float(d_base.norm())


def test_carry_state_keeps_moments_and_continues_the_schedule(synth_cfg: Config, cuda: torch.device,
                                                              monkeypatch: pytest.MonkeyPatch) -> None:
    rec0, base = _knob_run(synth_cfg, cuda, monkeypatch, "base")
    rec1, carry = _knob_run(synth_cfg, cuda, monkeypatch, "carry", carry_state=True)
    assert base[1][0] == 0 and carry[1][0] > 0  # SGD momentum buffers exist at the first step of stage 2 only if carried
    assert rec0[0]["lr_start"] == rec1[0]["lr_start"] == pytest.approx(0.05)
    assert rec0[1]["lr_start"] == pytest.approx(0.05)  # a fresh schedule restarts at the peak lr
    assert rec1[1]["lr_start"] == pytest.approx(0.05 * 0.5)  # continued: halfway through the one cosine


def test_diagnostics_are_off_by_default_and_exact_when_on(synth_cfg: Config, cuda: torch.device,
                                                          monkeypatch: pytest.MonkeyPatch) -> None:
    off, _ = _knob_run(synth_cfg, cuda, monkeypatch, "off")
    on, _ = _knob_run(synth_cfg, cuda, monkeypatch, "on", diagnostics=True)
    assert [r["epoch"] for r in off] == [0, 1] and not any(k.startswith("diag/") for r in off for k in r["method"])
    assert [r["epoch"] for r in on] == [-1, 0, 1]  # the initial evaluation is logged first
    first = on[0]
    assert first["method"]["diag/cos_to_init"] == pytest.approx(1.0, abs=1e-12) and first["method"]["diag/theta_norm"] > 0
    assert 0 <= first["val"]["acc1"] <= 100 and math.isfinite(first["val"]["loss"])
    assert all(-1 <= r["method"]["diag/cos_to_init"] < 1 for r in on[1:])
    assert on[1]["method"]["diag/theta_norm"] != first["method"]["diag/theta_norm"]
    for a, b in zip(off, on[1:]):  # the diagnostics do not change training
        assert a["train"] == b["train"] and a["val"] == b["val"]
    from qbench.results.rundir import RunDir
    assert [r["epoch"] for r in RunDir(synth_cfg.run_dir.parent / "on").records()] == [0, 1]
    assert RunDir(synth_cfg.run_dir.parent / "on").is_finished(2)


def test_knob_run_resumes_exactly(synth_cfg: Config, cuda: torch.device, monkeypatch: pytest.MonkeyPatch) -> None:
    """Diagnostics (the initial weights travel in the checkpoint), theta warmup and the stage-2 multiplier survive a
    resume at the stage boundary.  (``carry_state`` does not: the boundary checkpoint holds stage 1's optimiser, which
    the resumed run does not hand to stage 2.)"""
    params = {"bn_recal_images": 200, "diagnostics": True, "theta_warmup_epochs": 0.5, "bin_qlr_mult": 0.5}
    cfg = _with(synth_cfg, method={"name": "qc", "params": params}, optim={"nesterov": True})
    Trainer(_with(cfg, run={"name": "full"}), cuda).fit()
    _train_interrupted(_with(cfg, run={"name": "resumed"}), cuda, 0, monkeypatch)
    _assert_same_run(cfg.run_dir.parent / "full", cfg.run_dir.parent / "resumed")


# ---------------------------------------------------------------------------------------------- distillation terms
def test_block_terms_match_qc18b_distill(cuda: torch.device) -> None:
    """Feature (--fkd) and attention (--atkd) terms equal qc18b.distill's on the same student / teacher."""
    torch.manual_seed(0)
    student = binarize(QCResNet18("signed", 8, num_classes=10).to(cuda), compile=False, preact=1)
    teacher = binarize(QCResNet18("signed", 8, num_classes=10).to(cuda), compile=False, act=False, preact=1)
    qc18b.distill.attach(student, teacher, fkd=0.7, compile=False, atkd=1.0)
    blocks = [f"blocks.{i}" for i in range(8)]
    ours = [BlockFeatureTerm(0.7, blocks), BlockAttentionTerm(1.0, blocks)]
    for term in ours:
        term.attach(student, teacher)
    student.train()
    student._aux_on = True
    _, lf, _, la, _ = student._net(torch.randn(8, 3, 32, 32, device=cuda))
    student._aux_on = False
    feat_pairs = ours[0].pairs()
    att_pairs = ours[1].pairs()
    assert torch.equal(ours[0].weight * ours[0].loss(feat_pairs), lf)
    assert torch.equal(ours[1].loss(att_pairs), la)


def test_distiller_with_block_terms(cuda: torch.device) -> None:
    cfg = config_mod.resolve(overrides=["distill.enabled=true", "distill.feature_weight=1.0",
                                        "distill.attention_weight=2.0"])
    spec = get_model_spec("resnet18")
    student = build_model("resnet18", get_dataset_spec("cifar10")).to(cuda)
    teacher = build_model("resnet18", get_dataset_spec("cifar10")).to(cuda).eval()
    terms = build_feature_terms(cfg.distill, spec, student)
    assert [t.name for t in terms] == ["feat", "att"] and terms[0].blocks == spec.blocks(student)
    distiller = Distiller(cfg.distill, teacher, terms)
    distiller.attach(student)
    x, y = torch.randn(4, 3, 32, 32, device=cuda), torch.randint(0, 10, (4,), device=cuda)
    losses = distiller.losses(x, student(x), y)
    assert set(losses) == {"ce", "kd", "feat", "att"} and all(torch.isfinite(v) for v in losses.values())
    sum(losses.values()).backward()
    with pytest.raises(ValueError):
        build_feature_terms(config_mod.resolve(overrides=["distill.feature_weight=1.0"]).distill, spec, student)
