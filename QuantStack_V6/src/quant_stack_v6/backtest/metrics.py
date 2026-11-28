"""Quantitative Performance Metrics & Deflated Sharpe Ratio (Bailey & Lopez de Prado 2014)."""

from __future__ import annotations

import math
from typing import Any, Dict

import numpy as np
import pandas as pd
from scipy.stats import kurtosis, norm, skew


def compute_deflated_sharpe_ratio(
    daily_returns: np.ndarray,
    n_trials: int = 12,
) -> float:
    """Compute Deflated Sharpe Ratio (DSR) probability in [0, 1].

    Reference: Bailey & Lopez de Prado (2014), 'The Deflated Sharpe Ratio: Correcting
    for Selection Bias, Backtest Overfitting, and Non-Normality'.
    """
    r = np.asarray(daily_returns, dtype=np.float64)
    r = r[~np.isnan(r)]
    t_len = len(r)
    if t_len < 15:
        return 0.0
    sd = float(np.std(r, ddof=1))
    if sd <= 1e-12:
        return 0.0

    sr_non_ann = float(np.mean(r)) / sd
    sr_std_trials = math.sqrt(max(1e-9, 1.0 / t_len))
    # Expected max Sharpe under null across n_trials independent trials
    euler_gamma = 0.5772156649
    if n_trials <= 1:
        sr0 = 0.0
    else:
        z1 = norm.ppf(1.0 - 1.0 / n_trials)
        z2 = norm.ppf(1.0 - 1.0 / (n_trials * math.e))
        sr0 = sr_std_trials * ((1.0 - euler_gamma) * z1 + euler_gamma * z2)

    sk = float(skew(r, bias=False)) if t_len >= 10 else 0.0
    # scipy kurtosis(..., fisher=False) returns Pearson kurtosis (normal = 3.0)
    ku = float(kurtosis(r, fisher=False, bias=False)) if t_len >= 10 else 3.0

    denom_sq = 1.0 - sk * sr_non_ann + ((ku - 1.0) / 4.0) * (sr_non_ann**2)
    if denom_sq <= 1e-9:
        denom_sq = 1.0
    z_dsr = ((sr_non_ann - sr0) * math.sqrt(t_len - 1.0)) / math.sqrt(denom_sq)
    return round(float(norm.cdf(z_dsr)), 4)


def compute_trade_metrics(
    trades_df: pd.DataFrame,
    eq_df: pd.DataFrame | None = None,
    initial_balance_usc: float = 10000.0,
    n_trials: int = 12,
    start_utc: int | None = None,
    end_utc: int | None = None,
) -> Dict[str, Any]:
    """Compute all 14 standardized Phase 3/5 evaluation metrics."""
    if trades_df.empty:
        return {
            "trades": 0,
            "net_profit_usc": 0.0,
            "net_return_pct": 0.0,
            "profit_factor": 0.0,
            "expected_payoff_usc": 0.0,
            "avg_r_multiple": 0.0,
            "win_rate_pct": 0.0,
            "max_dd_pct": 0.0,
            "max_dd_usc": 0.0,
            "recovery_factor": 0.0,
            "sharpe_ann": 0.0,
            "sortino_ann": 0.0,
            "deflated_sharpe_ratio": 0.0,
            "trades_per_active_day": 0.0,
            "max_consecutive_losses": 0,
        }

    df = trades_df.sort_values("exit_utc").reset_index(drop=True)
    pls = df["net_usc"].to_numpy(dtype=np.float64)
    rs = df["net_r"].to_numpy(dtype=np.float64)

    n_trades = int(len(df))
    wins = pls[pls > 0.0]
    losses = pls[pls <= 0.0]
    gross_win = float(wins.sum()) if len(wins) else 0.0
    gross_loss = float(np.abs(losses.sum())) if len(losses) else 0.0
    net_profit = float(pls.sum())
    pf = (gross_win / gross_loss) if gross_loss > 1e-9 else (99.0 if gross_win > 0 else 0.0)
    win_rate = (len(wins) / n_trades) * 100.0

    # Equity drawdown curve
    if eq_df is not None and not eq_df.empty:
        eq_vals = eq_df["equity_usc"].to_numpy(dtype=np.float64)
        hwm = np.maximum.accumulate(np.maximum(initial_balance_usc, eq_vals))
        dd_usc_arr = hwm - eq_vals
        dd_pct_arr = np.where(hwm > 0, dd_usc_arr / hwm, 0.0)
        max_dd_usc = float(dd_usc_arr.max())
        max_dd_pct = float(dd_pct_arr.max() * 100.0)
    else:
        bal = initial_balance_usc + np.cumsum(pls)
        hwm = np.maximum.accumulate(np.insert(bal, 0, initial_balance_usc))[1:]
        dd_usc_arr = np.maximum(0.0, hwm - bal)
        dd_pct_arr = np.where(hwm > 0, dd_usc_arr / hwm, 0.0)
        max_dd_usc = float(dd_usc_arr.max()) if len(dd_usc_arr) else 0.0
        max_dd_pct = float(dd_pct_arr.max() * 100.0) if len(dd_pct_arr) else 0.0

    recovery = (net_profit / max_dd_usc) if max_dd_usc > 1e-9 else 0.0

    # Max consecutive losses
    max_consec = 0
    cur_consec = 0
    for pl in pls:
        if pl <= 0.0:
            cur_consec += 1
            if cur_consec > max_consec:
                max_consec = cur_consec
        else:
            cur_consec = 0

    # Daily return series across all weekdays in window for honest Sharpe / Sortino / DSR
    t0 = int(start_utc if start_utc is not None else df["entry_utc"].min())
    t1 = int(end_utc if end_utc is not None else df["exit_utc"].max())
    d_idx = pd.date_range(
        pd.to_datetime(t0, unit="s", utc=True).normalize(),
        pd.to_datetime(t1, unit="s", utc=True).normalize(),
        freq="B",
    )
    df_day = df.copy()
    df_day["exit_date"] = pd.to_datetime(df_day["exit_utc"], unit="s", utc=True).dt.normalize()
    daily_pl = df_day.groupby("exit_date")["net_usc"].sum().reindex(d_idx, fill_value=0.0)
    daily_ret = (daily_pl / initial_balance_usc).to_numpy(dtype=np.float64)

    mean_d = float(np.mean(daily_ret)) if len(daily_ret) else 0.0
    std_d = float(np.std(daily_ret, ddof=1)) if len(daily_ret) > 1 else 0.0
    sharpe_ann = (mean_d / std_d) * math.sqrt(252.0) if std_d > 1e-12 else 0.0

    neg_ret = np.minimum(0.0, daily_ret)
    down_dev = math.sqrt(float(np.mean(neg_ret**2))) if len(neg_ret) else 0.0
    sortino_ann = (mean_d / down_dev) * math.sqrt(252.0) if down_dev > 1e-12 else 0.0

    dsr = compute_deflated_sharpe_ratio(daily_ret, n_trials=n_trials)
    active_days = max(1, len(d_idx))

    return {
        "trades": n_trades,
        "net_profit_usc": round(net_profit, 2),
        "net_return_pct": round((net_profit / initial_balance_usc) * 100.0, 2),
        "profit_factor": round(pf, 3),
        "expected_payoff_usc": round(net_profit / n_trades, 3),
        "avg_r_multiple": round(float(rs.mean()), 4),
        "win_rate_pct": round(win_rate, 2),
        "max_dd_pct": round(max_dd_pct, 2),
        "max_dd_usc": round(max_dd_usc, 2),
        "recovery_factor": round(recovery, 2),
        "sharpe_ann": round(sharpe_ann, 3),
        "sortino_ann": round(sortino_ann, 3),
        "deflated_sharpe_ratio": dsr,
        "trades_per_active_day": round(n_trades / active_days, 2),
        "max_consecutive_losses": int(max_consec),
    }


def breakdown_by_column(trades_df: pd.DataFrame, col: str) -> Dict[str, Dict[str, Any]]:
    out: Dict[str, Dict[str, Any]] = {}
    if trades_df.empty or col not in trades_df.columns:
        return out
    for val, grp in trades_df.groupby(col):
        pls = grp["net_usc"].to_numpy(dtype=np.float64)
        rs = grp["net_r"].to_numpy(dtype=np.float64)
        gw = float(pls[pls > 0].sum())
        gl = float(np.abs(pls[pls <= 0].sum()))
        out[str(val)] = {
            "trades": int(len(grp)),
            "win_rate_pct": round(float((pls > 0).mean() * 100.0), 2),
            "net_usc": round(float(pls.sum()), 2),
            "avg_r": round(float(rs.mean()), 4),
            "profit_factor": round((gw / gl) if gl > 1e-9 else (99.0 if gw > 0 else 0.0), 3),
        }
    return out
