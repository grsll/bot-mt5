"""Raw broker M1 CSV, symbol metadata, USD calendar, and external GC=F ingestion."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Dict, Tuple

import numpy as np
import pandas as pd

from quant_stack_v6.data_engine.utc_dst import server_epoch_to_utc_epoch_series


def load_symbol_meta(meta_path: Path) -> Dict[str, Any]:
    with open(meta_path, "r", encoding="utf-8") as f:
        return json.load(f)


def load_raw_m1_csv(csv_path: Path, point: float = 0.01, pip_size: float = 0.10) -> pd.DataFrame:
    """Load MT5 raw M1 CSV and normalize server epochs into exact UTC epoch seconds."""
    df = pd.read_csv(
        csv_path,
        sep=";",
        dtype={
            "server_time_epoch": np.int64,
            "server_time_str": str,
            "open": np.float64,
            "high": np.float64,
            "low": np.float64,
            "close": np.float64,
            "tick_volume": np.int64,
            "spread_points": np.int32,
            "real_volume": np.int64,
        },
    )
    df = df.drop_duplicates(subset=["server_time_epoch"], keep="last").sort_values("server_time_epoch")
    df = df.reset_index(drop=True)

    open_utc = server_epoch_to_utc_epoch_series(df["server_time_epoch"].to_numpy())
    df["bar_open_utc"] = open_utc
    df["bar_close_utc"] = open_utc + 60
    df["spread_pips"] = (df["spread_points"].astype(np.float32) * float(point)) / float(pip_size)
    return df


def load_raw_usd_calendar(cal_path: Path) -> pd.DataFrame:
    """Load MT5 exported USD economic calendar events and normalize timestamps to UTC."""
    if not cal_path.exists():
        return pd.DataFrame(columns=["event_id", "time_utc", "importance", "event_name"])
    df = pd.read_csv(cal_path, sep=";", encoding="utf-8", on_bad_lines="skip")
    if df.empty or "time_server_epoch" not in df.columns:
        return pd.DataFrame(columns=["event_id", "time_utc", "importance", "event_name"])
    df = df.dropna(subset=["time_server_epoch"]).copy()
    df["time_server_epoch"] = df["time_server_epoch"].astype(np.int64)
    df["time_utc"] = server_epoch_to_utc_epoch_series(df["time_server_epoch"].to_numpy())
    df["importance"] = pd.to_numeric(df["importance"], errors="coerce").fillna(0).astype(np.int8)
    # Keep only Moderate (>=2) and High (>=3) USD events
    df = df[df["importance"] >= 2].sort_values("time_utc").reset_index(drop=True)
    return df


def load_external_gcf_daily(json_path: Path) -> pd.DataFrame:
    """Load Yahoo Finance COMEX Gold Futures (GC=F) daily OHLC for cross-validation."""
    if not json_path.exists():
        return pd.DataFrame(columns=["date_utc", "open", "high", "low", "close"])
    with open(json_path, "r", encoding="utf-8") as f:
        payload = json.load(f)
    res = payload["chart"]["result"][0]
    ts = np.asarray(res["timestamp"], dtype=np.int64)
    quote = res["indicators"]["quote"][0]
    out = pd.DataFrame(
        {
            "ts_utc": ts,
            "date_utc": pd.to_datetime(ts, unit="s", utc=True).strftime("%Y-%m-%d"),
            "open": np.asarray(quote["open"], dtype=np.float64),
            "high": np.asarray(quote["high"], dtype=np.float64),
            "low": np.asarray(quote["low"], dtype=np.float64),
            "close": np.asarray(quote["close"], dtype=np.float64),
        }
    )
    return out.dropna(subset=["open", "high", "low", "close"]).drop_duplicates("date_utc").reset_index(drop=True)
