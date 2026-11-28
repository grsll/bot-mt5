"""Unit tests for realistic M1 replay execution: worst-case SL-first tie-breaker and bid/ask costs."""

import numpy as np
import pandas as pd

from quant_stack_v6.backtest.replay_engine import run_m1_strategy_replay
from quant_stack_v6.config import load_config
from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS
from quant_stack_v6.strategies.playbooks import SignalCandidate


def test_worst_case_sl_first_tie_breaker():
    cfg = load_config()
    t0 = 1700006400
    # M1 bars: bar 0 opens at 2500.00 with spread 3.0p -> BUY entry at 2500.30 + 0.5p slip = 2500.35
    # SL = 50p -> 2495.35, TP = 80p -> 2508.35
    # Bar 1 has huge range covering BOTH SL (2494.00) and TP (2510.00): MUST trigger SL first!
    m1 = pd.DataFrame(
        {
            "bar_open_utc": [t0, t0 + 60],
            "open": [2500.00, 2500.50],
            "high": [2501.00, 2510.00],
            "low": [2499.50, 2494.00],
            "close": [2500.50, 2505.00],
            "spread_pips": [3.0, 3.0],
            "is_rollover_bar": [False, False],
        }
    )
    m15_row = {col: 0.0 for col in CANONICAL_FEATURE_COLUMNS}
    m15_row.update(
        {
            "bar_close_utc": t0,
            "m15_atr": 4.0,
            "close": 2500.0,
            "atr_ratio_m15_50": 1.0,
        }
    )
    m15 = pd.DataFrame([m15_row])
    sig = SignalCandidate(
        bar_idx=0,
        decision_utc=t0,
        playbook="PB_A_SESSION_BREAKOUT",
        regime_id=1,
        session_id=2,
        direction="BUY",
        sl_pips=50.0,
        tp_pips=80.0,
        planned_rr=1.6,
        priority=2,
        reason="TEST",
    )
    trades, _, _ = run_m1_strategy_replay(m1, m15, [sig], cfg)
    assert len(trades) == 1
    assert trades.iloc[0]["exit_reason"] == "SL"
    assert trades.iloc[0]["net_usc"] < 0
