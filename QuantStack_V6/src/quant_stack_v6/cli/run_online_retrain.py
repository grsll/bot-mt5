"""CLI entry point for Scheduled Semi-Online Rolling ML Retrain."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

from quant_stack_v6.config import ROOT_DIR
from quant_stack_v6.sidecar.online_retrainer import run_rolling_retrain


def main() -> None:
    parser = argparse.ArgumentParser(description="Run QUANT-STACK V6.0 semi-online rolling ML retrain")
    parser.add_argument("--min-new-trades", type=int, default=15, help="Min new live trades before retraining")
    parser.add_argument("--force", action="store_true", help="Force retrain regardless of new live trade count")
    parser.add_argument("--force-promote", action="store_true", help="Force promote candidate bundle")
    parser.add_argument(
        "--reload-url",
        type=str,
        default="http://127.0.0.1:8765/v1/admin/reload",
        help="Sidecar admin reload endpoint",
    )
    args = parser.parse_args()

    mt5_files = Path(os.environ.get("QS6_MT5_FILES_DIR", "/opt/mt5/mt5/MQL5/Files"))
    seed_npz = ROOT_DIR / "data" / "datasets" / "v6_seed_dataset.npz"
    live_store = ROOT_DIR / "data" / "live" / "qs6_labeled_live_trades.jsonl"
    models_root = ROOT_DIR / "models"

    result = run_rolling_retrain(
        seed_npz_path=seed_npz,
        mt5_files_dir=mt5_files,
        live_store_path=live_store,
        models_root=models_root,
        min_new_live_trades=args.min_new_trades,
        force=args.force,
        force_promote=args.force_promote,
        reload_url=args.reload_url,
    )
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
