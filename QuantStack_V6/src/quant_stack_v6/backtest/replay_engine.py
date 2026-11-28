"""Realistic Event-Driven M1 Strategy Replay Engine (Worst-Case SL-First + Bid/Ask + Slippage + Swap + ML Gate)."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional

import numpy as np
import pandas as pd

from quant_stack_v6.backtest.risk_engine import CentRiskEngine, OpenPositionRisk
from quant_stack_v6.config import V6Config
from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS
from quant_stack_v6.sidecar.loader import LoadedBundle, infer_calibrated_prob
from quant_stack_v6.sidecar.server import PLAYBOOK_CODE_MAP, compute_bounded_edge_multiplier
from quant_stack_v6.strategies.playbooks import SignalCandidate


@dataclass
class ActivePosition:
    trade_id: int
    candidate: SignalCandidate
    lot: float
    risk_usc: float
    entry_utc: int
    entry_bar_m15_idx: int
    entry_price: float
    init_sl_price: float
    cur_sl_price: float
    tp_price: float
    sl_dist_price: float
    entry_spread_pips: float
    entry_slippage_pips: float
    be_moved: bool = False
    trail_active: bool = False
    max_fav_price: float = 0.0
    max_adv_price: float = 0.0
    swap_days_charged: int = 0
    swap_usc: float = 0.0
    ml_raw_score: float = 0.5
    ml_cal_prob: float = 0.5
    frozen_features: Dict[str, float] = field(default_factory=dict)


@dataclass
class PendingDelayedEntry:
    candidate: SignalCandidate
    feat_row_idx: int
    execute_at_m1_idx: int
    m_edge: float
    ml_raw: float
    ml_cal: float


def _freeze_features(row: pd.Series, direction: str) -> Dict[str, float]:
    out = {col: float(row[col]) for col in CANONICAL_FEATURE_COLUMNS if col in row.index}
    if "rsi14_m15_norm" in out:
        out["rsi14_dir_aligned"] = out["rsi14_m15_norm"] if direction == "BUY" else -out["rsi14_m15_norm"]
    return out


def _eval_ml_bundle(
    bundle: LoadedBundle,
    frozen: Dict[str, float],
    sig: SignalCandidate,
) -> tuple[float, float]:
    vec = np.zeros(len(bundle.feature_names), dtype=np.float32)
    for i, fname in enumerate(bundle.feature_names):
        if fname == "playbook_code":
            vec[i] = PLAYBOOK_CODE_MAP.get(sig.playbook, -1.0)
        elif fname == "dir_code":
            vec[i] = 1.0 if sig.direction == "BUY" else 0.0
        elif fname == "planned_rr":
            vec[i] = float(sig.planned_rr)
        else:
            vec[i] = float(frozen.get(fname, 0.0))
    return infer_calibrated_prob(bundle, vec)


def run_m1_strategy_replay(
    m1_df: pd.DataFrame,
    m15_feat_df: pd.DataFrame,
    signals: List[SignalCandidate],
    cfg: V6Config,
    spread_mult: float = 1.0,
    slippage_override_pips: Optional[float] = None,
    entry_delay_m1_bars: int = 0,
    ml_bundle: Optional[LoadedBundle] = None,
    eval_start_utc: Optional[int] = None,
) -> tuple[pd.DataFrame, pd.DataFrame, Dict[str, Any]]:
    """Simulate realistic trade execution over canonical M1 bars with optional stress & ML filtering."""
    inst = cfg.instrument
    acct = cfg.account
    costs = cfg.costs
    r_cfg = cfg.risk
    s_cfg = cfg.strategy

    pip_size = float(inst["pip_size"])
    usc_per_pip_per_lot = float(inst["pip_value_per_001_lot_usc"]) / float(inst["min_lot"])
    slip_norm = float(costs["slippage_pips_normal"]) if slippage_override_pips is None else float(slippage_override_pips)
    slip_high = float(costs["slippage_pips_high_vol"]) if slippage_override_pips is None else max(float(slippage_override_pips), float(costs["slippage_pips_high_vol"]))
    high_vol_thr = float(costs["high_vol_atr_ratio_threshold"])
    swap_long_pips = float(costs["swap_long_pips_per_day"])
    swap_short_pips = float(costs["swap_short_pips_per_day"])

    be_trig_r = float(s_cfg["breakeven_trigger_r"])
    be_lock_frac = float(s_cfg["breakeven_lock_sl_frac"])
    trail_trig_r = float(s_cfg["trail_trigger_r"])
    trail_atr_mult = float(s_cfg["trail_atr_mult"])
    ts_min_r = float(s_cfg["timestop_min_progress_r"])
    ts_bars_map = {
        "PB_A_SESSION_BREAKOUT": int(s_cfg["pb_a_timestop_bars"]),
        "PB_B_TREND_PULLBACK": int(s_cfg["pb_b_timestop_bars"]),
        "PB_C_LIQ_SWEEP_REVERSION": int(s_cfg["pb_c_timestop_bars"]),
    }

    risk_engine = CentRiskEngine(
        initial_balance_usc=float(acct["initial_balance_usc"]),
        pip_value_per_001_lot_usc=float(inst["pip_value_per_001_lot_usc"]),
        min_lot=float(inst["min_lot"]),
        lot_step=float(inst["lot_step"]),
        max_lot=float(inst["max_lot"]),
        base_risk_pct=float(r_cfg["base_risk_pct"]),
        hard_risk_cap_pct=float(r_cfg["hard_risk_cap_pct"]),
        max_open_heat_pct=float(r_cfg["max_open_heat_pct"]),
        max_same_dir_positions=int(r_cfg["max_same_dir_positions"]),
        allow_second_if_first_be=bool(r_cfg["allow_second_if_first_be"]),
        min_lot_reject_ratio=float(r_cfg["min_lot_reject_ratio"]),
        soft_daily_loss_pct=float(r_cfg["soft_daily_loss_pct"]),
        hard_daily_loss_pct=float(r_cfg["hard_daily_loss_pct"]),
        max_weekly_dd_pct=float(r_cfg["max_weekly_dd_pct"]),
        hwm_tier1_dd_pct=float(r_cfg["hwm_tier1_dd_pct"]),
        hwm_tier2_dd_pct=float(r_cfg["hwm_tier2_dd_pct"]),
        hwm_tier3_halt_pct=float(r_cfg["hwm_tier3_halt_pct"]),
        consec_sl_pause_count=int(r_cfg["consec_sl_pause_count"]),
        consec_sl_pause_minutes=int(r_cfg["consec_sl_pause_minutes"]),
        consec_sl_throttle_count=int(r_cfg["consec_sl_throttle_count"]),
    )

    m1_open_utc = m1_df["bar_open_utc"].to_numpy(dtype=np.int64)
    m1_open = m1_df["open"].to_numpy(dtype=np.float64)
    m1_high = m1_df["high"].to_numpy(dtype=np.float64)
    m1_low = m1_df["low"].to_numpy(dtype=np.float64)
    m1_close = m1_df["close"].to_numpy(dtype=np.float64)
    m1_spread = m1_df["spread_pips"].to_numpy(dtype=np.float64) * float(spread_mult)
    m1_roll = m1_df["is_rollover_bar"].to_numpy(dtype=bool)

    m15_close_utc = m15_feat_df["bar_close_utc"].to_numpy(dtype=np.int64)
    m15_atr = m15_feat_df["m15_atr"].to_numpy(dtype=np.float64)
    m15_close = m15_feat_df["close"].to_numpy(dtype=np.float64)

    sig_by_utc: Dict[int, SignalCandidate] = {
        s.decision_utc: s
        for s in signals
        if (eval_start_utc is None or s.decision_utc >= eval_start_utc)
    }

    active: List[ActivePosition] = []
    pending_delayed: List[PendingDelayedEntry] = []
    closed_trades: List[Dict[str, Any]] = []
    equity_curve: List[Dict[str, Any]] = []
    rejected_counts: Dict[str, int] = {}
    ml_vetoed = 0
    ml_all_evals: List[Dict[str, Any]] = []
    trade_seq = 0
    m15_ptr = 0
    n_m15 = len(m15_close_utc)
    n_m1 = len(m1_open_utc)

    for k in range(n_m1):
        t_open = int(m1_open_utc[k])
        t_close = t_open + 60
        bid_o = float(m1_open[k])
        bid_h = float(m1_high[k])
        bid_l = float(m1_low[k])
        sp_pips = float(m1_spread[k])
        sp_px = sp_pips * pip_size
        ask_o = bid_o + sp_px
        ask_h = bid_h + sp_px
        ask_l = bid_l + sp_px

        # 0. Execute any delayed entries scheduled for this M1 bar
        if pending_delayed:
            still_pending: List[PendingDelayedEntry] = []
            for p_ent in pending_delayed:
                if k < p_ent.execute_at_m1_idx:
                    still_pending.append(p_ent)
                    continue
                feat_row = m15_feat_df.iloc[p_ent.feat_row_idx]
                atr_r = float(feat_row["atr_ratio_m15_50"])
                flt_now = 0.0
                for pos in active:
                    if pos.candidate.direction == "BUY":
                        flt_now += ((bid_o - pos.entry_price) / pip_size) * pos.lot * usc_per_pip_per_lot
                    else:
                        flt_now += ((pos.entry_price - ask_o) / pip_size) * pos.lot * usc_per_pip_per_lot
                open_risks = [
                    OpenPositionRisk(p.trade_id, p.candidate.direction, p.lot, p.candidate.sl_pips, p.risk_usc, p.be_moved)
                    for p in active
                ]
                dec = risk_engine.evaluate_entry(
                    utc_epoch=t_open,
                    direction=p_ent.candidate.direction,
                    sl_pips=p_ent.candidate.sl_pips,
                    atr_ratio_m15=atr_r,
                    open_positions=open_risks,
                    floating_usc=flt_now,
                    m_edge=p_ent.m_edge,
                )
                if not dec.approved:
                    rejected_counts[dec.reason] = rejected_counts.get(dec.reason, 0) + 1
                else:
                    slip_pips = slip_high if atr_r >= high_vol_thr else slip_norm
                    slip_px = slip_pips * pip_size
                    sl_dist = p_ent.candidate.sl_pips * pip_size
                    tp_dist = p_ent.candidate.tp_pips * pip_size
                    if p_ent.candidate.direction == "BUY":
                        entry_px = ask_o + slip_px
                        sl_px = entry_px - sl_dist
                        tp_px = entry_px + tp_dist
                    else:
                        entry_px = bid_o - slip_px
                        sl_px = entry_px + sl_dist
                        tp_px = entry_px - tp_dist

                    trade_seq += 1
                    active.append(
                        ActivePosition(
                            trade_id=trade_seq,
                            candidate=p_ent.candidate,
                            lot=dec.lot,
                            risk_usc=dec.risk_usc,
                            entry_utc=t_open,
                            entry_bar_m15_idx=p_ent.feat_row_idx,
                            entry_price=entry_px,
                            init_sl_price=sl_px,
                            cur_sl_price=sl_px,
                            tp_price=tp_px,
                            sl_dist_price=sl_dist,
                            entry_spread_pips=sp_pips,
                            entry_slippage_pips=slip_pips,
                            max_fav_price=entry_px,
                            max_adv_price=entry_px,
                            swap_days_charged=t_open // 86400,
                            ml_raw_score=p_ent.ml_raw,
                            ml_cal_prob=p_ent.ml_cal,
                            frozen_features=_freeze_features(feat_row, p_ent.candidate.direction),
                        )
                    )
            pending_delayed = still_pending

        # 1. Check exits on active positions on this M1 bar (WORST-CASE SL-FIRST TIE-BREAKER)
        still_open: List[ActivePosition] = []
        for pos in active:
            if pos.candidate.direction == "BUY":
                pos.max_fav_price = max(pos.max_fav_price, bid_h)
                pos.max_adv_price = min(pos.max_adv_price, bid_l)
                hit_sl = bid_l <= pos.cur_sl_price
                hit_tp = bid_h >= pos.tp_price
                if hit_sl:
                    exit_px = min(bid_o, pos.cur_sl_price) if bid_o < pos.cur_sl_price else pos.cur_sl_price
                    exit_reason = "SL+" if pos.be_moved else "SL"
                elif hit_tp:
                    exit_px = pos.tp_price
                    exit_reason = "TP"
                else:
                    exit_px = None
                    exit_reason = ""
            else:
                pos.max_fav_price = min(pos.max_fav_price, ask_l)
                pos.max_adv_price = max(pos.max_adv_price, ask_h)
                hit_sl = ask_h >= pos.cur_sl_price
                hit_tp = ask_l <= pos.tp_price
                if hit_sl:
                    exit_px = max(ask_o, pos.cur_sl_price) if ask_o > pos.cur_sl_price else pos.cur_sl_price
                    exit_reason = "SL+" if pos.be_moved else "SL"
                elif hit_tp:
                    exit_px = pos.tp_price
                    exit_reason = "TP"
                else:
                    exit_px = None
                    exit_reason = ""

            if exit_px is not None:
                slip_exit_pips = (0.5 * slip_norm) if exit_reason in ("SL", "SL+") else 0.0
                if pos.candidate.direction == "BUY":
                    raw_pips = (exit_px - pos.entry_price) / pip_size - slip_exit_pips
                else:
                    raw_pips = (pos.entry_price - exit_px) / pip_size - slip_exit_pips

                gross_usc = raw_pips * pos.lot * usc_per_pip_per_lot
                net_usc = gross_usc + pos.swap_usc
                net_r = net_usc / pos.risk_usc if pos.risk_usc > 0 else 0.0

                if pos.candidate.direction == "BUY":
                    mfe_r = (pos.max_fav_price - pos.entry_price) / pos.sl_dist_price
                    mae_r = (pos.entry_price - pos.max_adv_price) / pos.sl_dist_price
                else:
                    mfe_r = (pos.entry_price - pos.max_fav_price) / pos.sl_dist_price
                    mae_r = (pos.max_adv_price - pos.entry_price) / pos.sl_dist_price

                risk_engine.on_trade_closed(net_usc, net_r, t_close)
                row_rec = {
                    "trade_id": pos.trade_id,
                    "entry_utc": pos.entry_utc,
                    "exit_utc": t_close,
                    "duration_min": int((t_close - pos.entry_utc) // 60),
                    "playbook": pos.candidate.playbook,
                    "regime_id": pos.candidate.regime_id,
                    "session_id": pos.candidate.session_id,
                    "direction": pos.candidate.direction,
                    "reason": pos.candidate.reason,
                    "lot": pos.lot,
                    "sl_pips": pos.candidate.sl_pips,
                    "tp_pips": pos.candidate.tp_pips,
                    "planned_rr": pos.candidate.planned_rr,
                    "entry_price": round(pos.entry_price, 3),
                    "exit_price": round(exit_px, 3),
                    "exit_reason": exit_reason,
                    "entry_spread_pips": round(pos.entry_spread_pips, 3),
                    "entry_slippage_pips": round(pos.entry_slippage_pips, 3),
                    "gross_usc": round(gross_usc, 4),
                    "swap_usc": round(pos.swap_usc, 4),
                    "net_usc": round(net_usc, 4),
                    "risk_usc": round(pos.risk_usc, 4),
                    "net_r": round(net_r, 4),
                    "mfe_r": round(max(0.0, mfe_r), 4),
                    "mae_r": round(max(0.0, mae_r), 4),
                    "ml_raw_score": round(pos.ml_raw_score, 5),
                    "ml_cal_prob": round(pos.ml_cal_prob, 5),
                    "balance_after_usc": round(risk_engine.balance_usc, 4),
                }
                row_rec.update(pos.frozen_features)
                closed_trades.append(row_rec)
            else:
                cur_day = t_open // 86400
                if m1_roll[k] and cur_day > pos.swap_days_charged:
                    pos.swap_days_charged = cur_day
                    sw_pips = swap_long_pips if pos.candidate.direction == "BUY" else swap_short_pips
                    pos.swap_usc += sw_pips * pos.lot * usc_per_pip_per_lot
                still_open.append(pos)
        active = still_open

        # 2. Advance M15 closed-bar pointer
        while m15_ptr < n_m15 and m15_close_utc[m15_ptr] < t_open:
            m15_ptr += 1

        if m15_ptr < n_m15 and m15_close_utc[m15_ptr] == t_open:
            cur_m15_c = float(m15_close[m15_ptr])
            cur_m15_atr = float(m15_atr[m15_ptr])
            rem_active: List[ActivePosition] = []
            for pos in active:
                bars_held = m15_ptr - pos.entry_bar_m15_idx
                if pos.candidate.direction == "BUY":
                    prog_r = (cur_m15_c - pos.entry_price) / pos.sl_dist_price
                else:
                    prog_r = (pos.entry_price - cur_m15_c) / pos.sl_dist_price

                max_bars = ts_bars_map.get(pos.candidate.playbook, 16)
                if bars_held >= max_bars and prog_r < ts_min_r:
                    exit_px = bid_o if pos.candidate.direction == "BUY" else ask_o
                    raw_pips = (
                        (exit_px - pos.entry_price) / pip_size
                        if pos.candidate.direction == "BUY"
                        else (pos.entry_price - exit_px) / pip_size
                    ) - 0.5 * slip_norm
                    gross_usc = raw_pips * pos.lot * usc_per_pip_per_lot
                    net_usc = gross_usc + pos.swap_usc
                    net_r = net_usc / pos.risk_usc if pos.risk_usc > 0 else 0.0
                    risk_engine.on_trade_closed(net_usc, net_r, t_open)
                    row_rec = {
                        "trade_id": pos.trade_id,
                        "entry_utc": pos.entry_utc,
                        "exit_utc": t_open,
                        "duration_min": int((t_open - pos.entry_utc) // 60),
                        "playbook": pos.candidate.playbook,
                        "regime_id": pos.candidate.regime_id,
                        "session_id": pos.candidate.session_id,
                        "direction": pos.candidate.direction,
                        "reason": pos.candidate.reason,
                        "lot": pos.lot,
                        "sl_pips": pos.candidate.sl_pips,
                        "tp_pips": pos.candidate.tp_pips,
                        "planned_rr": pos.candidate.planned_rr,
                        "entry_price": round(pos.entry_price, 3),
                        "exit_price": round(exit_px, 3),
                        "exit_reason": "TIME_STOP",
                        "entry_spread_pips": round(pos.entry_spread_pips, 3),
                        "entry_slippage_pips": round(pos.entry_slippage_pips, 3),
                        "gross_usc": round(gross_usc, 4),
                        "swap_usc": round(pos.swap_usc, 4),
                        "net_usc": round(net_usc, 4),
                        "risk_usc": round(pos.risk_usc, 4),
                        "net_r": round(net_r, 4),
                        "mfe_r": round(max(0.0, prog_r), 4),
                        "mae_r": 0.0,
                        "ml_raw_score": round(pos.ml_raw_score, 5),
                        "ml_cal_prob": round(pos.ml_cal_prob, 5),
                        "balance_after_usc": round(risk_engine.balance_usc, 4),
                    }
                    row_rec.update(pos.frozen_features)
                    closed_trades.append(row_rec)
                    continue

                if not pos.be_moved and prog_r >= be_trig_r:
                    if pos.candidate.direction == "BUY":
                        new_sl = pos.entry_price + be_lock_frac * pos.sl_dist_price
                        if new_sl > pos.cur_sl_price and new_sl < bid_o - 3.5 * pip_size:
                            pos.cur_sl_price = new_sl
                            pos.be_moved = True
                    else:
                        new_sl = pos.entry_price - be_lock_frac * pos.sl_dist_price
                        if new_sl < pos.cur_sl_price and new_sl > ask_o + 3.5 * pip_size:
                            pos.cur_sl_price = new_sl
                            pos.be_moved = True

                if prog_r >= trail_trig_r and cur_m15_atr > 0:
                    pos.trail_active = True
                    trail_dist = trail_atr_mult * cur_m15_atr
                    if pos.candidate.direction == "BUY":
                        cand_sl = cur_m15_c - trail_dist
                        if cand_sl > pos.cur_sl_price and cand_sl < bid_o - 3.5 * pip_size:
                            pos.cur_sl_price = cand_sl
                            pos.be_moved = True
                    else:
                        cand_sl = cur_m15_c + trail_dist
                        if cand_sl < pos.cur_sl_price and cand_sl > ask_o + 3.5 * pip_size:
                            pos.cur_sl_price = cand_sl
                            pos.be_moved = True

                rem_active.append(pos)
            active = rem_active

            if eval_start_utc is None or t_open >= eval_start_utc:
                flt = 0.0
                for pos in active:
                    if pos.candidate.direction == "BUY":
                        flt += ((bid_o - pos.entry_price) / pip_size) * pos.lot * usc_per_pip_per_lot
                    else:
                        flt += ((pos.entry_price - ask_o) / pip_size) * pos.lot * usc_per_pip_per_lot
                equity_curve.append(
                    {
                        "utc": t_open,
                        "balance_usc": risk_engine.balance_usc,
                        "equity_usc": risk_engine.balance_usc + flt,
                    }
                )

            sig = sig_by_utc.get(t_open)
            if sig is not None:
                feat_row = m15_feat_df.iloc[m15_ptr]
                frozen = _freeze_features(feat_row, sig.direction)
                m_edge = 1.0
                ml_raw, ml_cal = 0.5, 0.5
                if ml_bundle is not None:
                    ml_raw, ml_cal = _eval_ml_bundle(ml_bundle, frozen, sig)
                    ml_all_evals.append({"decision_utc": t_open, "ml_cal": ml_cal})
                    if ml_cal < ml_bundle.decision_threshold:
                        ml_vetoed += 1
                        continue
                    m_edge = compute_bounded_edge_multiplier(ml_cal, sig.planned_rr, float(r_cfg["base_risk_pct"]))

                if entry_delay_m1_bars > 0 and k + entry_delay_m1_bars < n_m1:
                    pending_delayed.append(
                        PendingDelayedEntry(
                            candidate=sig,
                            feat_row_idx=m15_ptr,
                            execute_at_m1_idx=k + int(entry_delay_m1_bars),
                            m_edge=m_edge,
                            ml_raw=ml_raw,
                            ml_cal=ml_cal,
                        )
                    )
                else:
                    atr_r = float(feat_row["atr_ratio_m15_50"])
                    flt = 0.0
                    for pos in active:
                        if pos.candidate.direction == "BUY":
                            flt += ((bid_o - pos.entry_price) / pip_size) * pos.lot * usc_per_pip_per_lot
                        else:
                            flt += ((pos.entry_price - ask_o) / pip_size) * pos.lot * usc_per_pip_per_lot
                    open_risks = [
                        OpenPositionRisk(p.trade_id, p.candidate.direction, p.lot, p.candidate.sl_pips, p.risk_usc, p.be_moved)
                        for p in active
                    ]
                    dec = risk_engine.evaluate_entry(
                        utc_epoch=t_open,
                        direction=sig.direction,
                        sl_pips=sig.sl_pips,
                        atr_ratio_m15=atr_r,
                        open_positions=open_risks,
                        floating_usc=flt,
                        m_edge=m_edge,
                    )
                    if not dec.approved:
                        rejected_counts[dec.reason] = rejected_counts.get(dec.reason, 0) + 1
                    else:
                        slip_pips = slip_high if atr_r >= high_vol_thr else slip_norm
                        slip_px = slip_pips * pip_size
                        sl_dist = sig.sl_pips * pip_size
                        tp_dist = sig.tp_pips * pip_size
                        if sig.direction == "BUY":
                            entry_px = ask_o + slip_px
                            sl_px = entry_px - sl_dist
                            tp_px = entry_px + tp_dist
                        else:
                            entry_px = bid_o - slip_px
                            sl_px = entry_px + sl_dist
                            tp_px = entry_px - tp_dist

                        trade_seq += 1
                        active.append(
                            ActivePosition(
                                trade_id=trade_seq,
                                candidate=sig,
                                lot=dec.lot,
                                risk_usc=dec.risk_usc,
                                entry_utc=t_open,
                                entry_bar_m15_idx=m15_ptr,
                                entry_price=entry_px,
                                init_sl_price=sl_px,
                                cur_sl_price=sl_px,
                                tp_price=tp_px,
                                sl_dist_price=sl_dist,
                                entry_spread_pips=sp_pips,
                                entry_slippage_pips=slip_pips,
                                max_fav_price=entry_px,
                                max_adv_price=entry_px,
                                swap_days_charged=t_open // 86400,
                                ml_raw_score=ml_raw,
                                ml_cal_prob=ml_cal,
                                frozen_features=frozen,
                            )
                        )

    trades_df = pd.DataFrame(closed_trades)
    eq_df = pd.DataFrame(equity_curve)
    meta = {
        "total_signals_evaluated": len(sig_by_utc),
        "ml_vetoed": ml_vetoed,
        "total_trades_executed": len(closed_trades),
        "open_at_end": len(active),
        "rejected_by_risk": rejected_counts,
        "final_balance_usc": round(risk_engine.balance_usc, 2),
    }
    return trades_df, eq_df, meta
