"""Every benchmark arm on PlainUSR-M: it converts exactly the 25 body convs, runs forward, and one training step."""
import copy

import pytest
import torch
from torch import nn

from qbench.methods.base import StepOutput, TrainContext
from srbench.methods import (ARMS, SRESBNN, SRQC, body_layer_count, build_sr_method, ls_scale, make_config,
                             sr_spec, stabilize_softpool)
from srbench.model import PlainUSR, SoftPooling2D

# arm -> number of body-conv inputs binarized by the method (0: full-precision activations)
BINARIZED_INPUTS = {"fp": 0, "qc_a32": 0, "qc": 25, "ttq": 0, "attq": 0, "pttq": 0, "ema_pttq": 0, "esbnn": 25,
                    "cyclebnn": 25}


def _ctx(method, model, cfg, chunk):
    ctx = TrainContext(cfg, model, torch.device("cpu"), steps_per_epoch=chunk)
    return ctx


def _quantized_convs(method_name, model):
    """Names of the body convs (by the original names) that the method changed, found by module type."""
    from qbench.methods.binary.cyclebnn import CycleConv
    from qbench.methods.qc.layer import QCConv
    from qbench.methods.ternary.layer import TernaryLayer
    from qbench.third_party.esbnn.bnext_rep_ops import HardBinaryConv
    kind = {"ttq": TernaryLayer, "attq": TernaryLayer, "pttq": TernaryLayer, "ema_pttq": TernaryLayer,
            "cyclebnn": CycleConv, "esbnn": HardBinaryConv, "qc": QCConv, "qc_a32": QCConv}.get(method_name)
    return [n for n, m in model.named_modules() if kind and isinstance(m, kind)]


def _binarized_inputs(model):
    """Modules that binarize / quantize an activation: qc's ``BinAct``, ES-BNN's ``HardSign``, CycleBNN's input quantizer."""
    from qbench.third_party.esbnn.bnext_rep_ops import HardSign
    from qc18b.binact import BinAct
    return [n for n, m in model.named_modules()
            if isinstance(m, (BinAct, HardSign)) or (n and hasattr(m, "quantize_input"))]


def test_stable_softpool_equals_plain_and_survives_large_inputs():
    x = torch.randn(2, 4, 20, 23) * 3
    plain = SoftPooling2D(7, stride=3)
    stable = stabilize_softpool(nn.Sequential(plain))[0]
    assert torch.allclose(plain(x), stable(x), atol=1e-5)
    assert torch.isfinite(stable(x * 1000)).all() and not torch.isfinite(plain(x * 1000)).all()


def test_body_layer_count_is_25():
    assert body_layer_count(PlainUSR()) == 25


@pytest.mark.parametrize("method_name", ARMS)
def test_method_converts_25_body_convs_forward_and_backward(method_name):
    torch.manual_seed(0)
    chunk = 4
    cfg = make_config(method_name, iters=8, chunk=chunk, warmup=2)
    method = build_sr_method(cfg)
    assert not (method_name == "esbnn") or isinstance(method, SRESBNN)
    assert not (method_name == "qc") or isinstance(method, SRQC)
    model = stabilize_softpool(PlainUSR())
    head_w, tail_w = model.head.weight.clone(), model.tail[0].weight.clone()
    stages = method.stages()
    ctx = _ctx(method, model, cfg, chunk)
    for si, stage in enumerate(stages):
        model = method.prepare(model, si)
        ctx.model, ctx.stage_index, ctx.stage = model, si, stage
        ctx.optimizer = method.build_optimizer(model, stage.optim)
        ctx.scheduler = method.build_scheduler(ctx.optimizer, stage, chunk)
        method.on_stage_start(ctx)
    assert len(_quantized_convs(method_name, model)) == (0 if method_name == "fp" else 25)
    assert len(_binarized_inputs(model)) == BINARIZED_INPUTS[method_name]       # ternary / fp / qc_a32: none
    if method_name == "cyclebnn":                                  # the vendored CycleBNN code calls ``.cuda()``
        if not torch.cuda.is_available():
            pytest.skip("CycleBNN's vendored quantizer needs CUDA (conversion checked above)")
        model.to("cuda:0")
        ctx.device = torch.device("cuda:0")
    dev = ctx.device
    ctx.epoch = 0
    model.train()
    method.on_epoch_start(ctx)
    x, y = torch.rand(2, 3, 16, 16, device=dev), torch.rand(2, 3, 64, 64, device=dev)
    method.on_step_start(ctx)
    called = []
    if method_name == "cyclebnn":                                  # its input quantizers are inside the conv forward
        for _, m in model.named_modules():
            if hasattr(m, "quantize_input"):
                m.quantize_input.register_forward_hook(lambda *_: called.append(1))
    pred = model(x)
    assert len(called) == (25 if method_name == "cyclebnn" else 0)
    assert pred.shape == y.shape
    loss = (pred - y).abs().mean() + sum(method.loss_terms(ctx, StepOutput(x, y, pred)).values())
    ctx.optimizer.zero_grad(set_to_none=True)
    loss.backward()
    method.after_backward(ctx)
    ctx.optimizer.step()
    ctx.scheduler.step()
    method.on_step_end(ctx)
    assert torch.isfinite(loss)
    head = model.head.inner if hasattr(model.head, "inner") else model.head
    tail = model.tail[0].inner if hasattr(model.tail[0], "inner") else model.tail[0]
    assert isinstance(head, nn.Conv2d) and isinstance(tail, nn.Conv2d)         # head and tail stay full precision
    assert head.weight.shape == head_w.shape and tail.weight.shape == tail_w.shape
    model.eval()
    assert model(x).shape == y.shape


def test_qc_two_stages_binarize_body_inputs():
    cfg = make_config("qc", iters=8, chunk=4, warmup=2)
    method = build_sr_method(cfg)
    assert [s.name for s in method.stages()] == ["s8kd", "bin"]
    model = stabilize_softpool(PlainUSR())
    for si in range(2):
        model = method.prepare(model, si)
    from qc18b.binact import BinAct
    assert sum(isinstance(m, BinAct) for m in model.modules()) == 25


def test_qc_a32_is_one_stage_without_binary_inputs():
    method = build_sr_method(make_config("qc_a32", iters=8, chunk=4, warmup=2))
    assert [s.name for s in method.stages()] == ["s8kd"]


def test_qc_conversion_keeps_fp_bias_and_scale():
    """The converted net (real QC weights ``Q``, nothing overridden) has gamma == ``ls_scale(W, Q)``, beta == the fp bias,
    and in eval mode equals the reference net whose body convs are ``conv(x, gamma * Q) + bias``."""
    torch.manual_seed(0)
    fp = stabilize_softpool(PlainUSR())
    for p in fp.parameters():
        p.data.add_(0.05 * torch.randn_like(p))                    # non-zero biases and generic weights
    converted = copy.deepcopy(fp)
    reference = copy.deepcopy(fp)
    method = build_sr_method(make_config("qc_a32", iters=8, chunk=4, warmup=2))
    converted = method.prepare(converted, 0)
    for n in method.positions:
        w, bias = fp.get_submodule(n).weight.detach(), fp.get_submodule(n).bias.detach()
        conv_q, bn = converted.get_submodule(n)
        conv_q.eval()
        q = conv_q.get_weight().detach()
        assert float(bias.abs().max()) > 0 and bool((q != 0).any())
        assert torch.equal(bn.weight.detach(), ls_scale(w, q))                   # gamma constrained to the LS scale
        assert torch.equal(bn.bias.detach(), bias) and torch.equal(bn.running_mean, torch.zeros_like(bias))
        ref = reference.get_submodule(n)
        ref.weight.data.copy_(bn.weight.detach()[:, None, None, None] * q)
    reference.eval()
    converted.eval()
    x = torch.rand(1, 3, 24, 24)
    assert torch.allclose(converted(x), reference(x), atol=1e-4, rtol=1e-4)


def test_qc_conversion_scale_is_least_squares():
    method = build_sr_method(make_config("qc_a32", iters=8, chunk=4, warmup=2))
    fp = stabilize_softpool(PlainUSR())
    converted = method.prepare(copy.deepcopy(fp), 0)
    n = method.positions[0]
    w, (conv_q, bn) = fp.get_submodule(n).weight.detach(), converted.get_submodule(n)
    conv_q.eval()
    q = conv_q.get_weight().detach()
    for r in range(w.shape[0]):
        err = lambda t: float(((w[r] - t * q[r]) ** 2).sum())
        s = bn.weight[r].item()
        assert err(s) <= err(s * 1.05) + 1e-9 and err(s) <= err(s * 0.95) + 1e-9


TERNARY_ARMS = ("ttq", "attq", "pttq", "ema_pttq")


def _start_ternary(arm, fp):
    """``fp`` converted by the arm exactly as the training loop does (prepare, optimizer, stage start); returns the model."""
    cfg = make_config(arm, iters=8, chunk=4, warmup=2)
    method = build_sr_method(cfg)
    model = method.prepare(copy.deepcopy(fp), 0)
    ctx = TrainContext(cfg, model, torch.device("cpu"), steps_per_epoch=4)
    stage = method.stages()[0]
    ctx.stage_index, ctx.stage = 0, stage
    ctx.optimizer = method.build_optimizer(model, stage.optim)
    method.on_stage_start(ctx)
    return model, method, ctx


def _effective_weight(model, name):
    """Weight the unit applies at the first forward: ``gamma * q`` behind the ternary conv (``q`` alone without an affine)."""
    unit = model.get_submodule(name)
    if isinstance(unit, nn.Sequential):
        layer, affine = unit
        return affine.weight.detach()[:, None, None, None] * layer.inner.weight.detach()
    return unit.inner.weight.detach()


def _body_names(fp):
    spec = sr_spec()
    return [n for n, m in fp.named_modules() if spec.is_body_layer(n, m)]


def _rms(t):
    return float(t.detach().float().pow(2).mean().sqrt())


def _heavy_tailed_fp():
    """PlainUSR with heavy-tailed conv weights (Laplace plus 5 % outliers), like trained ones (pTTQ's threshold
    ``k * |mean + std|`` prunes a bounded-uniform default init entirely), and non-zero biases."""
    fp = stabilize_softpool(PlainUSR())
    laplace = torch.distributions.Laplace(0.0, 0.05 / 2 ** 0.5)
    for m in fp.modules():
        if isinstance(m, nn.Conv2d):
            outliers = (torch.rand_like(m.weight) < 0.05) * 0.2 * torch.sign(torch.randn_like(m.weight))
            m.weight.data.copy_(laplace.sample(m.weight.shape) + outliers)
            m.bias.data.add_(0.02 * torch.randn_like(m.bias))
    return fp


@pytest.mark.parametrize("arm", TERNARY_ARMS)
def test_ternary_effective_weight_matches_fp_rms(arm):
    torch.manual_seed(0)
    fp = _heavy_tailed_fp()
    model, method, _ = _start_ternary(arm, fp)
    names = _body_names(fp)
    assert len(names) == 25
    for n in names:
        ratio = _rms(_effective_weight(model, n)) / _rms(fp.get_submodule(n).weight)
        assert 0.2 <= ratio <= 2.0, (arm, n, ratio)    # the LS scale shrinks a sparse ternary kernel (pTTQ keeps ~2 %)


@pytest.mark.parametrize("arm", TERNARY_ARMS)
def test_ternary_start_reproduces_fp_function(arm):
    """At init the SR output is close to the fp net's and every block's second conv has the fp activation scale."""
    torch.manual_seed(0)
    fp = _heavy_tailed_fp()
    model, method, ctx = _start_ternary(arm, fp)
    seen = {"fp": {}, "q": {}}
    for tag, net in (("fp", fp), ("q", model)):
        for b in ("block1", "block2", "blockm", "block3", "block4"):
            net.get_submodule(f"{b}.body.2").register_forward_hook(
                lambda m, i, o, tag=tag, b=b: seen[tag].__setitem__(b, _rms(o)))
    x = torch.rand(2, 3, 24, 24)
    with torch.no_grad():
        method.on_step_start(ctx)
        sr_fp, sr_q = fp(x), model(x)
    mse = float(((sr_fp - sr_q) ** 2).mean())
    assert 10 * torch.log10(torch.tensor(1.0 / max(mse, 1e-12))) > 10.0, mse        # PSNR(q net, fp net) in dB, data range 1
    for b, v in seen["fp"].items():                  # unscaled ternary kernels give 10-1000x
        assert 0.2 <= seen["q"][b] / v <= 10.0, (arm, b, seen["q"][b], v)


@pytest.mark.parametrize("arm", TERNARY_ARMS)
def test_ternary_affine_is_trainable_and_in_the_backbone_group(arm):
    model, method, _ = _start_ternary(arm, stabilize_softpool(PlainUSR()))
    cfg = make_config(arm, iters=8, chunk=4, warmup=2)
    groups = method.param_groups(model, cfg.optim)
    backbone = {id(p) for p in groups[0]["params"]}
    for n in _body_names(stabilize_softpool(PlainUSR())):
        _, affine = model.get_submodule(n)
        assert affine.weight.requires_grad and affine.bias.requires_grad
        assert id(affine.weight) in backbone and id(affine.bias) in backbone


BINARY_ARMS = ("esbnn", "cyclebnn")
BLOCKS = ("block1", "block2", "blockm", "block3", "block4")


def _start_binary(arm, final_curriculum):
    """A binary arm from scratch, prepared as the training loop does (120k-iteration config, ``chunk`` 1000); with
    ``final_curriculum`` esbnn's temperature is set to its last epoch's value (kernels at +-1).  Returns the model in
    train mode and the device (cyclebnn's vendored quantizer needs CUDA)."""
    torch.manual_seed(0)
    cfg = make_config(arm, iters=120000)
    method = build_sr_method(cfg)
    model = method.prepare(stabilize_softpool(PlainUSR()), 0)
    device = torch.device("cuda:0" if arm == "cyclebnn" else "cpu")
    if device.type == "cuda" and not torch.cuda.is_available():
        pytest.skip("CycleBNN's vendored quantizer needs CUDA")
    model.to(device).train()
    ctx = TrainContext(cfg, model, device, steps_per_epoch=1000)
    ctx.stage = method.stages()[0]
    ctx.epoch = ctx.stage.epochs - 1 if final_curriculum else 0
    method.on_epoch_start(ctx)
    ctx.global_step = ctx.epoch * 1000
    method.on_step_start(ctx)
    return model, device


@pytest.mark.parametrize("arm", BINARY_ARMS)
def test_binary_body_convs_are_followed_by_batchnorm(arm):
    model, _ = _start_binary(arm, False)
    for n in _body_names(stabilize_softpool(PlainUSR())):
        unit = model.get_submodule(n)
        assert isinstance(unit, nn.Sequential) and len(unit) == 2 and isinstance(unit[1], nn.BatchNorm2d), n
        assert getattr(unit[0], "bias", None) is None                              # the BatchNorm replaces the bias


@pytest.mark.parametrize("arm", BINARY_ARMS)
def test_binary_added_batchnorms_have_weight_decay_zero(arm):
    """The adapter's BatchNorms are one optimizer group at weight decay 0 (esbnn's own 1e-3 on 1-D parameters decayed
    their gammas to ~0.01 within 4k iterations); every parameter is in exactly one group."""
    model, _ = _start_binary(arm, False)
    method = build_sr_method(make_config(arm, iters=120000))
    optimizer = method.build_optimizer(model, method.stages()[0].optim)
    bn = [p for m in model.modules() if isinstance(m, nn.BatchNorm2d) for p in m.parameters()]
    assert len(bn) == 50
    for p in bn:
        assert [g["weight_decay"] for g in optimizer.param_groups if any(q is p for q in g["params"])] == [0.0]
    assert sum(len(g["params"]) for g in optimizer.param_groups) == len(list(model.parameters()))


@pytest.mark.parametrize("final_curriculum", (False, True))
@pytest.mark.parametrize("arm", BINARY_ARMS)
def test_binary_blocks_stay_alive(arm, final_curriculum):
    """Per-block conv2 output rms is O(1) and block4's attention gate is neither 0 nor 1 (measured without the
    BatchNorm: rms 7-135 and gate 0, the dead body)."""
    model, device = _start_binary(arm, final_curriculum)
    seen = {}
    for b in BLOCKS:
        model.get_submodule(f"{b}.body.2").register_forward_hook(lambda m, i, o, b=b: seen.__setitem__(b, o.detach()))
    with torch.no_grad():
        model(torch.rand(8, 3, 24, 24, device=device))
    for b in BLOCKS:
        assert _rms(seen[b]) <= 2.0, (arm, b, _rms(seen[b]))
    assert 0.1 < float(torch.sigmoid(seen["block4"][:, :1]).mean()) < 0.9


def test_esbnn_widths():
    cfg = make_config("esbnn", iters=8, chunk=4, warmup=2)
    model = build_sr_method(cfg).prepare(stabilize_softpool(PlainUSR()), 0)
    assert model.im_feat == (96, 64, 32)


def test_ttq_stored_kernel_is_the_training_forward_weight_and_old_checkpoints_load():
    """The unit's evaluation weight is the one its training forward used; a state dict with the unnormalised kernels
    (older checkpoints) evaluates the same."""
    torch.manual_seed(0)
    model, method, ctx = _start_ternary("ttq", _heavy_tailed_fp())
    names = _body_names(_heavy_tailed_fp())
    layers = [model.get_submodule(n)[0] for n in names]
    for layer in layers:
        layer.scales.data.copy_(torch.tensor([0.7, 0.4]))
    seen = []
    x = torch.rand(1, 3, 24, 24)
    model.train()
    for _ in range(2):
        method.on_step_start(ctx)
        loss = model(x).abs().mean()
        ctx.optimizer.zero_grad(set_to_none=True)
        loss.backward()
        method.after_backward(ctx)
        ctx.optimizer.step()
        method.on_step_end(ctx)
    seen.clear()
    method.on_step_start(ctx)                     # the next training step's pre-forward hook
    handles = [layer.register_forward_pre_hook(lambda m, _: seen.append(m.inner.weight.detach().clone()))
               for layer in layers]
    model.train()(x)
    model.eval()(x)
    for handle in handles:
        handle.remove()
    assert len(seen) == 2 * len(layers)
    for layer, train, evaluated in zip(layers, seen[:len(layers)], seen[len(layers):]):
        assert torch.equal(train, evaluated) and float(evaluated.abs().max()) == 1.0
    expected = model.eval()(x)
    old_state = copy.deepcopy(model.state_dict())
    for n, layer in zip(names, layers):
        w_p, w_n = layer._bind()
        old_state[f"{n}.0.inner.weight"] = layer.quantized(w_p, w_n)
    fresh, _, _ = _start_ternary("ttq", _heavy_tailed_fp())
    fresh.load_state_dict(old_state)
    assert torch.equal(fresh.eval()(x), expected)
