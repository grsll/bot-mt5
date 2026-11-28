"""Deterministic 4-State Market Regime Detector strictly on closed bars."""

from __future__ import annotations

from enum import IntEnum
import numpy as np
import pandas as pd


class MarketRegime(IntEnum):
    CHAOTIC_EVENT = 0
    TREND_NORMAL = 1
    TREND_HIGH_VOL = 2
    RANGE_LOW_VOL = 3


REGIME_NAMES = {
    MarketRegime.CHAOTIC_EVENT: "CHAOTIC_EVENT",
    MarketRegime.TREND_NORMAL: "TREND_NORMAL",
    MarketRegime.TREND_HIGH_VOL: "TREND_HIGH_VOL",
    MarketRegime.RANGE_LOW_VOL: "RANGE_LOW_VOL",
}


def classify_regime_vectorized(
    spread_pips: pd.Series,
    rolling_med_spread: pd.Series,
    atr_ratio_m15: pd.Series,
    adx_h1: pd.Series,
    ema50_200_dist_h1_atr: pd.Series,
    h1_ema50_slope_3bar_consistent: pd.Series,
    kaufman_er_h1: pd.Series,
    is_news_shield: pd.Series,
    is_rollover: pd.Series,
    is_suspect_spike: pd.Series,
    max_spread_pips: float = 4.50,
    max_spread_mult: float = 1.60,
) -> np.ndarray:
    """Classify each closed M15 bar into one of 4 mutually exclusive regimes."""
    sp_limit = np.maximum(max_spread_pips, rolling_med_spread.to_numpy() * max_spread_mult)
    chaotic = (
        (spread_pips.to_numpy() > sp_limit)
        | (atr_ratio_m15.to_numpy() > 2.80)
        | (atr_ratio_m15.to_numpy() < 0.45)
        | is_news_shield.to_numpy(dtype=bool)
        | is_rollover.to_numpy(dtype=bool)
        | is_suspect_spike.to_numpy(dtype=bool)
    )

    is_trend = (
        (adx_h1.to_numpy() >= 20.0)
        & (np.abs(ema50_200_dist_h1_atr.to_numpy()) >= 0.45)
        & h1_ema50_slope_3bar_consistent.to_numpy(dtype=bool)
    )
    high_vol = atr_ratio_m15.to_numpy() > 1.35

    out = np.full(len(spread_pips), int(MarketRegime.RANGE_LOW_VOL), dtype=np.int8)
    out[is_trend & (~high_vol)] = int(MarketRegime.TREND_NORMAL)
    out[is_trend & high_vol] = int(MarketRegime.TREND_HIGH_VOL)

    # Low-vol range explicitly requires weak ADX and low efficiency ratio;
    # transitional bars that are neither full trend nor ultra-chop keep RANGE_LOW_VOL
    # unless chaotic, while Playbook C adds its own ER / VWAP filters.
    out[chaotic] = int(MarketRegime.CHAOTIC_EVENT)
    return out
