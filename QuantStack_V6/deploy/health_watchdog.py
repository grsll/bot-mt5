"""Lightweight health & freshness watchdog for QUANT-STACK V6.0 Shadow/Live runtime."""

from __future__ import annotations

import json
import sys
import time
import urllib.request
from pathlib import Path


def check_sidecar(url: str = "http://127.0.0.1:8765/v1/health", timeout: float = 2.0) -> dict:
    with urllib.request.urlopen(url, timeout=timeout) as resp:
        if resp.status != 200:
            raise RuntimeError(f"Sidecar unhealthy HTTP {resp.status}")
        return json.loads(resp.read().decode("utf-8"))


def check_ea_heartbeat(hb_path: Path, max_age_sec: int = 120) -> dict:
    if not hb_path.exists():
        raise FileNotFoundError(f"Missing EA heartbeat: {hb_path}")
    data = json.loads(hb_path.read_text(encoding="utf-8"))
    age = int(time.time()) - int(data.get("utc", 0))
    if age > max_age_sec:
        raise RuntimeError(f"EA heartbeat stale ({age}s > {max_age_sec}s)")
    return {"age_sec": age, **data}


def main() -> int:
    hb_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/opt/quant_stack_v6/mt5/MQL5/Files/qs6_heartbeat.json")
    try:
        sc = check_sidecar()
        hb = check_ea_heartbeat(hb_path)
        print(json.dumps({"status": "OK", "sidecar": sc, "ea": hb}))
        return 0
    except Exception as exc:
        print(json.dumps({"status": "ALERT", "error": str(exc)}))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
