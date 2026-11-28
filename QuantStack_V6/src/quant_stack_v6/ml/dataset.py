"""Dataset & Causal 16-Bar M15 Sequence Builder for 8-Model Benchmark (Dev Window Only)."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import List, Tuple

import numpy as np
import pandas as pd

from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS


ML_TABULAR_FEATURES: List[str] = list(CANONICAL_FEATURE_COLUMNS) + [
    "playbook_code",
    "dir_code",
    "planned_rr",
]


@dataclass
class BenchmarkDataset:
    df_trades: pd.DataFrame
    X_tab: np.ndarray
    X_seq: np.ndarray  # shape: (N, seq_len, F_seq) strictly causal <= decision_utc
    y: np.ndarray
    net_r: np.ndarray
    entry_utc: np.ndarray
    exit_utc: np.ndarray
    feature_names: List[str]


def load_benchmark_dataset(
    ml_dataset_path: Path,
    m15_canonical_path: Path,
    seq_len: int = 16,
) -> BenchmarkDataset:
    """Build synchronized tabular + causal sequence datasets for fair tree vs DL benchmark."""
    df = pd.read_parquet(ml_dataset_path).sort_values("entry_utc").reset_index(drop=True)
    m15 = pd.read_parquet(m15_canonical_path).sort_values("bar_close_utc").reset_index(drop=True)

    # Compute causal stationary per-bar M15 sequence channels
    c = m15["close"].to_numpy(dtype=np.float64)
    o = m15["open"].to_numpy(dtype=np.float64)
    h = m15["high"].to_numpy(dtype=np.float64)
    l = m15["low"].to_numpy(dtype=np.float64)
    sp = m15["spread_pips"].to_numpy(dtype=np.float64)
    close_utc = m15["bar_close_utc"].to_numpy(dtype=np.int64)

    prev_c = np.roll(c, 1)
    prev_c[0] = c[0]
    tr = np.maximum(h - l, np.maximum(np.abs(h - prev_c), np.abs(l - prev_c)))
    atr14 = pd.Series(tr).ewm(alpha=1.0 / 14.0, adjust=False, min_periods=1).mean().clip(lower=0.10).to_numpy()
    log_ret = np.log(np.maximum(c, 1e-6) / np.maximum(prev_c, 1e-6)) * 100.0
    rng_atr = np.clip((h - l) / atr14, 0.0, 5.0)
    body_r = np.clip((c - o) / np.maximum(h - l, 1e-6), -1.0, 1.0)
    close_pos = np.clip((c - l) / np.maximum(h - l, 1e-6), 0.0, 1.0)
    sp_norm = np.clip(sp / 3.0, 0.0, 5.0)

    # Channel matrix (T, 5)
    seq_channels = np.column_stack([log_ret, rng_atr, body_r, close_pos, sp_norm]).astype(np.float32)

    # Map each trade entry_utc to the exact closed M15 bar index (bar_close_utc <= entry_utc)
    idx_end = np.searchsorted(close_utc, df["entry_utc"].to_numpy(dtype=np.int64), side="right") - 1
    n_trades = len(df)
    X_seq = np.zeros((n_trades, seq_len, seq_channels.shape[1]), dtype=np.float32)
    dir_sign = np.where(df["dir_code"].to_numpy() == 1, 1.0, -1.0).astype(np.float32)

    for i in range(n_trades):
        end_i = int(idx_end[i])
        if end_i >= seq_len - 1:
            win = seq_channels[end_i - seq_len + 1 : end_i + 1].copy()
            # Direction-align log_ret & body_r for BUY vs SELL symmetry
            win[:, 0] *= dir_sign[i]
            win[:, 2] *= dir_sign[i]
            X_seq[i] = win

    X_tab = df[ML_TABULAR_FEATURES].to_numpy(dtype=np.float32)
    X_tab = np.nan_to_num(X_tab, nan=0.0, posinf=0.0, neginf=0.0)

    return BenchmarkDataset(
        df_trades=df,
        X_tab=X_tab,
        X_seq=X_seq,
        y=df["label_win"].to_numpy(dtype=np.int32),
        net_r=df["net_r"].to_numpy(dtype=np.float64),
        entry_utc=df["entry_utc"].to_numpy(dtype=np.int64),
        exit_utc=df["exit_utc"].to_numpy(dtype=np.int64),
        feature_names=ML_TABULAR_FEATURES,
    )
