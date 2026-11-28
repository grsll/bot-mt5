"""Anti-leakage unit tests: Causal Perturbation, HTF close-time alignment, and Purged CV."""

import numpy as np
import pandas as pd

from quant_stack_v6.backtest.walk_forward import generate_purged_walk_forward_splits
from quant_stack_v6.data_engine.utc_dst import classify_session_utc_vectorized
from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS, build_causal_m15_feature_frame


def _make_synthetic_bars(n_m15: int = 300, start_utc: int = 1700006400) -> tuple[pd.DataFrame, pd.DataFrame, pd.DataFrame]:
    rng = np.random.default_rng(123)
    m15_open = start_utc + np.arange(n_m15) * 900
    m15_close = m15_open + 900
    prices = 2500.0 + np.cumsum(rng.normal(0.0, 1.5, size=n_m15))
    m15 = pd.DataFrame(
        {
            "bar_open_utc": m15_open,
            "bar_close_utc": m15_close,
            "open": prices,
            "high": prices + rng.uniform(0.3, 2.0, size=n_m15),
            "low": prices - rng.uniform(0.3, 2.0, size=n_m15),
            "close": prices + rng.normal(0.0, 0.5, size=n_m15),
            "tick_volume": rng.integers(50, 500, size=n_m15),
            "spread_pips": np.full(n_m15, 2.8),
            "session_id": classify_session_utc_vectorized(m15_open),
            "is_rollover_bar": np.zeros(n_m15, dtype=bool),
            "is_news_shield": np.zeros(n_m15, dtype=bool),
            "is_suspect_spike": np.zeros(n_m15, dtype=bool),
        }
    )

    def _agg(df: pd.DataFrame, sec: int) -> pd.DataFrame:
        b = (df["bar_open_utc"] // sec) * sec
        g = df.assign(b=b).groupby("b", sort=True).agg(
            open=("open", "first"),
            high=("high", "max"),
            low=("low", "min"),
            close=("close", "last"),
        ).reset_index().rename(columns={"b": "bar_open_utc"})
        g["bar_close_utc"] = g["bar_open_utc"] + sec
        return g

    return m15, _agg(m15, 3600), _agg(m15, 14400)


def test_causal_perturbation_and_htf_alignment():
    m15, h1, h4 = _make_synthetic_bars(320)
    f_orig = build_causal_m15_feature_frame(m15, h1, h4)

    # Assert HTF bar_close_utc is ALWAYS <= M15 decision bar_close_utc
    assert (f_orig["h1_close_utc"].dropna() <= f_orig.loc[f_orig["h1_close_utc"].notna(), "bar_close_utc"]).all()
    assert (f_orig["h4_close_utc"].dropna() <= f_orig.loc[f_orig["h4_close_utc"].notna(), "bar_close_utc"]).all()

    # Corrupt all future bars after index 239 (an exact 4H boundary) violently (+500 USD jump)
    cut = 239
    m15_mod = m15.copy()
    m15_mod.loc[cut + 1 :, ["open", "high", "low", "close"]] += 500.0
    # Re-aggregate HTF from modified M15
    def _agg(df: pd.DataFrame, sec: int) -> pd.DataFrame:
        b = (df["bar_open_utc"] // sec) * sec
        g = df.assign(b=b).groupby("b", sort=True).agg(
            open=("open", "first"),
            high=("high", "max"),
            low=("low", "min"),
            close=("close", "last"),
        ).reset_index().rename(columns={"b": "bar_open_utc"})
        g["bar_close_utc"] = g["bar_open_utc"] + sec
        return g

    f_mod = build_causal_m15_feature_frame(m15_mod, _agg(m15_mod, 3600), _agg(m15_mod, 14400))
    for col in CANONICAL_FEATURE_COLUMNS:
        diff = np.max(np.abs(f_orig.loc[:cut, col].to_numpy() - f_mod.loc[:cut, col].to_numpy()))
        assert diff < 1e-12, f"Future leakage detected in feature {col}: max_diff={diff}"


def test_purged_walk_forward_zero_overlap():
    n = 300
    base = 1700000000
    entry = base + np.arange(n) * 3 * 86400
    exit_t = entry + 2 * 86400  # 2-day trades
    splits = generate_purged_walk_forward_splits(entry, exit_t, train_days=180, test_days=90, purge_embargo_days=7)
    assert len(splits) >= 2
    for tr_i, va_i in splits:
        assert exit_t[tr_i].max() + 7 * 86400 <= entry[va_i].min()
