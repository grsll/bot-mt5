"""Unit tests for 10,000 USC Cent risk sizing, min-lot rejector, and drawdown halts."""

from quant_stack_v6.backtest.risk_engine import CentRiskEngine, OpenPositionRisk


def test_cent_10k_granular_sizing():
    eng = CentRiskEngine(initial_balance_usc=10000.0)
    # 0.60% of 10,000 USC = 60 USC. With 60p SL (0.10 USC/pip/0.01lot -> 6.0 USC per 0.01 lot):
    # Lot = 60 / 6.0 * 0.01 = 0.10 lot
    dec = eng.evaluate_entry(1700000000, "BUY", sl_pips=60.0, atr_ratio_m15=1.0, open_positions=[])
    assert dec.approved is True
    assert dec.lot == 0.10
    assert abs(dec.risk_usc - 60.0) < 1e-6


def test_hard_min_lot_rejector_prevents_bypass():
    # Tiny broken account 200 USC: 0.60% = 1.2 USC. 0.01 lot @ 60p SL risks 6.0 USC (> 1.25 * 1.2) -> MUST REJECT
    eng = CentRiskEngine(initial_balance_usc=200.0)
    dec = eng.evaluate_entry(1700000000, "BUY", sl_pips=60.0, atr_ratio_m15=1.0, open_positions=[])
    assert dec.approved is False
    assert dec.reason == "REJECT_MIN_LOT_OVER_RISK"


def test_daily_hard_loss_and_hwm_halt():
    eng = CentRiskEngine(initial_balance_usc=10000.0)
    t0 = 1700006400
    eng.evaluate_entry(t0, "BUY", 60.0, 1.0, [])
    # Realize -310 USC (-3.1%) in one day -> triggers DAILY_HARD_LOSS_LIMIT
    eng.on_trade_closed(-310.0, -1.0, t0 + 3600)
    dec = eng.evaluate_entry(t0 + 7200, "BUY", 60.0, 1.0, [])
    assert dec.approved is False
    assert dec.reason == "DAILY_HARD_LOSS_LIMIT"

    # Next UTC day clears daily limit, but -15% HWM halts permanently
    eng.on_trade_closed(-1250.0, -1.0, t0 + 90000)
    dec2 = eng.evaluate_entry(t0 + 95000, "BUY", 60.0, 1.0, [])
    assert dec2.approved is False
    assert dec2.reason == "GLOBAL_HWM_HALT"
