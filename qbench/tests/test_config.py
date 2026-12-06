"""Config resolution: presets, recipe sections, overrides, type checks, round trip."""
from __future__ import annotations

from pathlib import Path

import pytest
import yaml

from qbench import config as config_mod
from qbench.config import Config, parse_override


def test_defaults_presets_and_recipe() -> None:
    cfg = config_mod.resolve(overrides=["data.name=imagenet"])
    assert cfg.data.root == "/workspace/EMA-pTTQ/data/ImageNet" and cfg.data.val_per_class == 10
    assert cfg.train.channels_last  # dataset preset
    assert cfg.optim.name == "sgd" and cfg.optim.weight_decay == 1e-4  # fp recipe: common + datasets.imagenet
    assert config_mod.resolve(overrides=["data.name=cifar10"]).optim.weight_decay == 5e-4
    bnext = config_mod.resolve(overrides=["data.name=imagenet", "model.name=bnext_tiny"]).optim  # models section last
    assert (bnext.name, bnext.lr, bnext.weight_decay) == ("adamw", 1e-3, 0.0)


def test_precedence_files_then_overrides(tmp_path: Path) -> None:
    f = tmp_path / "a.yaml"
    f.write_text(yaml.safe_dump({"data": {"name": "cifar100"}, "optim": {"lr": 0.2}, "train": {"epochs": 7}}))
    cfg = config_mod.resolve([str(f)], ["optim.lr=1e-3", "method.params.k=3"])
    assert cfg.data.name == "cifar100" and cfg.data.val_per_class == 50
    assert cfg.optim.lr == pytest.approx(1e-3)  # YAML 1.1 "1e-3" string coerced to float
    assert cfg.train.epochs == 7 and cfg.method.params == {"k": 3}


def test_rejects_unknown_keys_and_bad_types() -> None:
    with pytest.raises(KeyError):
        config_mod.resolve(overrides=["optim.lrr=0.1"])
    with pytest.raises(TypeError):
        config_mod.resolve(overrides=["train.epochs=1.5"])
    with pytest.raises(TypeError):
        config_mod.resolve(overrides=["train.deterministic=3"])


def test_parse_override_nesting() -> None:
    assert parse_override("a.b.c=[1, 2]") == {"a": {"b": {"c": [1, 2]}}}


def test_save_load_round_trip(tmp_path: Path) -> None:
    cfg = config_mod.resolve(overrides=["data.name=mnist", "distill.enabled=true"])
    config_mod.save(cfg, tmp_path / "c.yaml")
    assert config_mod.load(tmp_path / "c.yaml") == cfg
    assert cfg.run_name == "fp_kd_s0" and cfg.run_dir.parts[-3:] == ("mnist", "resnet18", "fp_kd_s0")


def test_default_config_is_valid() -> None:
    assert config_mod.from_dict(Config, Config().to_dict()) == Config()
