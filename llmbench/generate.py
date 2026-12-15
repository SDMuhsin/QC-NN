"""Generation and answer extraction: the scorer the published commonsense tables use.

Batched, LEFT-padded, greedy decoding of the LLM-Adapters evaluation prompt, then the FIRST occurrence of one of
the task's answer keywords in the response (`commonsense_evaluate.py::extract_answer`:
`re.findall('k1|k2|...')[0]`, case-sensitive).  No log-likelihood ranking and no multiple-choice head.
"""
import re
from typing import Dict, List, Optional, Sequence

from llmbench import prompts

# LLM-Adapters `commonsense_evaluate.py::evaluate(max_new_tokens=32)`.
MAX_NEW_TOKENS = 32
# Every training response starts with this text (`commonsense_170k` outputs are all "the correct answer is
# <keyword>"); used ONLY to locate the prompt/response token boundary, never fed to the model.
RESPONSE_PROBE = "the correct answer is"


def prompt_ids(tokenizer, instruction: str) -> List[int]:
    """Token ids of the eval prompt exactly as a training sequence tokenizes them.

    THE TRAILING-WHITESPACE TRAP (Llama-3.x): the template ends in 16 spaces.  Inside a training sequence the
    tokenizer gives the last space to the first response word, so the prompt tokenized ALONE ends in a token that
    training never produced.  Tokenize prompt + RESPONSE_PROBE together and keep the longest token prefix whose
    text still lies inside the prompt: the prompt's tokens as training saw them.
    """
    text = prompts.eval_prompt(instruction)
    joint = tokenizer(text + RESPONSE_PROBE)["input_ids"]
    for k in range(len(joint), 0, -1):
        if text.startswith(tokenizer.decode(joint[:k], skip_special_tokens=True)):
            return joint[:k]
    raise SystemExit("FAIL CLOSED: no token prefix of the eval prompt survives decoding.")


def extract_answer(response: str, keywords: Sequence[str]) -> str:
    """First keyword found in `response`, or "" when none is (counted as wrong)."""
    found = re.findall("|".join(keywords), response.strip())
    return found[0] if found else ""


def generate_responses(model, tokenizer, instructions: Sequence[str], batch_size: int,
                       autocast_dtype: Optional[object], device) -> List[str]:
    """Greedy responses, in input order.  Items are batched by prompt length (longest first) so a batch wastes
    little padding and an OOM, if any, happens immediately."""
    import torch
    model.eval()
    ids = [prompt_ids(tokenizer, i) for i in instructions]
    order = sorted(range(len(ids)), key=lambda i: -len(ids[i]))
    out: List[str] = [""] * len(ids)
    tokenizer.padding_side = "left"
    for start in range(0, len(order), batch_size):
        idx = order[start:start + batch_size]
        enc = tokenizer.pad({"input_ids": [ids[i] for i in idx]}, padding=True,
                            return_tensors="pt").to(device)
        with torch.no_grad(), torch.autocast(device_type=device.type, dtype=autocast_dtype or torch.float32,
                                             enabled=autocast_dtype is not None):
            gen = model.generate(**enc, do_sample=False, num_beams=1, max_new_tokens=MAX_NEW_TOKENS,
                                 pad_token_id=tokenizer.pad_token_id, eos_token_id=tokenizer.eos_token_id)
        new = gen[:, enc["input_ids"].shape[1]:]
        for i, text in zip(idx, tokenizer.batch_decode(new, skip_special_tokens=True)):
            out[i] = text
    return out


def score_task(model, tokenizer, records: Sequence[Dict[str, str]], keywords: Sequence[str],
               batch_size: int, autocast_dtype, device) -> List[Dict[str, object]]:
    """Per-item predictions: {answer, response, pred, correct}."""
    responses = generate_responses(model, tokenizer, [r["instruction"] for r in records],
                                   batch_size, autocast_dtype, device)
    items = []
    for r, resp in zip(records, responses, strict=True):
        pred = extract_answer(resp, keywords)
        items.append({"answer": r["answer"], "response": resp, "pred": pred, "correct": pred == r["answer"]})
    return items
