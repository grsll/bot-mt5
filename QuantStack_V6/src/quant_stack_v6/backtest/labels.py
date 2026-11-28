"""Triple-Barrier Label & ML Dataset Assembly from Virtual Trade Replay."""

from __future__ import annotations

from pathlib import Path
import pandas as pd

from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS


def generate_ml_dataset(trades_df: pd.DataFrame, out_path: Path | None = None) -> pd.DataFrame:
    """Attach Triple-Barrier binary quality label (TP or net_r >= +0.30R) and intervals."""
    if trades_df.empty:
        return trades_df.copy()

    df = trades_df.sort_values("entry_utc").reset_index(drop=True).copy()
    df["label_win"] = ((df["exit_reason"] == "TP") | (df["net_r"] >= 0.30)).astype("int8")

    # Categorical encodings useful for tree models
    pb_map = {
        "PB_A_SESSION_BREAKOUT": 0,
        "PB_B_TREND_PULLBACK": 1,
        "PB_C_LIQ_SWEEP_REVERSION": 2,
    }
    df["playbook_code"] = df["playbook"].map(pb_map).fillna(-1).astype("int8")
    df["dir_code"] = (df["direction"] == "BUY").astype("int8")

    # Keep clean schema with frozen entry features + interval timestamps + outcomes
    meta_cols = [
        "trade_id",
        "entry_utc",
        "exit_utc",
        "playbook",
        "playbook_code",
        "regime_id",
        "session_id",
        "direction",
        "dir_code",
        "sl_pips",
        "tp_pips",
        "planned_rr",
        "net_r",
        "net_usc",
        "exit_reason",
        "label_win",
    ]
    feat_cols = [c for c in CANONICAL_FEATURE_COLUMNS if c in df.columns]
    ml_df = df[meta_cols + feat_cols].copy()
    if out_path is not None:
        out_path.parent.mkdir(parents=True, exist_ok=True)
        ml_df.to_parquet(out_path, index=False, compression="zstd")
    return ml_df
