"""Logit distillation loss (Hinton et al. 2015), as in this repository's QC recipe (qc18 / qc18b ``--kd``)."""
from __future__ import annotations

import torch
import torch.nn.functional as F


def kd_kl(student_logits: torch.Tensor, teacher_logits: torch.Tensor, temperature: float) -> torch.Tensor:
    """``T^2 * KL(softmax(teacher / T) || softmax(student / T))``, batch mean, computed in fp32."""
    t = temperature
    return t * t * F.kl_div(F.log_softmax(student_logits.float() / t, 1), F.log_softmax(teacher_logits.float() / t, 1),
                            reduction="batchmean", log_target=True)
