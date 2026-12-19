"""Pre-registered paired analysis of the final runs, on ``test_acc1_final`` (last-checkpoint test top-1) paired by
seed (``python -m qbench final stats``).

Comparisons (qc side minus the other): track A-FP ``qc_a32`` vs ``ttq``, ``attq``, ``pttq``, ``ema_pttq``, ``fsg``; track A1
``qc`` vs ``cyclebnn``, ``esbnn``.  Per comparison: mean paired difference, its 95 % t interval, the paired t-test and the
Wilcoxon signed-rank p (two-sided), Cohen's d_z, and the Holm-adjusted p of the t-test.  The family has 7 comparisons;
Holm runs over those whose methods have runs, and the output says how many that is.
"""
from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any, Sequence

import numpy as np
from scipy import stats

METRIC = "test_acc1_final"
ALPHA = 0.05
COMPARISONS = [("qc_a32", o) for o in ("ttq", "attq", "pttq", "ema_pttq", "fsg")] + [("qc", o) for o in ("cyclebnn", "esbnn")]


@dataclass
class Comparison:
    """One paired comparison of ``a`` against ``b`` over ``n`` seeds."""

    a: str
    b: str
    n: int
    mean_diff: float
    ci_low: float
    ci_high: float
    t_p: float
    wilcoxon_p: float
    dz: float
    holm_p: float = math.nan
    reject: bool = False


def holm(pvalues: Sequence[float], alpha: float = ALPHA) -> tuple[list[float], list[bool]]:
    """Holm step-down: adjusted p (monotone, capped at 1) and the rejections at ``alpha``, in the input order."""
    m = len(pvalues)
    order = sorted(range(m), key=lambda i: pvalues[i])
    adjusted = [0.0] * m
    running = 0.0
    for rank, i in enumerate(order):
        running = max(running, min(1.0, (m - rank) * pvalues[i]))
        adjusted[i] = running
    return adjusted, [p <= alpha for p in adjusted]


def paired(a: Sequence[float], b: Sequence[float]) -> dict[str, float]:
    """Statistics of the paired differences ``a - b``."""
    d = np.asarray(a, float) - np.asarray(b, float)
    n = len(d)
    mean, sd = float(d.mean()), float(d.std(ddof=1))
    half = float(stats.t.ppf(0.975, n - 1)) * sd / math.sqrt(n)
    t_p = float(stats.ttest_rel(a, b).pvalue)
    w_p = float(stats.wilcoxon(d).pvalue) if np.any(d != 0) else 1.0
    return {"n": n, "mean_diff": mean, "ci_low": mean - half, "ci_high": mean + half, "t_p": t_p, "wilcoxon_p": w_p,
            "dz": mean / sd if sd > 0 else math.copysign(math.inf, mean) if mean else 0.0}


def by_method(rows: list[dict[str, Any]], metric: str = METRIC) -> dict[str, dict[int, float]]:
    """``{method: {seed: value}}``."""
    out: dict[str, dict[int, float]] = {}
    for r in rows:
        out.setdefault(r["method"], {})[r["seed"]] = r[metric]
    return out


def compare(rows: list[dict[str, Any]]) -> list[Comparison]:
    """The available comparisons of :data:`COMPARISONS` (both methods present), seed-paired, with Holm over them."""
    acc = by_method(rows)
    out = []
    for a, b in COMPARISONS:
        if a in acc and b in acc:
            seeds = sorted(set(acc[a]) & set(acc[b]))
            out.append(Comparison(a, b, **paired([acc[a][s] for s in seeds], [acc[b][s] for s in seeds])))
    adjusted, reject = holm([c.t_p for c in out])
    for c, p, r in zip(out, adjusted, reject):
        c.holm_p, c.reject = p, r
    return out


def method_table(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Per method: n, mean and std (ddof 1) of ``test_acc1_final``, mean of ``test_acc1_best`` (the validation-selected
    checkpoint), and of the validation best
    and the final sparsity / zero-coefficient fraction (NaN where the method has none)."""
    out = []
    for m in dict.fromkeys(r["method"] for r in rows):
        mine = [r for r in rows if r["method"] == m]
        col = lambda k: np.array([r[k] for r in mine], float)  # noqa: E731
        best = col(METRIC)
        out.append({"method": m, "n": len(mine), "mean": float(best.mean()),
                    "std": float(best.std(ddof=1)) if len(mine) > 1 else math.nan,
                    "best_mean": float(col("test_acc1_best").mean()), "val_mean": float(col("best_val_acc1").mean()),
                    "sparsity": float(np.nanmean(col("sparsity"))) if not np.isnan(col("sparsity")).all() else math.nan,
                    "coef_zero": float(np.nanmean(col("coef_zero"))) if not np.isnan(col("coef_zero")).all() else math.nan})
    return out


def _f(v: float, nd: int = 2) -> str:
    return "" if math.isnan(v) else f"{v:.{nd}f}"


def render(rows: list[dict[str, Any]]) -> str:
    """The Markdown report: per-method table and comparison table."""
    comps = compare(rows)
    lines = [f"# Paired analysis of `{METRIC}` (paired by seed)", "",
             "Per-image predictions are not stored in the eval JSONs (split, checkpoint, epoch, stage, loss, acc1, acc5, "
             "method statistics only), so no bootstrap over test images is computed.", "",
             "| method | n | test final mean | std | test best-ckpt mean | val best mean | sparsity | coef_zero |",
             "|---|---|---|---|---|---|---|---|"]
    lines += [f"| {t['method']} | {t['n']} | {_f(t['mean'])} | {_f(t['std'], 3)} | {_f(t['best_mean'])} | {_f(t['val_mean'])} "
              f"| {_f(t['sparsity'], 3)} | {_f(t['coef_zero'], 3)} |" for t in method_table(rows)]
    missing = [f"{a} vs {b}" for a, b in COMPARISONS if (a, b) not in {(c.a, c.b) for c in comps}]
    lines += ["", f"Holm over the {len(comps)} available comparisons of the family of {len(COMPARISONS)}"
              + (f" (not available yet: {', '.join(missing)})" if missing else "") + f"; alpha {ALPHA}. "
              "Difference = first minus second, in accuracy points; CI is the 95 % t interval of the paired difference.", "",
              "| comparison | n | mean diff | 95 % CI | t-test p | Wilcoxon p | d_z | Holm p | reject |",
              "|---|---|---|---|---|---|---|---|---|"]
    lines += [f"| {c.a} - {c.b} | {c.n} | {c.mean_diff:+.3f} | [{c.ci_low:+.3f}, {c.ci_high:+.3f}] | {c.t_p:.4g} "
              f"| {c.wilcoxon_p:.4g} | {c.dz:+.2f} | {c.holm_p:.4g} | {'yes' if c.reject else 'no'} |" for c in comps]
    return "\n".join(lines) + "\n"
