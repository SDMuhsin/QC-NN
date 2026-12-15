"""ImageNet folder layout: class order = sorted WordNet ids, duplicated synset words numbered."""
from __future__ import annotations

from pathlib import Path

import pytest
from PIL import Image

from qbench.data import get_dataset_spec
from qbench.data.imagenet import CLASSES_FILE, class_names


def test_class_names_follow_wordnet_id_order() -> None:
    wnids = [line.split("\t")[0] for line in CLASSES_FILE.read_text().splitlines()]
    names = class_names()
    assert wnids == sorted(wnids) and len(set(names)) == len(names) == 1000
    assert names[0].startswith("tench") and names[1].startswith("goldfish") and names[999].startswith("toilet tissue")
    assert (names[134], names[517]) == ("crane", "crane2")  # the bird and the machine share the word


def _tree(root: Path, names: list[str]) -> None:
    for split in ("train", "val"):
        for name in names:
            folder = root / split / name
            folder.mkdir(parents=True)
            Image.new("RGB", (8, 8)).save(folder / "a.JPEG")


def test_load_uses_class_order_and_checks_folders(tmp_path: Path) -> None:
    spec = get_dataset_spec("imagenet")
    names = class_names()
    _tree(tmp_path, names)
    for train in (True, False):
        ds = spec.load(str(tmp_path), train)
        assert ds.classes == names and sorted(ds.targets) == list(range(1000))
        assert ds.class_to_idx["crane"] == 134 and ds.class_to_idx["crane2"] == 517
    (tmp_path / "val" / "crane2").rename(tmp_path / "val" / "crane3")
    with pytest.raises(ValueError, match="crane3"):
        spec.load(str(tmp_path), False)
