"""Grid summary table and automatic anomaly checks (``python -m qbench report``)."""
from .anomalies import Anomaly, check
from .collect import RunSummary, collect
from .render import write_report

__all__ = ["Anomaly", "RunSummary", "check", "collect", "write_report"]
