"""Data: the commonsense170k training corpus, the eight test sets, and training-sequence tokenisation.

Training corpus: `zwhe99/commonsense_170k` (the LLM-Adapters `commonsense_170k.json`, mirrored on the Hub).
Test sets: the eight LLM-Adapters `dataset/<task>/test.json` files, read from `$LLMBENCH_DATA_DIR/llm_adapters/` and
sha256-checked against the pinned commit's files, so the items are the literature's.  Nothing is downloaded here:
compute nodes have no internet, the files are staged on the login node.
"""
import hashlib
import json
import os
import random
from dataclasses import dataclass
from typing import Dict, List, Sequence, Tuple

from llmbench import prompts

DATA_DIR = os.environ.get("LLMBENCH_DATA_DIR", "data")
TEST_FILE_DIR = os.path.join(DATA_DIR, "llm_adapters")

TRAIN_CORPUS = ("zwhe99/commonsense_170k", "0bb8db2aeb804406a1bec77e52f8fec5a4da4c3b")

IGNORE_INDEX = -100          # the label value torch's cross-entropy skips
EVAL_SAMPLE_SEED = 0         # the eval subsample is the same for every arm


@dataclass(frozen=True)
class Task:
    name: str
    keywords: Tuple[str, ...]   # LLM-Adapters' extraction alternatives, in its order
    sha256: str


_ANSWER5 = ("answer1", "answer2", "answer3", "answer4", "answer5")
TASKS: Dict[str, Task] = {t.name: t for t in (
    Task("boolq", ("true", "false"), "89df2397cbca81dc31adcc6f7f5b635821aa0565aafde46725b2b4bd39b4dfa9"),
    Task("piqa", ("solution1", "solution2"), "3860d11b9b42e590b6b4bbc1643214d373ed0b0d4ac62fcc7bdceb8e044ad141"),
    Task("social_i_qa", _ANSWER5, "71543f41127451945379d106ffedaef502f1c8770dff6d2f543aca85e3080b1d"),
    Task("hellaswag", ("ending1", "ending2", "ending3", "ending4"),
         "3ea7e99795e63a01f2f5e9ddbc4dca964d9ebb22f04201e64d1ac043be51ab61"),
    Task("winogrande", ("option1", "option2"), "6946f5209e7114c65c6d04f8f644c5a061af20d730b1cfe158fff3dc44076fb9"),
    Task("ARC-Easy", _ANSWER5, "3f32a84716ca6d57d38728bf80cc8117aecd17445c2cf29a68b571b810eb82dc"),
    Task("ARC-Challenge", _ANSWER5, "4a89ce368ae01a71d268d9851686738b2a0a1d84271116bab49a1dd2b48ecad7"),
    Task("openbookqa", _ANSWER5, "8479930f7b8a26052c78250280b5465a4016ca7fc806af440d0f37e243f3099e"),
)}


def _sha256(path: str) -> str:
    with open(path, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()


def load_eval_set(name: str, limit: int = 0, seed: int = EVAL_SAMPLE_SEED) -> List[Dict[str, str]]:
    """Records in the LLM-Adapters schema {instruction, input, output, answer}.

    `limit` > 0 keeps a seeded random sample of that many items (drawn without replacement, returned in file
    order; the same items for every arm); 0 keeps all.
    """
    task = TASKS[name]
    path = os.path.join(TEST_FILE_DIR, name, "test.json")
    if not os.path.isfile(path):
        raise SystemExit(f"FAIL CLOSED: {path} is missing (stage the LLM-Adapters test files on the login node).")
    got = _sha256(path)
    if got != task.sha256:
        raise SystemExit(f"FAIL CLOSED: {path} has sha256 {got}, expected {task.sha256} "
                         f"(LLM-Adapters @ {prompts.LLM_ADAPTERS_COMMIT}).")
    with open(path) as fh:
        records = json.load(fh)
    if 0 < limit < len(records):
        keep = sorted(random.Random(seed).sample(range(len(records)), limit))
        records = [records[i] for i in keep]
    return records


def load_train_split(subset: int, val_size: int, seed: int) -> Tuple[List[Dict[str, str]], List[Dict[str, str]]]:
    """(train, held-out) records of commonsense170k.  `subset` > 0 draws that many rows first; `val_size` rows
    are then held out, as LLM-Adapters' `val_set_size` does."""
    import pandas as pd
    from huggingface_hub import snapshot_download
    root = snapshot_download(TRAIN_CORPUS[0], repo_type="dataset", revision=TRAIN_CORPUS[1], local_files_only=True)
    rows = pd.read_parquet(os.path.join(root, "data", "train-00000-of-00001.parquet")).to_dict("records")
    rng = random.Random(seed)
    if 0 < subset < len(rows):
        rows = [rows[i] for i in rng.sample(range(len(rows)), subset)]
    rng.shuffle(rows)
    return rows[val_size:], rows[:val_size]


def tokenize_example(tokenizer, record: Dict[str, str], cutoff_len: int,
                     train_on_inputs: bool) -> Dict[str, List[int]]:
    """LLM-Adapters `finetune.py::generate_and_tokenize_prompt`.

    Truncate to `cutoff_len`; append EOS when there is room and it is not already last.  With
    `train_on_inputs=False` the prompt tokens are labelled IGNORE_INDEX, so only the response is learned.
    """
    full = prompts.train_prompt(record["instruction"], record["input"], record["output"])
    ids = tokenizer(full, truncation=True, max_length=cutoff_len)["input_ids"]
    if len(ids) < cutoff_len and (not ids or ids[-1] != tokenizer.eos_token_id):
        ids = ids + [tokenizer.eos_token_id]
    labels = list(ids)
    if not train_on_inputs:
        user = prompts.train_prompt(record["instruction"], record["input"], "")
        n_user = len(tokenizer(user, truncation=True, max_length=cutoff_len)["input_ids"])
        labels[:n_user] = [IGNORE_INDEX] * n_user
    return {"input_ids": ids, "labels": labels}


def collate_right_padded(batch: Sequence[Dict[str, List[int]]], pad_id: int):
    """Right-pad a training micro-batch.  Padding is masked BY POSITION (beyond each sequence's own length), never
    by comparing token ids with `pad_id`: the tokenizer has no pad token and reuses EOS, so an id-based mask would
    also hide every real EOS label and the model would never learn to stop."""
    import torch
    width = max(len(b["input_ids"]) for b in batch)
    ids = torch.full((len(batch), width), pad_id, dtype=torch.long)
    labels = torch.full((len(batch), width), IGNORE_INDEX, dtype=torch.long)
    attn = torch.zeros((len(batch), width), dtype=torch.long)
    for i, b in enumerate(batch):
        n = len(b["input_ids"])
        ids[i, :n] = torch.tensor(b["input_ids"])
        labels[i, :n] = torch.tensor(b["labels"])
        attn[i, :n] = 1
    return {"input_ids": ids, "labels": labels, "attention_mask": attn}
