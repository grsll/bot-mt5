"""Canonical Parquet builder (M1/M5/M15/H1/H4 + macro news shield flags)."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Dict

import numpy as np
import pandas as pd

from quant_stack_v6.data_engine.utc_dst import classify_session_utc_vectorized


TIMEFRAME_SECONDS = {
    "M1": 60,
    "M5": 300,
    "M15": 900,
    "H1": 3600,
    "H4": 14400,
}


def compute_news_shield_mask(
    bar_close_utc: np.ndarray,
    cal_df: pd.DataFrame,
    before_min: int = 30,
    after_min: int = 15,
) -> np.ndarray:
    """Mark bars falling inside [event_utc - before_min, event_utc + after_min] for USD High-Impact events."""
    mask = np.zeros(len(bar_close_utc), dtype=bool)
    if cal_df is None or cal_df.empty:
        return mask
    high_events = cal_df.loc[cal_df["importance"] >= 3, "time_utc"].to_numpy(dtype=np.int64)
    if len(high_events) == 0:
        return mask

    before_sec = int(before_min) * 60
    after_sec = int(after_min) * 60
    # Vectorized window check via searchsorted
    events = np.sort(high_events)
    idx = np.searchsorted(events, bar_close_utc, side="right")
    # Check previous event (idx - 1) for post-release window and next event (idx) for pre-release window
    has_prev = idx > 0
    prev_diff = np.where(has_prev, bar_close_utc - events[np.maximum(0, idx - 1)], 10**9)
    has_next = idx < len(events)
    next_diff = np.where(has_next, events[np.minimum(len(events) - 1, idx)] - bar_close_utc, 10**9)
    mask = (prev_diff <= after_sec) | (next_diff <= before_sec)
    return mask


def resample_m1_to_tf(
    df_m1: pd.DataFrame,
    tf_name: str,
    cal_df: pd.DataFrame | None = None,
    before_min: int = 30,
    after_min: int = 15,
) -> pd.DataFrame:
    """Resample canonical M1 bars strictly on UTC boundaries with exact bar_open_utc & bar_close_utc."""
    sec = TIMEFRAME_SECONDS[tf_name]
    if tf_name == "M1":
        out = df_m1[
            [
                "bar_open_utc",
                "bar_close_utc",
                "open",
                "high",
                "low",
                "close",
                "tick_volume",
                "spread_pips",
                "session_id",
                "is_rollover_bar",
                "is_suspect_spike",
            ]
        ].copy()
        if cal_df is not None:
            out["is_news_shield"] = compute_news_shield_mask(
                out["bar_close_utc"].to_numpy(), cal_df, before_min, after_min
            )
        else:
            out["is_news_shield"] = False
        return out

    bucket_open = (df_m1["bar_open_utc"].to_numpy() // sec) * sec
    tmp = df_m1.assign(bucket_open=bucket_open)
    agg = (
        tmp.groupby("bucket_open", sort=True)
        .agg(
            open=("open", "first"),
            high=("high", "max"),
            low=("low", "min"),
            close=("close", "last"),
            tick_volume=("tick_volume", "sum"),
            spread_pips=("spread_pips", "median"),
            is_suspect_spike=("is_suspect_spike", "any"),
            m1_count=("bar_open_utc", "count"),
        )
        .reset_index()
        .rename(columns={"bucket_open": "bar_open_utc"})
    )
    agg["bar_close_utc"] = agg["bar_open_utc"] + sec
    agg["session_id"] = classify_session_utc_vectorized(agg["bar_open_utc"].to_numpy())
    agg["is_rollover_bar"] = agg["session_id"] == 0
    if cal_df is not None:
        agg["is_news_shield"] = compute_news_shield_mask(
            agg["bar_close_utc"].to_numpy(), cal_df, before_min, after_min
        )
    else:
        agg["is_news_shield"] = False
    return agg


def save_canonical_bundle(
    df_m1_clean: pd.DataFrame,
    cal_df: pd.DataFrame,
    quality_report: Dict[str, Any],
    out_dir: Path,
    before_min: int = 30,
    after_min: int = 15,
) -> Dict[str, int]:
    """Write M1/M5/M15/H1/H4 canonical Parquet files, calendar Parquet, and quality report."""
    out_dir.mkdir(parents=True, exist_ok=True)
    counts: Dict[str, int] = {}
    for tf in ("M1", "M5", "M15", "H1", "H4"):
        tf_df = resample_m1_to_tf(df_m1_clean, tf, cal_df, before_min, after_min)
        tf_df.to_parquet(out_dir / f"xauusd_{tf.lower()}_canonical.parquet", index=False, compression="zstd")
        counts[tf] = int(len(tf_df))

    cal_df.to_parquet(out_dir / "macro_events_usd_utc.parquet", index=False, compression="zstd")
    quality_report["canonical_bar_counts"] = counts
    quality_report["usd_calendar_events"] = int(len(cal_df))
    quality_report["usd_high_impact_events"] = int((cal_df["importance"] >= 3).sum()) if not cal_df.empty else 0

    with open(out_dir / "data_quality_report.json", "w", encoding="utf-8") as f:
        json.dump(quality_report, f, indent=2)
    return counts
