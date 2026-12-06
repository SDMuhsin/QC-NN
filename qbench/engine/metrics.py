"""Accuracy and on-device running sums (one host sync per epoch)."""
from __future__ import annotations

import torch


def topk_correct(logits: torch.Tensor, targets: torch.Tensor, ks: tuple[int, ...] = (1, 5)) -> list[torch.Tensor]:
    """Number of samples whose target is in the top-k predictions, for each k (clipped to the class count)."""
    kmax = min(max(ks), logits.shape[1])
    pred = logits.topk(kmax, dim=1).indices
    hit = pred.eq(targets[:, None])
    return [hit[:, :min(k, kmax)].any(dim=1).sum() for k in ks]


class RunningSums:
    """Sums of named scalar tensors kept on device; :meth:`means` divides by the sample count."""

    def __init__(self) -> None:
        self.sums: dict[str, torch.Tensor] = {}
        self.count = 0

    def add(self, n: int, **values: torch.Tensor) -> None:
        """Add per-batch totals (already multiplied by the batch size where they are means)."""
        for k, v in values.items():
            v = v.detach().float()
            self.sums[k] = self.sums[k] + v if k in self.sums else v
        self.count += n

    def means(self) -> dict[str, float]:
        """Per-sample means as python floats."""
        return {k: float(v) / max(1, self.count) for k, v in self.sums.items()}
