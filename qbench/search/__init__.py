"""Random search tooling: a search spec -> validated trials -> hardcoded sbatch scripts, and a read-only result collector."""
from .collect import collect
from .generate import generate
from .spec import SearchSpec, load_spec

__all__ = ["SearchSpec", "collect", "generate", "load_spec"]
