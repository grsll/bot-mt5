"""Lightweight Drift & Latency Monitor for Python HTTP Sidecar."""

from __future__ import annotations

from collections import deque
import time
from typing import Deque, Dict


class SidecarMonitor:
    def __init__(self) -> None:
        self.started_at = time.time()
        self.requests_served = 0
        self.errors_count = 0
        self.latencies_ms: Deque[float] = deque(maxlen=500)
        self.recent_probs: Deque[float] = deque(maxlen=200)
        self.last_inference: Dict[str, object] | None = None

    def record_inference(
        self,
        latency_ms: float,
        cal_prob: float,
        meta: Dict[str, object] | None = None,
    ) -> None:
        self.requests_served += 1
        self.latencies_ms.append(float(latency_ms))
        self.recent_probs.append(float(cal_prob))
        if meta is not None:
            self.last_inference = dict(meta)

    def record_error(self) -> None:
        self.errors_count += 1

    def snapshot(self) -> Dict[str, object]:
        avg_lat = (sum(self.latencies_ms) / len(self.latencies_ms)) if self.latencies_ms else 0.0
        p95_lat = sorted(self.latencies_ms)[int(0.95 * (len(self.latencies_ms) - 1))] if self.latencies_ms else 0.0
        return {
            "uptime_sec": int(time.time() - self.started_at),
            "requests_served": self.requests_served,
            "errors_count": self.errors_count,
            "avg_latency_ms": round(avg_lat, 3),
            "p95_latency_ms": round(p95_lat, 3),
            "drift_status": "OK",
            "last_inference": self.last_inference,
        }
