"""Storage and executed-operation counts of the nine arms, derived from the instantiated, prepared PlainUSR-M x4.

``python -m srbench.efficiency --out DIR [--runs ROOT ...]`` writes ``efficiency.{md,csv,tex}``.  Every number is read
off the model the arm's method builds (``srbench.methods``: the same ``prepare`` calls the training runner makes) and, when a
run directory with ``final.pt`` is given, off its trained weights (non-zero counts of the ternary / QC kernels depend on
them); an arm without a finished run (``final.pt`` of a run with ``summary.json``) is an error, or with ``--allow-unfinished`` a
"pending" row without numbers: counts of untrained weights are never reported.  The ``weights`` column names the seed
whose ``final.pt`` a row uses.

Counting rules (the 25 body convs only; head and tail stay fp32 and are listed apart):

* **Body weight storage, bits.**  fp: 32 per weight.  Binary (esbnn, cyclebnn): 1 per weight.  Ternary (ttq, attq, pttq,
  ema_pttq): 2 per weight, a fixed-width code that is randomly addressable and needs no decoder; the entropy floor
  log2(3) = 1.585 is reported as the alternative size.  QC (qc, qc_a32): every ``b x b`` block of the padded GEMM
  matrix (zero blocks included, ``qc18/stats.py:55``) is one of ``|V| = 1 + 2b + 4 C(b, 2)`` coefficient vectors
  (``qc18/qcconv.py:5``, set built by ``vset``, ``qc18/qcconv.py:41``): 129 for b = 8, a fixed-width index of
  ceil(log2 129) = 8 bits.  The alternative is the slot encoding of ``qc18/stats.py:55`` (2 slots x (valid + 3 shift
  bits + sign) = 10 bits).
* **Executed operations of a body conv** at the output size ``Hout x Wout`` seen by a forward hook (one 320 x 180 LR
  input).  Border zero-padding skips are ignored, as in ``qc18/stats.py:12``.  fp: ``Hout*Wout*cout*cin*k*k`` MACs.
  Binary weights on binary activations: the same number of XNOR-popcount bit-ops (the ES ``repeat`` and the
  expand / shrink channel copies are not operations).  Ternary and QC weights: each output accumulates its non-zero
  weights, ``Hout*Wout * sum_rows max(nnz_row - 1, 0)`` additions (``qc18/stats.py:56``, the QC rule of this
  repository, applied to the ternary kernel too); fp additions for fp activations (ttq family, qc_a32), integer
  additions of 1-bit activations for qc.
* **Per-output-channel affine** (BatchNorm / ``ChannelAffine`` / CycleBNN alpha): one multiply-add per output element,
  ``Hout*Wout*C`` (the scale cannot enter the quantized kernel).  **Binarizer comparisons**: one per input element of a
  binary-activation conv.  Head / tail: dense fp MACs.  Attention pooling, interpolation, gates and LeakyReLU are not
  body-conv operations and are not counted.
* **Extra fp32 parameters.**  ``raw``: as stored in the eval-mode model (BatchNorm gamma, beta, running mean and variance;
  ``ChannelAffine`` gamma, beta; ternary level scales; CycleBNN alpha; thresholds; fp conv bias).  ``folded``: after the
  inference-time folding, a scale and a shift per output channel (``2*C``; fp: the bias ``C``), plus the binarizer
  thresholds (qc ``BinAct.t``, ES ``LearnableBias``) and, for a ternary layer whose two levels differ in magnitude, its
  two level scales.
* **Activation precision into the body convs** is structural: qc's ``BinAct`` (``qc18b/binact.py:79``: ``1[x > t]``,
  {0, 1}); ES-BNN's ``HardSign`` in front of every binary conv (forward value ``sign``,
  ``qbench/third_party/esbnn/bnext_rep_ops.py:96-99``); CycleBNN's ``sign`` of the input inside the conv
  (``qbench/third_party/cyclebnn/bin_recu.py:281``).  Others: fp32.
* **Model size**: body weight bits + 32 * (head and tail parameters + folded extras), KB = 1024 bytes.
"""
from __future__ import annotations

import argparse
import csv
import math
from dataclasses import dataclass, field
from pathlib import Path

import torch
from torch import nn

from qbench.methods.binary.cyclebnn import CycleConv
from qbench.methods.binary.esbnn import forward_kernel
from qbench.methods.qc.layer import QCConv
from qbench.methods.ternary.layer import TernaryLayer
from qbench.third_party.esbnn.bnext_rep_ops import HardBinaryConv, LearnableBias
from qc18.qcconv import vset
from qc18b.binact import BinAct

from .methods import ARMS, ChannelAffine, build_sr_method, make_config, sr_spec, stabilize_softpool
from .model import PlainUSR

LR_HW = (180, 320)              # one LR input of a x4 benchmark image pair: height, width
FP_BITS = 32
TERNARY_BITS = 2                # fixed-width ternary code (module docstring); the alternative is log2(3)
BINARY_BITS = 1

OP_TYPES = ("fp_mac", "xnor_popcount", "ternary_addsub", "qc_add_fpact", "qc_add_bitact")
ARM_OP = {"fp": "fp_mac", "esbnn": "xnor_popcount", "cyclebnn": "xnor_popcount", "ttq": "ternary_addsub",
          "attq": "ternary_addsub", "pttq": "ternary_addsub", "ema_pttq": "ternary_addsub",
          "qc_a32": "qc_add_fpact", "qc": "qc_add_bitact"}
ARM_WEIGHT = {"fp": "fp32", "qc_a32": "qc", "qc": "qc", "ttq": "ternary", "attq": "ternary", "pttq": "ternary",
              "ema_pttq": "ternary", "esbnn": "binary", "cyclebnn": "binary"}


@dataclass
class Layer:
    """One quantized body conv: counts of the kernel it executes."""
    name: str
    cout: int                   # rows of the executed kernel
    cin: int
    k: int
    hw: int                     # output positions
    in_numel: int               # elements of the layer's input tensor
    nnz: int
    weights: int                # kernel entries (real input channels)
    weight_bits: int
    weight_bits_alt: float
    discrete: bool
    act_bits: int
    affine_channels: int        # channels of the per-channel affine behind the conv (0: none)
    extra_raw: int
    extra_folded: int
    ops: dict[str, int] = field(default_factory=dict)


def body_names() -> list[str]:
    """Names of the 25 body convs of PlainUSR-M (the units the methods replace keep these names)."""
    return [n for n, m in PlainUSR().named_modules() if sr_spec().is_body_layer(n, m)]


def prepare_arm(arm: str, model: nn.Module | None = None) -> nn.Module:
    """The arm's prepared (last stage) model structure; its weights are whatever the preparation produced (never to be
    counted): :func:`build_arm` loads trained ones.  ``model`` replaces the default PlainUSR-M."""
    method = build_sr_method(make_config(arm, 2000, 1000))
    model = stabilize_softpool(model if model is not None else PlainUSR())
    for stage in range(len(method.stages())):
        model = method.prepare(model, stage)
    return model


def build_arm(arm: str, state: dict, model: nn.Module | None = None) -> nn.Module:
    """The arm's prepared model with the trained ``state`` loaded; ``model`` replaces the default PlainUSR-M.  A model with
    CycleBNN layers is built on ``cuda:0``: the vendored quantizer (``third_party/cyclebnn/bin_recu.py:80``) creates its
    minimum scale with ``.cuda()`` and runs whenever the state's ``num_bits`` is non-zero (a trained run)."""
    model = prepare_arm(arm, model)
    model.load_state_dict(state)
    if any(isinstance(m, CycleConv) for m in model.modules()):
        model.to("cuda:0")
    return model.eval()


def _weight_layer(unit: nn.Module) -> nn.Module:
    """The kernel-holding module of a unit: the first of the known layer types in ``unit`` (``inner`` convs excluded)."""
    for m in unit.modules():
        if isinstance(m, (TernaryLayer, QCConv, CycleConv, HardBinaryConv)):
            return m
    return unit if isinstance(unit, nn.Conv2d) else next(m for m in unit.modules() if isinstance(m, nn.Conv2d))


def _kernel(layer: nn.Module) -> torch.Tensor:
    """The kernel the eval forward convolves with, ``[rows, cin, k, k]``."""
    if isinstance(layer, QCConv):
        return layer.get_weight()
    if isinstance(layer, TernaryLayer):
        return layer.inner.weight
    if isinstance(layer, CycleConv):
        return layer.binarized_weight()
    if isinstance(layer, HardBinaryConv):
        return forward_kernel(layer)
    return layer.weight


def _binarizer(model: nn.Module, name: str, unit: nn.Module) -> nn.Module | None:
    """The ``BinAct`` feeding the conv at ``name`` (inside its unit, or the activation replaced right before it)."""
    for m in unit.modules():
        if isinstance(m, BinAct):
            return m
    parent_name, _, attr = name.rpartition(".")
    parent = model.get_submodule(parent_name)
    if isinstance(parent, nn.Sequential) and attr.isdigit() and int(attr) > 0 and isinstance(parent[int(attr) - 1], BinAct):
        return parent[int(attr) - 1]
    return None


def _affines(unit: nn.Module) -> list[nn.Module]:
    return [m for m in unit.modules() if isinstance(m, (nn.BatchNorm2d, ChannelAffine))]


def _storage(arm_weight: str, layer: nn.Module, kernel: torch.Tensor) -> tuple[int, float]:
    """(bits, alternative bits) of the layer's weights."""
    n = kernel.numel()
    if arm_weight == "fp32":
        return FP_BITS * n, FP_BITS * n
    if arm_weight == "binary":
        return BINARY_BITS * n, BINARY_BITS * n
    if arm_weight == "ternary":
        return TERNARY_BITS * n, math.log2(3) * n
    m = layer.matrix()                                          # padded hard QC matrix, zero blocks included
    blocks = m.numel() // layer.b ** 2
    index_bits = math.ceil(math.log2(len(vset(layer.b, True))))
    return blocks * index_bits, blocks * 2 * (1 + int(math.log2(layer.b)) + 1)


def _is_discrete(arm_weight: str, kernel: torch.Tensor) -> bool:
    k = kernel.detach()
    if arm_weight == "binary":
        return bool((k.abs() == 1).all())
    if arm_weight == "ternary":
        return int(torch.unique(k).numel()) <= 3
    return arm_weight == "qc"


def layer_costs(arm: str, model: nn.Module, hw: tuple[int, int] = LR_HW) -> tuple[list[Layer], dict[str, int]]:
    """Per-body-layer counts and the head / tail ``{"macs", "params"}``, from one eval forward of a ``hw`` LR input."""
    names = body_names()
    seen: dict[str, tuple[int, int, int]] = {}                  # name -> (output positions, input numel, output channels)
    hooks = []
    layers = {n: _weight_layer(model.get_submodule(n)) for n in names}
    for n, layer in layers.items():
        hooks.append(layer.register_forward_hook(lambda m, i, o, n=n: seen.__setitem__(
            n, (o.shape[2] * o.shape[3], i[0].numel(), o.shape[1]))))
    ends = {"head": model.head, "tail": model.tail[0]}
    ends = {k: getattr(v, "inner", v) for k, v in ends.items()}
    for k, conv in ends.items():
        hooks.append(conv.register_forward_hook(lambda m, i, o, k=k: seen.__setitem__(
            k, (o.shape[2] * o.shape[3], i[0].numel(), o.shape[1]))))
    with torch.no_grad():
        model(torch.zeros(1, 3, *hw, device=next(model.parameters()).device))
    for h in hooks:
        h.remove()

    kind = ARM_WEIGHT[arm]
    out = []
    for n in names:
        unit, layer = model.get_submodule(n), layers[n]
        kernel = _kernel(layer).detach()
        rows = kernel.shape[0]
        positions, in_numel, _ = seen[n]
        per_row = (kernel != 0).reshape(rows, -1).sum(1)
        dense = positions * kernel.numel()
        bits, bits_alt = _storage(kind, layer, kernel)
        binarizer = _binarizer(model, n, unit)
        act_bits = 1 if (binarizer is not None or isinstance(layer, (CycleConv, HardBinaryConv))) else FP_BITS
        affines = _affines(unit)
        alpha = getattr(layer, "alpha", None)
        channels = affines[0].weight.numel() if affines else (alpha.numel() if alpha is not None else 0)
        raw = sum(4 * a.num_features if isinstance(a, nn.BatchNorm2d) else 2 * a.weight.numel() for a in affines)
        raw += alpha.numel() if alpha is not None else 0
        thresholds = sum(m.t.numel() if isinstance(m, BinAct) else m.bias.numel()
                         for m in {*unit.modules(), *([binarizer] if binarizer is not None else [])}
                         if isinstance(m, (BinAct, LearnableBias)))
        raw += thresholds
        bias = getattr(layer, "bias", None) if isinstance(layer, nn.Conv2d) and not isinstance(layer, CycleConv) else None
        raw += bias.numel() if bias is not None else 0
        level_scales = 0
        if isinstance(layer, TernaryLayer):
            raw += 2
            nonzero = kernel[kernel != 0].abs()
            level_scales = 0 if nonzero.numel() == 0 or int(torch.unique(nonzero).numel()) == 1 else 2
        folded = (2 * channels if channels else (bias.numel() if bias is not None else 0)) + thresholds + level_scales
        op = ARM_OP[arm]
        count = dense if op in ("fp_mac", "xnor_popcount") else positions * int((per_row - 1).clamp(min=0).sum())
        ops = {t: 0 for t in OP_TYPES}
        ops[op] = count
        ops["affine_mac"] = positions * channels if channels else 0
        ops["binarize_cmp"] = in_numel if act_bits == 1 else 0
        out.append(Layer(n, rows, kernel.shape[1], kernel.shape[2], positions, in_numel, int((kernel != 0).sum()),
                         kernel.numel(), bits, bits_alt, _is_discrete(kind, kernel), act_bits, channels, raw, folded, ops))
    edge = {"macs": sum(seen[k][0] * c.weight.numel() for k, c in ends.items()),
            "params": sum(p.numel() for c in ends.values() for p in c.parameters())}
    return out, edge


def arm_efficiency(arm: str, model: nn.Module, weights: str, hw: tuple[int, int] = LR_HW) -> dict:
    """The efficiency row of ``arm`` (``model`` from :func:`build_arm`)."""
    layers, edge = layer_costs(arm, model, hw)
    bits = sum(l.weight_bits for l in layers)
    bits_alt = sum(l.weight_bits_alt for l in layers)
    raw, folded = sum(l.extra_raw for l in layers), sum(l.extra_folded for l in layers)
    fixed_bits = FP_BITS * (edge["params"] + folded)
    row = {"arm": arm, "weights": weights, "body_convs": len(layers), "weight_format": ARM_WEIGHT[arm],
           "body_weights": sum(l.weights for l in layers), "body_nnz": sum(l.nnz for l in layers),
           "body_weight_kb": bits / 8 / 1024, "extra_params_raw": raw, "extra_params_folded": folded,
           "act_bits": sorted({l.act_bits for l in layers}), "weights_discrete": None if ARM_WEIGHT[arm] == "fp32" else all(l.discrete for l in layers),
           "size_kb": (bits + fixed_bits) / 8 / 1024, "size_kb_alt": (bits_alt + fixed_bits) / 8 / 1024,
           "head_tail_params": edge["params"], "head_tail_fp_mac": edge["macs"]}
    for t in OP_TYPES + ("affine_mac", "binarize_cmp"):
        row[t] = sum(l.ops[t] for l in layers)
    return row


def _arm_run_state(arm: str, roots: list[Path]) -> tuple[dict, str]:
    """``final.pt`` state of the lowest-seed finished run of ``arm`` under the roots, and its seed tag; ``FileNotFoundError``
    if the arm has none."""
    from .report import find_runs
    runs = sorted((r for r in find_runs(roots, allow_unfinished=True) if r.arm == arm and (r.dir / "final.pt").exists()),
                  key=lambda r: r.seed)
    if not runs:
        raise FileNotFoundError(f"{arm}: no finished run with final.pt under {[str(r) for r in roots]}")
    return torch.load(runs[0].dir / "final.pt", map_location="cpu"), f"seed{runs[0].seed}"


def efficiency_table(roots: list[Path], arms: tuple[str, ...] = ARMS, allow_unfinished: bool = False) -> list[dict]:
    """One row per arm from its trained weights; an arm without them is an error, or ``{"arm", "weights": "pending"}``."""
    rows = []
    for arm in arms:
        try:
            state, tag = _arm_run_state(arm, roots)
        except FileNotFoundError:
            if not allow_unfinished:
                raise
            rows.append({"arm": arm, "weights": "pending"})
            continue
        rows.append(arm_efficiency(arm, build_arm(arm, state), tag))
    return rows


def weights_header(rows: list[dict]) -> str:
    """Which seed's ``final.pt`` each row of the table uses."""
    return "weights (final.pt of): " + ", ".join(f"{r['arm']} {r['weights']}" for r in rows)


COLUMNS = ("arm", "weights", "weight_format", "act_bits", "weights_discrete", "body_weight_kb", "extra_params_raw",
           "extra_params_folded", "size_kb", "size_kb_alt", "fp_mac", "xnor_popcount", "ternary_addsub", "qc_add_fpact",
           "qc_add_bitact", "affine_mac", "binarize_cmp", "head_tail_fp_mac", "body_nnz", "body_weights")


def _fmt(v) -> str:
    if isinstance(v, float):
        return f"{v:.2f}"
    if isinstance(v, int) and abs(v) >= 10000:
        return f"{v / 1e6:.2f}M"
    if isinstance(v, list):
        return "/".join(str(x) for x in v)
    return "n/a" if v is None else str(v)


def to_markdown(rows: list[dict]) -> str:
    head = ("| arm | weights | weight format | act bits | discrete | body KB | extra fp32 raw | extra fp32 folded | size KB | "
            "size KB (alt) | fp MAC | XNOR-popcount | ternary add/sub | QC add (fp act) | QC add (1-bit act) | affine MAC | "
            "binarizer cmp | head+tail MAC |\n|" + "---|" * 18 + "\n")
    keys = [k for k in COLUMNS if k not in ("body_nnz", "body_weights")]
    return weights_header(rows) + "\n\n" + head + "".join("| " + " | ".join(_fmt(r.get(k, "")) for k in keys) + " |\n" for r in rows)


def write_csv(path: Path, rows: list[dict]) -> None:
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(COLUMNS)
        for r in rows:
            w.writerow([_fmt_csv(r.get(k, "")) for k in COLUMNS])


def _fmt_csv(v):
    return "/".join(str(x) for x in v) if isinstance(v, list) else ("n/a" if v is None else v)


def to_latex(rows: list[dict]) -> str:
    cols = ("arm", "act_bits", "body_weight_kb", "extra_params_folded", "size_kb", "fp_mac", "xnor_popcount",
            "ternary_addsub", "qc_add_fpact", "qc_add_bitact")
    names = ("arm", "act bits", "body KB", "extra fp32", "size KB", "fp MAC", "XNOR-pop.", "tern. add", "QC add (fp)",
             "QC add (1b)")
    body = "".join(" & ".join(_fmt(r.get(k, "")).replace("_", r"\_") for k in cols) + " \\\\\n" for r in rows)
    return ("\\begin{tabular}{l" + "r" * (len(cols) - 1) + "}\n\\toprule\n" + " & ".join(names) + " \\\\\n\\midrule\n" + body
            + "\\bottomrule\n\\end{tabular}\n")


def main() -> None:
    p = argparse.ArgumentParser(prog="srbench.efficiency")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--runs", type=Path, nargs="+", required=True, help="run roots (<root>/<arm>/ with final.pt)")
    p.add_argument("--allow-unfinished", action="store_true", help="arms without a finished run become pending rows")
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    rows = efficiency_table(a.runs, allow_unfinished=a.allow_unfinished)
    write_csv(a.out / "efficiency.csv", rows)
    (a.out / "efficiency.md").write_text(to_markdown(rows))
    (a.out / "efficiency.tex").write_text(to_latex(rows))
    print(to_markdown(rows))


if __name__ == "__main__":
    main()
