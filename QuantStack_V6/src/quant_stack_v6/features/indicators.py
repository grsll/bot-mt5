"""Pure causal technical indicators matching MQL5 mathematical definitions."""

from __future__ import annotations

import numpy as np
import pandas as pd


def ema(series: pd.Series, period: int) -> pd.Series:
    return series.ewm(span=period, adjust=False, min_periods=period).mean()


def wilder_rma(series: pd.Series, period: int) -> pd.Series:
    """Wilder's smoothed moving average (alpha = 1 / period), matching MT5 iATR/iRSI/iADX."""
    return series.ewm(alpha=1.0 / period, adjust=False, min_periods=period).mean()


def true_range(high: pd.Series, low: pd.Series, close: pd.Series) -> pd.Series:
    prev_close = close.shift(1)
    tr1 = high - low
    tr2 = (high - prev_close).abs()
    tr3 = (low - prev_close).abs()
    return pd.concat([tr1, tr2, tr3], axis=1).max(axis=1)


def atr_wilder(high: pd.Series, low: pd.Series, close: pd.Series, period: int = 14) -> pd.Series:
    tr = true_range(high, low, close)
    return wilder_rma(tr, period)


def rsi_wilder(close: pd.Series, period: int = 14) -> pd.Series:
    delta = close.diff()
    gain = delta.clip(lower=0.0)
    loss = (-delta).clip(lower=0.0)
    avg_gain = wilder_rma(gain, period)
    avg_loss = wilder_rma(loss, period)
    rs = avg_gain / avg_loss.replace(0.0, np.nan)
    rsi = 100.0 - (100.0 / (1.0 + rs))
    return rsi.fillna(50.0)


def adx_wilder(
    high: pd.Series, low: pd.Series, close: pd.Series, period: int = 14
) -> tuple[pd.Series, pd.Series, pd.Series]:
    up_move = high.diff()
    down_move = -low.diff()
    plus_dm = np.where((up_move > down_move) & (up_move > 0.0), up_move, 0.0)
    minus_dm = np.where((down_move > up_move) & (down_move > 0.0), down_move, 0.0)

    tr = true_range(high, low, close)
    atr_val = wilder_rma(tr, period).replace(0.0, np.nan)
    plus_di = 100.0 * wilder_rma(pd.Series(plus_dm, index=high.index), period) / atr_val
    minus_di = 100.0 * wilder_rma(pd.Series(minus_dm, index=high.index), period) / atr_val
    dx = 100.0 * (plus_di - minus_di).abs() / (plus_di + minus_di).replace(0.0, np.nan)
    adx = wilder_rma(dx.fillna(0.0), period)
    return adx.fillna(0.0), plus_di.fillna(0.0), minus_di.fillna(0.0)


def kaufman_er(close: pd.Series, period: int = 20) -> pd.Series:
    """Kaufman Efficiency Ratio in [0, 1]: net displacement / sum of absolute bar changes."""
    direction = (close - close.shift(period)).abs()
    volatility = close.diff().abs().rolling(period, min_periods=period).sum()
    return (direction / volatility.replace(0.0, np.nan)).fillna(0.0).clip(0.0, 1.0)


def bollinger_bands(
    close: pd.Series, period: int = 20, num_std: float = 2.0
) -> tuple[pd.Series, pd.Series, pd.Series, pd.Series]:
    mid = close.rolling(period, min_periods=period).mean()
    std = close.rolling(period, min_periods=period).std(ddof=0)
    upper = mid + num_std * std
    lower = mid - num_std * std
    width_rel = ((upper - lower) / mid.replace(0.0, np.nan)).fillna(0.0)
    return mid, upper, lower, width_rel


def rolling_percentile_rank(series: pd.Series, window: int = 100) -> pd.Series:
    """Strict causal rolling percentile rank in [0, 1] of current bar within last `window` bars."""
    arr = series.to_numpy(dtype=np.float64)
    n = len(arr)
    out = np.full(n, 0.5, dtype=np.float64)
    for i in range(window - 1, n):
        win = arr[i - window + 1 : i + 1]
        cur = arr[i]
        if np.isnan(cur):
            continue
        valid = win[~np.isnan(win)]
        if len(valid) > 1:
            out[i] = float(np.mean(valid <= cur))
    return pd.Series(out, index=series.index)


def compute_intraday_session_vwap(
    bar_open_utc: pd.Series,
    high: pd.Series,
    low: pd.Series,
    close: pd.Series,
    tick_volume: pd.Series,
) -> tuple[pd.Series, pd.Series]:
    """Daily UTC-reset VWAP and rolling price deviation std (for Z-score mean reversion)."""
    tp = (high + low + close) / 3.0
    vol = tick_volume.clip(lower=1).astype(np.float64)
    utc_day = (bar_open_utc // 86400).to_numpy()

    tp_arr = tp.to_numpy(dtype=np.float64)
    vol_arr = vol.to_numpy(dtype=np.float64)
    close_arr = close.to_numpy(dtype=np.float64)
    n = len(close_arr)

    vwap_arr = np.empty(n, dtype=np.float64)
    z_arr = np.zeros(n, dtype=np.float64)

    cum_pv = 0.0
    cum_v = 0.0
    cur_day = -1
    diffs = []
    for i in range(n):
        if utc_day[i] != cur_day:
            cur_day = utc_day[i]
            cum_pv = 0.0
            cum_v = 0.0
            diffs = []
        cum_pv += tp_arr[i] * vol_arr[i]
        cum_v += vol_arr[i]
        vw = cum_pv / cum_v if cum_v > 0.0 else close_arr[i]
        vwap_arr[i] = vw
        diffs.append(close_arr[i] - vw)
        if len(diffs) >= 8:
            sd = float(np.std(diffs[-40:], ddof=0))
            if sd > 1e-6:
                z_arr[i] = (close_arr[i] - vw) / sd
    return pd.Series(vwap_arr, index=close.index), pd.Series(z_arr, index=close.index)
