"""Multiple-choice log-likelihood scoring: every item gets an answer, so chance is well defined (1 / #options).

Each option of an item is scored by the log-probability the model gives its text after the item's own question:

    prompt       = "<question>\\nAnswer:"            (the instruction with its task prefix, option list and
                                                      `Answer format:` line removed; BOS added by the tokenizer)
    continuation = " " + <option text>              (tokenised on its own, no BOS)

Two predictions per item, both argmax over the options (ties: the lowest index):
  * `norm` (PRIMARY): the mean log-prob per continuation token (length-normalised: options differ in length, most of
    all in HellaSwag / PIQA, and the sum favours the shortest option);
  * `raw`: the sum of the continuation tokens' log-probs.
For two-token-equal options (BoolQ true/false, WinoGrande's short options) the two coincide in ranking.

The (question, options, label) parser is the one of the commonsense multiple-choice head in LoRaAlliance
(`src/commonsense_mc.py::parse_commonsense_instruction`); it is ported here because that module is a different
repository and imports its multiple-choice model classes at import time.
"""
import re
from typing import Dict, List, Sequence, Tuple

import torch

_FAMILY_PREFIX = {
    "tf": "Please answer the following question with true or false, question: ",
    "solution": "Please choose the correct solution to the question: ",
    "answer": "Please choose the correct answer to the question: ",
    "ending": "Please choose the correct ending to complete the given sentence: ",
    "option": "Please choose the correct answer to fill in the blank to complete the given sentence: ",
}
_FAMILY_MARKER = {"solution": "Solution", "answer": "Answer", "ending": "Ending", "option": "Option"}
MAX_LEN = 1024      # context tokens are cut from the left beyond this (no test item gets near it)


def parse_instruction(instruction: str, answer: str) -> Tuple[str, List[str], int]:
    """(question, option texts, gold index) of one test record; raises on any structural anomaly."""
    answer = answer.strip()
    fam = re.sub(r"\d+$", "", answer)
    if "Answer format:" not in instruction:
        raise ValueError(f"no 'Answer format:' marker: {instruction[:120]!r}")
    body = instruction.rsplit("Answer format:", 1)[0].rstrip()
    if fam in ("true", "false"):
        if not body.startswith(_FAMILY_PREFIX["tf"]):
            raise ValueError(f"true/false body missing prefix: {body[:120]!r}")
        return body[len(_FAMILY_PREFIX["tf"]):].strip(), ["true", "false"], 0 if fam == "true" else 1
    if fam not in _FAMILY_PREFIX or not body.startswith(_FAMILY_PREFIX[fam]):
        raise ValueError(f"unknown family / prefix for answer {answer!r}: {body[:120]!r}")
    marker = _FAMILY_MARKER[fam]
    rest = body[len(_FAMILY_PREFIX[fam]):]
    idx = rest.find(f"{marker}1:")
    if idx < 0:
        raise ValueError(f"{fam}: no '{marker}1:' in {rest[:160]!r}")
    context, block = rest[:idx].strip(), rest[idx:]
    pos = [(m.start(), int(m.group(1))) for m in re.finditer(rf"(?:(?<=\s)|^){marker}(\d+):", block)]
    choices = []
    for k, (p, num) in enumerate(pos):
        if num != k + 1:
            raise ValueError(f"{fam}: non-contiguous option index {num} at slot {k + 1}")
        start = p + re.match(rf"{marker}\d+:\s*", block[p:]).end()
        choices.append(block[start:pos[k + 1][0] if k + 1 < len(pos) else len(block)].strip())
    label = int(answer[len(fam):]) - 1
    if not context or len(choices) < 2 or any(not c for c in choices) or not 0 <= label < len(choices):
        raise ValueError(f"malformed item for answer {answer!r}: {context[:60]!r} {choices}")
    return context, choices, label


@torch.no_grad()
def score_task_mc(model, tokenizer, records: Sequence[Dict[str, str]], batch_size: int, device
                  ) -> List[Dict[str, object]]:
    """Per item: {gold, n_options, pred_norm, pred_raw, correct_norm, correct_raw}."""
    model.eval()
    rows = []       # (item, option, ids, n_continuation_tokens)
    gold, n_opt = [], []
    for i, r in enumerate(records):
        context, choices, label = parse_instruction(r["instruction"], r["answer"])
        gold.append(label)
        n_opt.append(len(choices))
        prompt = tokenizer(f"{context}\nAnswer:")["input_ids"]
        for j, c in enumerate(choices):
            cont = tokenizer(" " + c, add_special_tokens=False)["input_ids"]
            rows.append((i, j, (prompt + cont)[-MAX_LEN:], len(cont)))
    order = sorted(range(len(rows)), key=lambda k: -len(rows[k][2]))
    total = [0.0] * len(rows)
    for s in range(0, len(order), batch_size):
        idx = order[s:s + batch_size]
        width = max(len(rows[k][2]) for k in idx)
        ids = torch.full((len(idx), width), tokenizer.pad_token_id, dtype=torch.long)
        mask = torch.zeros((len(idx), width), dtype=torch.long)
        for b, k in enumerate(idx):
            n = len(rows[k][2])
            ids[b, :n] = torch.tensor(rows[k][2])
            mask[b, :n] = 1
        ids, mask = ids.to(device), mask.to(device)
        with torch.autocast(device_type=device.type, dtype=torch.bfloat16):
            logits = model(input_ids=ids, attention_mask=mask).logits
        for b, k in enumerate(idx):
            n, nc = len(rows[k][2]), rows[k][3]
            logp = torch.log_softmax(logits[b, n - nc - 1:n - 1].float(), dim=-1)      # the continuation's positions
            total[k] = float(logp.gather(-1, ids[b, n - nc:n][:, None]).sum())
    scores_raw = [[] for _ in records]
    scores_norm = [[] for _ in records]
    for k, (i, _, _, nc) in enumerate(rows):
        scores_raw[i].append(total[k])
        scores_norm[i].append(total[k] / nc)
    items = []
    for i in range(len(records)):
        p_norm = max(range(n_opt[i]), key=lambda j: (scores_norm[i][j], -j))
        p_raw = max(range(n_opt[i]), key=lambda j: (scores_raw[i][j], -j))
        items.append({"gold": gold[i], "n_options": n_opt[i], "pred_norm": p_norm, "pred_raw": p_raw,
                      "correct_norm": p_norm == gold[i], "correct_raw": p_raw == gold[i]})
    return items


def mc_metrics(items: Sequence[Dict[str, object]]) -> Dict[str, float]:
    n = len(items)
    return {"mc_acc_norm": sum(bool(i["correct_norm"]) for i in items) / n,
            "mc_acc_raw": sum(bool(i["correct_raw"]) for i in items) / n}
