"""Knowledge distillation available to every method (``distill.enabled``)."""
from .distiller import Distiller, FeatureTerm
from .kd import kd_kl
from .teacher import load_teacher, teacher_path

__all__ = ["Distiller", "FeatureTerm", "kd_kl", "load_teacher", "teacher_path"]
