"""Metrics, floors, chance levels, and the results CSV.

Per task: accuracy, parse rate (a response holding no answer keyword counts as wrong), the majority-answer floor of
THIS item set (>= chance for every task), and the chance level (mean over items of 1 / number of options, read from
the item's own `Answer format: a/b/c` line).  Headline = unweighted mean over the eight tasks.
"""
import csv
import math
import os
import re
from typing import Dict, List, Sequence

from llmbench.data import TASKS

ABOVE_FLOOR_Z = 2.0     # "clearly above the floor": accuracy > floor + this many binomial standard errors
_FORMAT = re.compile(r"Answer format:\s*(\S+)")


def n_options(instruction: str) -> int:
    m = _FORMAT.search(instruction)
    return len(m.group(1).split("/")) if m else 0


def chance_level(records: Sequence[Dict[str, str]]) -> float:
    ks = [n_options(r["instruction"]) for r in records]
    if not all(ks):
        raise SystemExit("FAIL CLOSED: an item has no `Answer format:` line, cannot derive its chance level.")
    return sum(1.0 / k for k in ks) / len(ks)


def task_metrics(items: Sequence[Dict[str, object]], chance: float) -> Dict[str, float]:
    n = len(items)
    counts: Dict[str, int] = {}
    for i in items:
        counts[str(i["answer"])] = counts.get(str(i["answer"]), 0) + 1
    floor = max(counts.values()) / n
    acc = sum(bool(i["correct"]) for i in items) / n
    margin = ABOVE_FLOOR_Z * math.sqrt(floor * (1.0 - floor) / n)
    return {"n": n, "accuracy": acc, "parse_rate": sum(bool(i["pred"]) for i in items) / n,
            "floor": floor, "chance": chance, "above_floor": acc > floor + margin}


def summary(per_task: Dict[str, Dict[str, float]]) -> Dict[str, float]:
    std = [per_task[t] for t in TASKS if t in per_task]
    return {"avg8_mc_norm": sum(m["mc_acc_norm"] for m in std) / len(std),
            "avg8_mc_raw": sum(m["mc_acc_raw"] for m in std) / len(std),
            "avg8_mc_chance": sum(m["mc_chance"] for m in std) / len(std),
            "avg8": sum(m["accuracy"] for m in std) / len(std),
            "avg8_chance": sum(m["chance"] for m in std) / len(std),
            "avg8_floor": sum(m["floor"] for m in std) / len(std),
            "min_parse_rate": min(m["parse_rate"] for m in std)}


def format_table(per_task: Dict[str, Dict[str, float]]) -> str:
    lines = [f"{'task':14s} {'mc_n':>6s} {'mc_norm':>8s} {'mc_raw':>7s} {'chance':>7s} | {'gen_n':>6s} {'gen_acc':>8s} "
             f"{'floor':>7s} {'parse':>7s}  above"]
    for t, m in per_task.items():
        lines.append(f"{t:14s} {m['mc_n']:6d} {m['mc_acc_norm']:8.4f} {m['mc_acc_raw']:7.4f} {m['mc_chance']:7.4f} | "
                     f"{m['n']:6d} {m['accuracy']:8.4f} {m['floor']:7.4f} {m['parse_rate']:7.4f}  "
                     f"{'yes' if m['above_floor'] else 'NO'}")
    s = summary(per_task)
    lines.append(f"{'AVG8':14s} {'':6s} {s['avg8_mc_norm']:8.4f} {s['avg8_mc_raw']:7.4f} {s['avg8_mc_chance']:7.4f} | "
                 f"{'':6s} {s['avg8']:8.4f} {s['avg8_floor']:7.4f}")
    return "\n".join(lines)


def write_rows(rows: List[Dict[str, object]], path: str) -> None:
    """Write `rows` (one per task) to a fresh CSV at `path`."""
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    cols: List[str] = []
    for r in rows:
        cols += [c for c in r if c not in cols]
    with open(path, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=cols)
        w.writeheader()
        w.writerows(rows)
