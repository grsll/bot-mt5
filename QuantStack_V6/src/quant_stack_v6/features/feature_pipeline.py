"""Strictly causal Multi-Timeframe Feature Pipeline (Zero Look-Ahead)."""

from __future__ import annotations

import hashlib
import json
from typing import List, Tuple

import numpy as np
import pandas as pd

from quant_stack_v6.data_engine.utc_dst import SessionId
from quant_stack_v6.features.indicators import (
    adx_wilder,
    atr_wilder,
    bollinger_bands,
    compute_intraday_session_vwap,
    ema,
    kaufman_er,
    rolling_percentile_rank,
    rsi_wilder,
)
from quant_stack_v6.features.regime import classify_regime_vectorized


CANONICAL_FEATURE_COLUMNS: List[str] = [
    # 1. Trend & HTF structure
    "ema50_200_dist_h1_atr",
    "h1_ema50_slope_atr",
    "h4_ema50_200_dist_atr",
    "adx14_h1_norm",
    "di_diff_h1_norm",
    "kaufman_er_h1",
    "dist_to_asia_high_atr",
    "dist_to_asia_low_atr",
    "dist_to_pdh_atr",
    "dist_to_pdl_atr",
    # 2. Local price action & momentum
    "ema20_dist_m15_atr",
    "ema50_dist_m15_atr",
    "rsi14_m15_norm",
    "rsi14_dir_aligned",
    "body_to_range_ratio",
    "upper_wick_ratio",
    "lower_wick_ratio",
    "bar_range_to_atr",
    "zscore_vwap_m15",
    # 3. Volatility & microstructure
    "atr_ratio_m15_50",
    "atr_ratio_h1_100",
    "bb_width_pct_rank_100",
    "spread_to_atr_ratio",
    "spread_to_session_median",
    # 4. Cyclical session & calendar
    "utc_hour_sin",
    "utc_hour_cos",
    "session_id_norm",
    "is_friday",
]


def get_feature_schema_hash() -> str:
    payload = json.dumps({"version": "6.0.0", "features": CANONICAL_FEATURE_COLUMNS}, sort_keys=True)
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()[:16]


def _compute_htf_features(df_h1: pd.DataFrame, df_h4: pd.DataFrame) -> Tuple[pd.DataFrame, pd.DataFrame]:
    h1 = df_h1.sort_values("bar_close_utc").reset_index(drop=True).copy()
    h1_atr = atr_wilder(h1["high"], h1["low"], h1["close"], 14).clip(lower=0.10)
    h1_ema50 = ema(h1["close"], 50)
    h1_ema200 = ema(h1["close"], 200)
    h1_adx, h1_pdi, h1_mdi = adx_wilder(h1["high"], h1["low"], h1["close"], 14)

    h1_slope = (h1_ema50 - h1_ema50.shift(3)) / h1_atr
    slope_1 = h1_ema50 - h1_ema50.shift(1)
    slope_2 = h1_ema50.shift(1) - h1_ema50.shift(2)
    slope_3 = h1_ema50.shift(2) - h1_ema50.shift(3)
    slope_consistent = ((slope_1 > 0) & (slope_2 > 0) & (slope_3 > 0)) | (
        (slope_1 < 0) & (slope_2 < 0) & (slope_3 < 0)
    )

    h1_out = pd.DataFrame(
        {
            "h1_close_utc": h1["bar_close_utc"],
            "h1_atr": h1_atr,
            "h1_ema50": h1_ema50,
            "h1_ema200": h1_ema200,
            "ema50_200_dist_h1_atr": ((h1_ema50 - h1_ema200) / h1_atr).fillna(0.0).clip(-8.0, 8.0),
            "h1_ema50_slope_atr": h1_slope.fillna(0.0).clip(-5.0, 5.0),
            "h1_slope_3bar_consistent": slope_consistent.fillna(False),
            "adx14_h1": h1_adx.fillna(0.0),
            "adx14_h1_norm": (h1_adx / 50.0).fillna(0.0).clip(0.0, 2.0),
            "di_diff_h1_norm": ((h1_pdi - h1_mdi) / 50.0).fillna(0.0).clip(-2.0, 2.0),
            "kaufman_er_h1": kaufman_er(h1["close"], 20),
            "atr_ratio_h1_100": (h1_atr / h1_atr.rolling(100, min_periods=1).median().clip(lower=0.10))
            .fillna(1.0)
            .clip(0.2, 5.0),
        }
    )

    h4 = df_h4.sort_values("bar_close_utc").reset_index(drop=True).copy()
    h4_atr = atr_wilder(h4["high"], h4["low"], h4["close"], 14).clip(lower=0.10)
    h4_ema50 = ema(h4["close"], 50)
    h4_ema200 = ema(h4["close"], 200)
    h4_out = pd.DataFrame(
        {
            "h4_close_utc": h4["bar_close_utc"],
            "h4_ema50_200_dist_atr": ((h4_ema50 - h4_ema200) / h4_atr).fillna(0.0).clip(-8.0, 8.0),
        }
    )
    return h1_out, h4_out


def _compute_session_levels_causal(df_m15: pd.DataFrame) -> pd.DataFrame:
    """Compute causal Previous Day High/Low (PDH/PDL), Daily ATR, and Asian Session High/Low."""
    open_utc = df_m15["bar_open_utc"].to_numpy(dtype=np.int64)
    high = df_m15["high"].to_numpy(dtype=np.float64)
    low = df_m15["low"].to_numpy(dtype=np.float64)
    close = df_m15["close"].to_numpy(dtype=np.float64)
    sids = df_m15["session_id"].to_numpy(dtype=np.int8)

    dt_utc = pd.to_datetime(open_utc, unit="s", utc=True)
    utc_day = (open_utc // 86400).astype(np.int64)
    utc_min = (dt_utc.hour * 60 + dt_utc.minute).to_numpy()

    n = len(df_m15)
    pdh = np.full(n, np.nan, dtype=np.float64)
    pdl = np.full(n, np.nan, dtype=np.float64)
    asia_high = np.full(n, np.nan, dtype=np.float64)
    asia_low = np.full(n, np.nan, dtype=np.float64)
    asia_valid = np.zeros(n, dtype=bool)
    daily_atr_est = np.full(n, 25.0, dtype=np.float64)  # fallback $25/day

    cur_day = -1
    day_h = -1e18
    day_l = 1e18
    prev_day_h = np.nan
    prev_day_l = np.nan
    prev_day_c = np.nan
    tr_hist: List[float] = []

    cur_asia_h = -1e18
    cur_asia_l = 1e18
    cur_asia_bars = 0

    for i in range(n):
        d = utc_day[i]
        if d != cur_day:
            if cur_day != -1 and day_h > day_l:
                tr_d = max(day_h - day_l, abs(day_h - prev_day_c) if not np.isnan(prev_day_c) else 0.0)
                tr_hist.append(tr_d)
                prev_day_h = day_h
                prev_day_l = day_l
                prev_day_c = close[i - 1]
            cur_day = d
            day_h = high[i]
            day_l = low[i]
            cur_asia_h = -1e18
            cur_asia_l = 1e18
            cur_asia_bars = 0
        else:
            if high[i] > day_h:
                day_h = high[i]
            if low[i] < day_l:
                day_l = low[i]

        pdh[i] = prev_day_h
        pdl[i] = prev_day_l
        if len(tr_hist) >= 5:
            daily_atr_est[i] = float(np.mean(tr_hist[-14:]))

        # Asian accumulation window: 00:00 - 06:45 UTC (before London Open)
        if sids[i] == int(SessionId.ASIA) and utc_min[i] < 6 * 60 + 45:
            cur_asia_h = max(cur_asia_h, high[i])
            cur_asia_l = min(cur_asia_l, low[i])
            cur_asia_bars += 1

        if cur_asia_bars >= 8 and cur_asia_h > cur_asia_l:
            asia_high[i] = cur_asia_h
            asia_low[i] = cur_asia_l
            asia_valid[i] = True

    return pd.DataFrame(
        {
            "pdh": pdh,
            "pdl": pdl,
            "asia_high": asia_high,
            "asia_low": asia_low,
            "asia_valid": asia_valid,
            "daily_atr_est": daily_atr_est,
        },
        index=df_m15.index,
    )


def build_causal_m15_feature_frame(
    df_m15: pd.DataFrame,
    df_h1: pd.DataFrame,
    df_h4: pd.DataFrame,
    max_spread_pips: float = 4.50,
    max_spread_mult: float = 1.60,
) -> pd.DataFrame:
    """Build strictly closed-bar causal feature DataFrame on M15 decision grid."""
    m15 = df_m15.sort_values("bar_close_utc").reset_index(drop=True).copy()
    h1_feat, h4_feat = _compute_htf_features(df_h1, df_h4)

    # Strictly causal backward merge_asof on bar_close_utc:
    # An H1/H4 bar is NEVER visible at M15 bar_close_utc unless htf.bar_close_utc <= m15.bar_close_utc
    m15 = pd.merge_asof(
        m15,
        h1_feat,
        left_on="bar_close_utc",
        right_on="h1_close_utc",
        direction="backward",
        allow_exact_matches=True,
    )
    m15 = pd.merge_asof(
        m15,
        h4_feat,
        left_on="bar_close_utc",
        right_on="h4_close_utc",
        direction="backward",
        allow_exact_matches=True,
    )

    m15_atr = atr_wilder(m15["high"], m15["low"], m15["close"], 14).clip(lower=0.10)
    m15["m15_atr"] = m15_atr
    m15["m15_atr_pips"] = m15_atr / 0.10
    m15_atr_med50 = m15_atr.rolling(50, min_periods=1).median().clip(lower=0.10)
    m15["atr_ratio_m15_50"] = (m15_atr / m15_atr_med50).fillna(1.0).clip(0.1, 6.0)

    ema20 = ema(m15["close"], 20)
    ema50 = ema(m15["close"], 50)
    m15["ema20_m15"] = ema20
    m15["ema50_m15"] = ema50
    m15["ema20_dist_m15_atr"] = ((m15["close"] - ema20) / m15_atr).fillna(0.0).clip(-6.0, 6.0)
    m15["ema50_dist_m15_atr"] = ((m15["close"] - ema50) / m15_atr).fillna(0.0).clip(-8.0, 8.0)

    rsi14 = rsi_wilder(m15["close"], 14)
    m15["rsi14_m15"] = rsi14
    m15["rsi14_m15_norm"] = ((rsi14 - 50.0) / 50.0).clip(-1.0, 1.0)
    m15["rsi14_dir_aligned"] = m15["rsi14_m15_norm"]  # Directional alignment applied per candidate signal

    rng = (m15["high"] - m15["low"]).clip(lower=1e-6)
    body = (m15["close"] - m15["open"]).abs()
    upper_w = m15["high"] - m15[["open", "close"]].max(axis=1)
    lower_w = m15[["open", "close"]].min(axis=1) - m15["low"]
    m15["body_to_range_ratio"] = (body / rng).clip(0.0, 1.0)
    m15["upper_wick_ratio"] = (upper_w / rng).clip(0.0, 1.0)
    m15["lower_wick_ratio"] = (lower_w / rng).clip(0.0, 1.0)
    m15["bar_range_to_atr"] = (rng / m15_atr).clip(0.0, 8.0)

    bb_mid, bb_up, bb_lo, bb_w = bollinger_bands(m15["close"], 20, 2.0)
    m15["bb_upper"] = bb_up
    m15["bb_lower"] = bb_lo
    m15["bb_mid"] = bb_mid
    m15["bb_width_pct_rank_100"] = rolling_percentile_rank(bb_w, 100)

    vwap, z_vwap = compute_intraday_session_vwap(
        m15["bar_open_utc"], m15["high"], m15["low"], m15["close"], m15["tick_volume"]
    )
    m15["vwap_m15"] = vwap
    m15["zscore_vwap_m15"] = z_vwap.clip(-5.0, 5.0)

    lvl_df = _compute_session_levels_causal(m15)
    for col in lvl_df.columns:
        m15[col] = lvl_df[col]

    m15["dist_to_asia_high_atr"] = ((m15["asia_high"] - m15["close"]) / m15_atr).fillna(0.0).clip(-10.0, 10.0)
    m15["dist_to_asia_low_atr"] = ((m15["close"] - m15["asia_low"]) / m15_atr).fillna(0.0).clip(-10.0, 10.0)
    m15["dist_to_pdh_atr"] = ((m15["pdh"] - m15["close"]) / m15_atr).fillna(0.0).clip(-15.0, 15.0)
    m15["dist_to_pdl_atr"] = ((m15["close"] - m15["pdl"]) / m15_atr).fillna(0.0).clip(-15.0, 15.0)

    # Rolling session median spread (strictly causal)
    roll_med_sp = (
        m15["spread_pips"]
        .rolling(96, min_periods=1)
        .median()
        .clip(lower=0.5)
    )
    m15["rolling_med_spread"] = roll_med_sp
    m15["spread_to_atr_ratio"] = (m15["spread_pips"] / m15["m15_atr_pips"].clip(lower=5.0)).clip(0.0, 2.0)
    m15["spread_to_session_median"] = (m15["spread_pips"] / roll_med_sp).clip(0.0, 8.0)

    dt_close = pd.to_datetime(m15["bar_close_utc"], unit="s", utc=True)
    hour_frac = dt_close.dt.hour + dt_close.dt.minute / 60.0
    m15["utc_hour_sin"] = np.sin(2.0 * np.pi * hour_frac / 24.0)
    m15["utc_hour_cos"] = np.cos(2.0 * np.pi * hour_frac / 24.0)
    m15["session_id_norm"] = m15["session_id"].astype(np.float64) / 6.0
    m15["is_friday"] = (dt_close.dt.day_of_week == 4).astype(np.float64)

    for col in CANONICAL_FEATURE_COLUMNS:
        if col in m15.columns:
            m15[col] = m15[col].fillna(0.0)

    # 4-State Market Regime classification
    m15["regime_id"] = classify_regime_vectorized(
        spread_pips=m15["spread_pips"],
        rolling_med_spread=roll_med_sp,
        atr_ratio_m15=m15["atr_ratio_m15_50"],
        adx_h1=m15["adx14_h1"].fillna(0.0),
        ema50_200_dist_h1_atr=m15["ema50_200_dist_h1_atr"].fillna(0.0),
        h1_ema50_slope_3bar_consistent=m15["h1_slope_3bar_consistent"].fillna(False),
        kaufman_er_h1=m15["kaufman_er_h1"].fillna(0.0),
        is_news_shield=m15["is_news_shield"],
        is_rollover=m15["is_rollover_bar"],
        is_suspect_spike=m15["is_suspect_spike"],
        max_spread_pips=max_spread_pips,
        max_spread_mult=max_spread_mult,
    )

    # Swing highs/lows over last 12 M15 bars (strictly causal up to current closed bar)
    m15["swing_low_12"] = m15["low"].rolling(12, min_periods=4).min()
    m15["swing_high_12"] = m15["high"].rolling(12, min_periods=4).max()
    return m15
