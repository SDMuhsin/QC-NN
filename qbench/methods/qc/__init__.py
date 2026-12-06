"""QC (ours): quasi-cyclic ternary weights + {0, 1} binary activations, from this repository's qc / qc18 / qc18b."""
from .layer import QCConv, qc_layers, qc_proof
from .method import QCMethod, QCParams

__all__ = ["QCConv", "QCMethod", "QCParams", "qc_layers", "qc_proof"]
