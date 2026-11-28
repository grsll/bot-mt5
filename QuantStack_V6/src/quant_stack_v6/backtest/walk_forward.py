"""Holdout Vault Lock, Purged & Embargoed Walk-Forward Splits, and Monte Carlo Simulation."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, List, Tuple

import numpy as np
import pandas as pd


@dataclass(frozen=True)
class HoldoutSplit:
    dev_end_utc: int
    holdout_start_utc: int
    holdout_end_utc: int


def create_or_load_holdout_split(
    min_utc: int,
    max_utc: int,
    holdout_days: int = 180,
    lock_path: Path | None = None,
) -> HoldoutSplit:
    """Lock the final `holdout_days` as an untouched Phase 5 Holdout Vault."""
    if lock_path and lock_path.exists():
        data = json.loads(lock_path.read_text(encoding="utf-8"))
        return HoldoutSplit(
            dev_end_utc=int(data["dev_end_utc"]),
            holdout_start_utc=int(data["holdout_start_utc"]),
            holdout_end_utc=int(data["holdout_end_utc"]),
        )

    holdout_start = int(max_utc - holdout_days * 86400)
    split = HoldoutSplit(
        dev_end_utc=holdout_start,
        holdout_start_utc=holdout_start,
        holdout_end_utc=int(max_utc),
    )
    if lock_path:
        lock_path.parent.mkdir(parents=True, exist_ok=True)
        lock_path.write_text(
            json.dumps(
                {
                    "status": "LOCKED_FOR_PHASE_5",
                    "min_utc": int(min_utc),
                    "dev_end_utc": split.dev_end_utc,
                    "holdout_start_utc": split.holdout_start_utc,
                    "holdout_end_utc": split.holdout_end_utc,
                    "holdout_days": int(holdout_days),
                },
                indent=2,
            ),
            encoding="utf-8",
        )
    return split


def generate_purged_walk_forward_splits(
    entry_utc: np.ndarray,
    exit_utc: np.ndarray,
    train_days: int = 365,
    test_days: int = 90,
    purge_embargo_days: int = 7,
) -> List[Tuple[np.ndarray, np.ndarray]]:
    """Generate expanding-window Purged & Embargoed Walk-Forward (train_idx, test_idx) folds.

    Enforces strictly:
      1. Zero interval overlap (any train trade whose exit_utc >= test_start is purged).
      2. Embargo gap of `purge_embargo_days` before test_start.
    """
    n = len(entry_utc)
    if n < 20:
        return []

    t_min = int(entry_utc.min())
    t_max = int(entry_utc.max())
    embargo_sec = int(purge_embargo_days) * 86400
    train_sec = int(train_days) * 86400
    test_sec = int(test_days) * 86400

    folds: List[Tuple[np.ndarray, np.ndarray]] = []
    cur_test_start = t_min + train_sec
    while cur_test_start < t_max:
        cur_test_end = min(t_max + 1, cur_test_start + test_sec)
        cutoff_train_exit = cur_test_start - embargo_sec

        tr_idx = np.where(exit_utc <= cutoff_train_exit)[0]
        va_idx = np.where((entry_utc >= cur_test_start) & (entry_utc < cur_test_end))[0]

        if len(tr_idx) >= 30 and len(va_idx) >= 10:
            # Hard assertion against overlap leakage
            assert int(exit_utc[tr_idx].max()) + embargo_sec <= int(entry_utc[va_idx].min())
            folds.append((tr_idx, va_idx))

        cur_test_start += test_sec
    return folds


def run_monte_carlo_bootstrap(
    trades_df: pd.DataFrame,
    n_runs: int = 10000,
    initial_balance_usc: float = 10000.0,
    seed: int = 42,
) -> Dict[str, Any]:
    """Run 10,000-iteration trade-order shuffle + block-bootstrap on realized net_usc."""
    if trades_df.empty or len(trades_df) < 10:
        return {"runs": 0}

    rng = np.random.default_rng(seed)
    pls = trades_df["net_usc"].to_numpy(dtype=np.float64)
    n = len(pls)

    # Vectorized block bootstrap (block size = 5 trades) to preserve volatility clustering
    block_size = min(5, n)
    n_blocks = int(np.ceil(n / block_size))
    max_start = max(1, n - block_size + 1)

    max_dds = np.empty(n_runs, dtype=np.float64)
    pfs = np.empty(n_runs, dtype=np.float64)
    finals = np.empty(n_runs, dtype=np.float64)

    for r in range(n_runs):
        starts = rng.integers(0, max_start, size=n_blocks)
        idx = np.concatenate([np.arange(s, s + block_size) for s in starts])[:n]
        sim_pl = pls[idx]
        bal = initial_balance_usc + np.cumsum(sim_pl)
        hwm = np.maximum.accumulate(np.insert(bal, 0, initial_balance_usc))[1:]
        dd_pct = np.where(hwm > 0, (hwm - bal) / hwm, 0.0) * 100.0
        max_dds[r] = float(dd_pct.max())
        finals[r] = float(bal[-1] - initial_balance_usc)
        gw = float(sim_pl[sim_pl > 0].sum())
        gl = float(np.abs(sim_pl[sim_pl <= 0].sum()))
        pfs[r] = (gw / gl) if gl > 1e-9 else 99.0

    return {
        "runs": n_runs,
        "block_size": block_size,
        "net_usc_p05": round(float(np.percentile(finals, 5)), 2),
        "net_usc_p50": round(float(np.percentile(finals, 50)), 2),
        "net_usc_p95": round(float(np.percentile(finals, 95)), 2),
        "pf_p05": round(float(np.percentile(pfs, 5)), 3),
        "pf_p50": round(float(np.percentile(pfs, 50)), 3),
        "max_dd_pct_p50": round(float(np.percentile(max_dds, 50)), 2),
        "max_dd_pct_p95": round(float(np.percentile(max_dds, 95)), 2),
        "max_dd_pct_p99": round(float(np.percentile(max_dds, 99)), 2),
        "prob_profit_pct": round(float(np.mean(finals > 0.0) * 100.0), 2),
        "prob_dd_gt_15pct": round(float(np.mean(max_dds >= 15.0) * 100.0), 2),
    }
