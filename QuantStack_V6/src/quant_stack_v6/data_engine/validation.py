"""Data integrity validation, bad-tick quarantine, gap audit, and external GC=F verification."""

from __future__ import annotations

from typing import Any, Dict, Tuple

import numpy as np
import pandas as pd

from quant_stack_v6.data_engine.utc_dst import SessionId, SESSION_NAMES, classify_session_utc_vectorized


def validate_and_clean_m1(
    df_m1: pd.DataFrame,
    df_gcf: pd.DataFrame | None = None,
) -> Tuple[pd.DataFrame, Dict[str, Any]]:
    """Validate OHLC invariants, UTC monotonicity, gap taxonomy, and quarantine bad ticks."""
    df = df_m1.sort_values("bar_open_utc").drop_duplicates(subset=["bar_open_utc"], keep="last").reset_index(drop=True)

    # 1. OHLC invariants
    valid_ohlc = (
        (df["low"] > 0.0)
        & (df["open"] > 0.0)
        & (df["high"] >= df[["open", "close"]].max(axis=1) - 1e-9)
        & (df["low"] <= df[["open", "close"]].min(axis=1) + 1e-9)
        & (df["spread_pips"] >= 0.0)
    )
    dropped_invalid_ohlc = int((~valid_ohlc).sum())
    df = df.loc[valid_ohlc].reset_index(drop=True)

    # 2. Monotonicity check
    open_utc = df["bar_open_utc"].to_numpy()
    if len(open_utc) > 1:
        assert np.all(np.diff(open_utc) > 0), "Non-monotonic bar_open_utc detected after dedup"

    # 3. Classify institutional sessions & rollover flags
    session_ids = classify_session_utc_vectorized(open_utc)
    df["session_id"] = session_ids
    df["is_rollover_bar"] = session_ids == int(SessionId.ROLLOVER_DEAD)

    # 4. Bad-tick / suspect-spike quarantine using rolling 240-bar (~4h) median range
    bar_range = (df["high"] - df["low"]).to_numpy()
    roll_med_range = (
        pd.Series(bar_range)
        .rolling(240, min_periods=1)
        .median()
        .clip(lower=0.50)
        .to_numpy()
    )
    # A single M1 candle > 25x rolling median M1 range (outside normal volatility) is suspect
    # unless confirmed by high daily range; still flagged for inspection.
    suspect_spike = bar_range > (25.0 * roll_med_range)
    df["is_suspect_spike"] = suspect_spike

    # 5. Intraday gap audit (> 5 min gap outside weekend / rollover)
    diffs = np.diff(open_utc, prepend=open_utc[0] - 60)
    gap_mask = diffs > 300
    dt_utc = pd.to_datetime(open_utc, unit="s", utc=True)
    # Normal weekend gap is ~47h-50h ending Sunday evening; holiday gaps also occur around Dec 25 / Jan 1
    intraday_gaps = int(np.sum(gap_mask & (diffs < 12 * 3600) & (~df["is_rollover_bar"].to_numpy())))
    weekend_or_holiday_gaps = int(np.sum(diffs >= 12 * 3600))

    # 6. Spread profile per session
    spread_by_session: Dict[str, Dict[str, float]] = {}
    for sid, sname in SESSION_NAMES.items():
        sub = df.loc[df["session_id"] == int(sid), "spread_pips"]
        if len(sub) > 0:
            spread_by_session[sname] = {
                "bars": int(len(sub)),
                "median_spread_pips": round(float(sub.median()), 3),
                "p95_spread_pips": round(float(sub.quantile(0.95)), 3),
            }

    # 7. UTC alignment sanity: average M1 range by UTC hour (expect peaks at 07-09 and 12-16 UTC)
    hourly_range = (
        pd.DataFrame({"hour": dt_utc.hour, "range": bar_range})
        .groupby("hour")["range"]
        .mean()
        .round(4)
        .to_dict()
    )

    # 8. Cross-check daily closes against external COMEX GC=F
    external_check: Dict[str, Any] = {"available": False}
    if df_gcf is not None and not df_gcf.empty:
        xau_daily = (
            pd.DataFrame({"date_utc": dt_utc.strftime("%Y-%m-%d"), "close": df["close"].to_numpy()})
            .groupby("date_utc")["close"]
            .last()
            .reset_index()
        )
        merged = pd.merge(xau_daily, df_gcf, on="date_utc", suffixes=("_valetax", "_gcf"))
        if len(merged) >= 10:
            ret_v = merged["close_valetax"].pct_change().dropna()
            ret_g = merged["close_gcf"].pct_change().dropna()
            corr = float(ret_v.corr(ret_g)) if len(ret_v) > 5 else 0.0
            basis = (merged["close_gcf"] - merged["close_valetax"]).abs()
            external_check = {
                "available": True,
                "overlap_days": int(len(merged)),
                "daily_return_corr": round(corr, 5),
                "median_abs_basis_usd": round(float(basis.median()), 2),
                "p95_abs_basis_usd": round(float(basis.quantile(0.95)), 2),
            }

    report: Dict[str, Any] = {
        "total_clean_m1_bars": int(len(df)),
        "dropped_invalid_ohlc": dropped_invalid_ohlc,
        "suspect_spike_bars": int(suspect_spike.sum()),
        "intraday_gaps_gt5m": intraday_gaps,
        "weekend_or_holiday_gaps": weekend_or_holiday_gaps,
        "first_bar_utc": dt_utc[0].isoformat() if len(df) else None,
        "last_bar_utc": dt_utc[-1].isoformat() if len(df) else None,
        "coverage_days": round((int(open_utc[-1]) - int(open_utc[0])) / 86400.0, 1) if len(df) > 1 else 0.0,
        "spread_by_session": spread_by_session,
        "mean_m1_range_by_utc_hour": {str(k): float(v) for k, v in hourly_range.items()},
        "external_gcf_crosscheck": external_check,
    }
    return df, report
