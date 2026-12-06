"""Typed run configuration: dataclass defaults, YAML presets, user YAML files and dotted CLI overrides.

Resolution order (later layers win):

1. dataclass defaults (this module),
2. the dataset preset ``configs/data/<data.name>.yaml``,
3. the method recipe ``configs/method/<method.name>.yaml`` (its ``common`` section, then its
   ``datasets.<data.name>`` section, then its ``models.<model.name>`` section): every method's own optimizer /
   schedule defaults,
4. user YAML files (``-c``), in the order given,
5. dotted CLI overrides (``optim.lr=0.05``), in the order given.

The fully resolved :class:`Config` is saved as ``config.yaml`` in every run directory.
"""
from __future__ import annotations

import dataclasses
import typing
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

import yaml

CONFIG_DIR = Path(__file__).resolve().parent / "configs"
REPO_ROOT = Path(__file__).resolve().parent.parent


@dataclass
class DataConfig:
    """Dataset, split and loader settings."""

    name: str = "cifar10"
    root: str = ""  # dataset location (set by the dataset preset)
    batch_size: int = 128
    eval_batch_size: int = 512
    num_workers: int = 8
    pin_memory: bool = True
    prefetch_factor: int = 4
    val_per_class: int = 500  # images per class held out from the official train set as validation
    split_seed: int = 0  # seed of the train / validation holdout (independent of train.seed)
    train_per_class: int = 0  # train on a fixed random subset of this many images per class, drawn after the holdout (0 = all)


@dataclass
class ModelConfig:
    """Architecture (see ``qbench.models``) and an optional checkpoint to initialise its weights from."""

    name: str = "resnet18"
    init: str = ""  # checkpoint whose model weights initialise the network (e.g. an FP run's best.pt)


@dataclass
class MethodConfig:
    """Quantization method and the layer policy shared by all methods."""

    name: str = "fp"
    quantize_first: bool = False  # quantize the first conv (default: kept full precision for every method)
    quantize_last: bool = False  # quantize the final classifier (default: kept full precision for every method)
    params: dict[str, Any] = field(default_factory=dict)  # method-specific, validated by the method


@dataclass
class OptimConfig:
    """Optimizer (``sgd`` | ``adam`` | ``adamw`` | ``adamax``)."""

    name: str = "sgd"
    lr: float = 0.1
    momentum: float = 0.9
    nesterov: bool = False
    weight_decay: float = 5e-4
    betas: list[float] = field(default_factory=lambda: [0.9, 0.999])


@dataclass
class SchedConfig:
    """Per-step learning-rate schedule (``cosine`` | ``step`` | ``constant``), with optional linear warmup."""

    name: str = "cosine"
    warmup_epochs: float = 0.0
    min_lr: float = 0.0
    milestones: list[int] = field(default_factory=list)  # epochs, for ``step``
    gamma: float = 0.1  # for ``step``


@dataclass
class DistillConfig:
    """Knowledge distillation: loss = (1 - alpha) CE + alpha T^2 KL(teacher || student) [+ block-level terms]."""

    enabled: bool = False
    teacher: str = ""  # FP checkpoint; empty -> <out_root>/<data>/<model>/<teacher_run>/checkpoints/best.pt
    teacher_run: str = "fp_s0"
    alpha: float = 0.5
    temperature: float = 4.0
    feature_weight: float = 0.0  # block-output feature matching (qbench.distill.features; 0 = off)
    attention_weight: float = 0.0  # block attention-map matching (qbench.distill.features; 0 = off)


@dataclass
class TrainConfig:
    """Training loop settings."""

    epochs: int = 1
    seed: int = 0
    amp: str = "bf16"  # off | fp16 | bf16
    channels_last: bool = False
    deterministic: bool = False  # cuDNN deterministic kernels (bit-exact resume) instead of benchmark mode
    grad_clip: float = 0.0  # max global grad norm; 0 disables
    log_every: int = 100  # console progress every N steps


@dataclass
class RunConfig:
    """Output location and run identity."""

    out_root: str = str(REPO_ROOT / "runs" / "qbench")
    name: str = ""  # empty -> <method>[_kd]_s<seed>
    resume: bool = False  # continue from checkpoints/last.pt of an existing run directory


@dataclass
class Config:
    """Root configuration."""

    data: DataConfig = field(default_factory=DataConfig)
    model: ModelConfig = field(default_factory=ModelConfig)
    method: MethodConfig = field(default_factory=MethodConfig)
    optim: OptimConfig = field(default_factory=OptimConfig)
    sched: SchedConfig = field(default_factory=SchedConfig)
    distill: DistillConfig = field(default_factory=DistillConfig)
    train: TrainConfig = field(default_factory=TrainConfig)
    run: RunConfig = field(default_factory=RunConfig)

    @property
    def run_name(self) -> str:
        """The run directory name (``run.name`` or the default ``<method>[_kd]_s<seed>``)."""
        if self.run.name:
            return self.run.name
        return f"{self.method.name}{'_kd' if self.distill.enabled else ''}_s{self.train.seed}"

    @property
    def run_dir(self) -> Path:
        """``<out_root>/<dataset>/<model>/<run_name>``."""
        return Path(self.run.out_root) / self.data.name / self.model.name / self.run_name

    def to_dict(self) -> dict[str, Any]:
        """Plain nested dict (YAML-serialisable)."""
        return asdict(self)


# ---------------------------------------------------------------------------------------------- dict <-> dataclass


def _coerce(value: Any, tp: Any, where: str) -> Any:
    """Check ``value`` against the annotation ``tp`` (str / int / float / bool / list[...] / dict[...] / dataclass)."""
    origin = typing.get_origin(tp)
    if dataclasses.is_dataclass(tp):
        if not isinstance(value, dict):
            raise TypeError(f"{where}: expected a mapping, got {value!r}")
        return from_dict(tp, value, where)
    if origin is list:
        if not isinstance(value, (list, tuple)):
            raise TypeError(f"{where}: expected a list, got {value!r}")
        (item_tp,) = typing.get_args(tp)
        return [_coerce(v, item_tp, f"{where}[{i}]") for i, v in enumerate(value)]
    if origin is dict:
        if not isinstance(value, dict):
            raise TypeError(f"{where}: expected a mapping, got {value!r}")
        return dict(value)
    if tp is Any:
        return value
    if tp is bool:
        if not isinstance(value, bool):
            raise TypeError(f"{where}: expected a bool, got {value!r}")
        return value
    if tp is float:
        if isinstance(value, str):  # YAML 1.1 reads "1e-3" as a string
            try:
                return float(value)
            except ValueError as exc:
                raise TypeError(f"{where}: expected a float, got {value!r}") from exc
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise TypeError(f"{where}: expected a float, got {value!r}")
        return float(value)
    if tp is int:
        if isinstance(value, bool) or not isinstance(value, int):
            raise TypeError(f"{where}: expected an int, got {value!r}")
        return value
    if tp is str:
        if not isinstance(value, str):
            raise TypeError(f"{where}: expected a string, got {value!r}")
        return value
    raise TypeError(f"{where}: unsupported annotation {tp!r}")


T = typing.TypeVar("T")


def from_dict(cls: type[T], data: dict[str, Any], where: str = "config") -> T:
    """Build dataclass ``cls`` from a (partial) nested dict; unknown keys and wrong types raise."""
    hints = typing.get_type_hints(cls)
    names = {f.name for f in dataclasses.fields(cls)}
    unknown = set(data) - names
    if unknown:
        raise KeyError(f"{where}: unknown key(s) {sorted(unknown)}; valid: {sorted(names)}")
    kwargs = {k: _coerce(v, hints[k], f"{where}.{k}") for k, v in data.items()}
    return cls(**kwargs)


def deep_merge(base: dict[str, Any], update: dict[str, Any]) -> dict[str, Any]:
    """Return ``base`` recursively updated with ``update`` (neither input is modified)."""
    out = dict(base)
    for k, v in update.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = v
    return out


def parse_override(item: str) -> dict[str, Any]:
    """``"a.b.c=value"`` -> ``{"a": {"b": {"c": yaml(value)}}}``."""
    if "=" not in item:
        raise ValueError(f"override {item!r} is not of the form key.sub=value")
    key, raw = item.split("=", 1)
    value: Any = yaml.safe_load(raw) if raw else ""
    for part in reversed(key.strip().split(".")):
        value = {part: value}
    return value


def load_yaml(path: str | Path) -> dict[str, Any]:
    """Load a YAML mapping (an empty file is an empty mapping)."""
    with open(path) as fh:
        data = yaml.safe_load(fh) or {}
    if not isinstance(data, dict):
        raise TypeError(f"{path}: top level must be a mapping")
    return data


def preset_layers(data_name: str, model_name: str, method_name: str) -> list[dict[str, Any]]:
    """The dataset preset and the method recipe (``common``, ``datasets.<data_name>``, ``models.<model_name>``)."""
    data_file = CONFIG_DIR / "data" / f"{data_name}.yaml"
    method_file = CONFIG_DIR / "method" / f"{method_name}.yaml"
    layers = [load_yaml(data_file)] if data_file.exists() else []
    if method_file.exists():
        recipe = load_yaml(method_file)
        unknown = set(recipe) - {"common", "datasets", "models"}
        if unknown:
            raise KeyError(f"{method_file}: unknown section(s) {sorted(unknown)}")
        layers += [recipe.get("common") or {}, (recipe.get("datasets") or {}).get(data_name) or {},
                   (recipe.get("models") or {}).get(model_name) or {}]
    return layers


def resolve(files: list[str] | None = None, overrides: list[str] | None = None) -> Config:
    """Resolve a :class:`Config` from user YAML files and dotted overrides (see the module docstring)."""
    user: dict[str, Any] = {}
    for f in files or []:
        user = deep_merge(user, load_yaml(f))
    for o in overrides or []:
        user = deep_merge(user, parse_override(o))
    data_name = user.get("data", {}).get("name", DataConfig.name)
    model_name = user.get("model", {}).get("name", ModelConfig.name)
    method_name = user.get("method", {}).get("name", MethodConfig.name)
    merged = Config().to_dict()
    for layer in [*preset_layers(data_name, model_name, method_name), user]:
        merged = deep_merge(merged, layer)
    return from_dict(Config, merged)


def save(cfg: Config, path: str | Path) -> None:
    """Write the resolved config as YAML."""
    with open(path, "w") as fh:
        yaml.safe_dump(cfg.to_dict(), fh, sort_keys=False)


def load(path: str | Path) -> Config:
    """Read a resolved config written by :func:`save` (no presets are re-applied)."""
    return from_dict(Config, load_yaml(path))
