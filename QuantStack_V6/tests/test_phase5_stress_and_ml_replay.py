"""Phase 5 verification tests: Replay stress flags, eval_start_utc, and ONNX ML gate integration."""

import numpy as np
import pandas as pd

from quant_stack_v6.backtest.replay_engine import run_m1_strategy_replay
from quant_stack_v6.config import ROOT_DIR, load_config
from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS
from quant_stack_v6.sidecar.loader import load_verified_bundle
from quant_stack_v6.strategies.playbooks import SignalCandidate


def test_replay_eval_start_delay_and_spread_stress():
    cfg = load_config()
    t0 = 1700006400
    m1 = pd.DataFrame(
        {
            "bar_open_utc": [t0, t0 + 60, t0 + 120, t0 + 180],
            "open": [2500.0, 2501.0, 2502.0, 2503.0],
            "high": [2501.5, 2502.5, 2503.5, 2515.0],
            "low": [2499.5, 2500.5, 2501.5, 2502.0],
            "close": [2501.0, 2502.0, 2503.0, 2512.0],
            "spread_pips": [2.0, 2.0, 2.0, 2.0],
            "is_rollover_bar": [False, False, False, False],
        }
    )
    row = {c: 0.0 for c in CANONICAL_FEATURE_COLUMNS}
    row.update({"bar_close_utc": t0, "m15_atr": 4.0, "close": 2500.0, "atr_ratio_m15_50": 1.0})
    m15 = pd.DataFrame([row])

    sig = SignalCandidate(
        bar_idx=0, decision_utc=t0, playbook="PB_B_TREND_PULLBACK",
        regime_id=1, session_id=2, direction="BUY", sl_pips=40.0, tp_pips=76.0,
        planned_rr=1.9, priority=3, reason="TEST",
    )

    # 1. eval_start_utc > sig.decision_utc skips signal cleanly
    t_skip, _, m_skip = run_m1_strategy_replay(m1, m15, [sig], cfg, eval_start_utc=t0 + 60)
    assert len(t_skip) == 0 and m_skip["total_signals_evaluated"] == 0

    # 2. entry_delay_m1_bars=1 shifts fill to bar 1 open (2501.0 + 2.0*0.1*2 + slip)
    t_del, _, _ = run_m1_strategy_replay(m1, m15, [sig], cfg, spread_mult=2.0, entry_delay_m1_bars=1)
    assert len(t_del) == 1
    assert t_del.iloc[0]["entry_utc"] == t0 + 60
    assert abs(t_del.iloc[0]["entry_spread_pips"] - 4.0) < 1e-6


def test_replay_with_verified_champion_ml_bundle():
    bundle = load_verified_bundle(ROOT_DIR / "models" / "current")
    cfg = load_config()
    t0 = 1700006400
    m1 = pd.DataFrame(
        {
            "bar_open_utc": [t0, t0 + 60],
            "open": [2500.0, 2500.5],
            "high": [2501.0, 2515.0],
            "low": [2499.5, 2500.0],
            "close": [2500.5, 2512.0],
            "spread_pips": [2.5, 2.5],
            "is_rollover_bar": [False, False],
        }
    )
    row = {c: 0.1 for c in CANONICAL_FEATURE_COLUMNS}
    row.update({"bar_close_utc": t0, "m15_atr": 4.0, "close": 2500.0, "atr_ratio_m15_50": 1.0})
    m15 = pd.DataFrame([row])
    sig = SignalCandidate(
        bar_idx=0, decision_utc=t0, playbook="PB_B_TREND_PULLBACK",
        regime_id=1, session_id=2, direction="BUY", sl_pips=40.0, tp_pips=76.0,
        planned_rr=1.9, priority=3, reason="TEST",
    )
    t_ml, _, meta = run_m1_strategy_replay(m1, m15, [sig], cfg, ml_bundle=bundle)
    assert meta["total_signals_evaluated"] == 1
    assert len(t_ml) + meta["ml_vetoed"] == 1
