"""Deterministic 3-Playbook Strategy Engine for XAUUSD (Closed M15 Bar Evaluation)."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Dict, List, Optional

import numpy as np
import pandas as pd

from quant_stack_v6.data_engine.utc_dst import SessionId
from quant_stack_v6.features.regime import MarketRegime


@dataclass(frozen=True)
class SignalCandidate:
    bar_idx: int
    decision_utc: int
    playbook: str
    regime_id: int
    session_id: int
    direction: str  # "BUY" or "SELL"
    sl_pips: float
    tp_pips: float
    planned_rr: float
    priority: int
    reason: str


def _clamp_sl_pips(raw_sl_pips: float, atr_pips: float, min_sl_pips: float, med_spread_pips: float) -> float:
    floor_pips = max(min_sl_pips, med_spread_pips * 8.0, 1.15 * atr_pips)
    ceil_pips = max(floor_pips, 2.20 * atr_pips)
    return round(float(np.clip(raw_sl_pips, floor_pips, ceil_pips)), 1)


def generate_playbook_candidates(
    feat_df: pd.DataFrame,
    min_sl_pips: float = 35.0,
) -> List[SignalCandidate]:
    """Scan causal M15 feature frame bar-by-bar and emit raw candidates per permitted playbook.

    All checks strictly use closed-bar values (row i = bar[1] just closed, row i-1 = bar[2]).
    """
    candidates: List[SignalCandidate] = []
    if len(feat_df) < 250:
        return candidates

    # Extract numpy arrays for fast deterministic iteration
    close = feat_df["close"].to_numpy()
    open_p = feat_df["open"].to_numpy()
    high = feat_df["high"].to_numpy()
    low = feat_df["low"].to_numpy()
    atr_pips = feat_df["m15_atr_pips"].to_numpy()
    atr_price = feat_df["m15_atr"].to_numpy()
    ema20 = feat_df["ema20_m15"].to_numpy()
    ema50 = feat_df["ema50_m15"].to_numpy()
    rsi = feat_df["rsi14_m15"].to_numpy()
    body_r = feat_df["body_to_range_ratio"].to_numpy()
    up_w = feat_df["upper_wick_ratio"].to_numpy()
    lo_w = feat_df["lower_wick_ratio"].to_numpy()
    rng_atr = feat_df["bar_range_to_atr"].to_numpy()
    bb_rank = feat_df["bb_width_pct_rank_100"].to_numpy()
    bb_up = feat_df["bb_upper"].to_numpy()
    bb_lo = feat_df["bb_lower"].to_numpy()
    z_vwap = feat_df["zscore_vwap_m15"].to_numpy()
    vwap = feat_df["vwap_m15"].to_numpy()
    h1_dist = feat_df["ema50_200_dist_h1_atr"].to_numpy()
    h1_slope = feat_df["h1_ema50_slope_atr"].to_numpy()
    h4_dist = feat_df["h4_ema50_200_dist_atr"].to_numpy()
    er_h1 = feat_df["kaufman_er_h1"].to_numpy()
    asia_h = feat_df["asia_high"].to_numpy()
    asia_l = feat_df["asia_low"].to_numpy()
    asia_ok = feat_df["asia_valid"].to_numpy()
    pdh = feat_df["pdh"].to_numpy()
    pdl = feat_df["pdl"].to_numpy()
    d_atr = feat_df["daily_atr_est"].to_numpy()
    sw_l12 = feat_df["swing_low_12"].to_numpy()
    sw_h12 = feat_df["swing_high_12"].to_numpy()
    med_sp = feat_df["rolling_med_spread"].to_numpy()
    regimes = feat_df["regime_id"].to_numpy()
    sessions = feat_df["session_id"].to_numpy()
    close_utc = feat_df["bar_close_utc"].to_numpy()

    # Track last Asian breakout per UTC day so Playbook A fires once per directional break
    pb_a_fired_day: Dict[tuple[int, str], bool] = {}

    for i in range(210, len(feat_df)):
        reg = int(regimes[i])
        if reg == int(MarketRegime.CHAOTIC_EVENT):
            continue
        sid = int(sessions[i])
        if sid in (int(SessionId.ROLLOVER_DEAD), int(SessionId.FRIDAY_CUTOFF), int(SessionId.WEEKEND)):
            continue

        atr_p = float(atr_pips[i])
        atr_px = float(atr_price[i])
        if np.isnan(atr_p) or atr_p < 12.0:
            continue

        utc_day = int(close_utc[i] // 86400)
        c0 = float(close[i])
        c1 = float(close[i - 1])
        o0 = float(open_p[i])
        h0 = float(high[i])
        l0 = float(low[i])

        # ================================================================
        # PLAYBOOK A: Session & Volatility Compression Breakout (London / NY Overlap)
        # ================================================================
        if sid in (int(SessionId.LONDON_OPEN), int(SessionId.LDN_NY_OVERLAP)):
            # Variant A1: Asian Range Breakout (clean expansion outside Asia H/L)
            if asia_ok[i] and not np.isnan(asia_h[i]) and not np.isnan(asia_l[i]):
                asia_rng = float(asia_h[i] - asia_l[i])
                if 0.25 * d_atr[i] <= asia_rng <= 1.25 * d_atr[i]:
                    # Bullish ORB break (Phase 3B: strictly aligned with H1 trend)
                    if (
                        c1 <= asia_h[i]
                        and c0 > asia_h[i] + 0.10 * atr_px
                        and body_r[i] >= 0.45
                        and 0.85 <= rng_atr[i] <= 2.30
                        and h1_dist[i] >= 0.25
                        and h1_slope[i] >= 0.05
                        and not pb_a_fired_day.get((utc_day, "BUY"), False)
                    ):
                        asia_mid = 0.5 * (asia_h[i] + asia_l[i])
                        raw_sl = max((c0 - asia_mid) / 0.10, 1.35 * atr_p)
                        sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                        tp_p = round(sl_p * 2.0, 1)
                        pb_a_fired_day[(utc_day, "BUY")] = True
                        candidates.append(
                            SignalCandidate(
                                bar_idx=i,
                                decision_utc=int(close_utc[i]),
                                playbook="PB_A_SESSION_BREAKOUT",
                                regime_id=reg,
                                session_id=sid,
                                direction="BUY",
                                sl_pips=sl_p,
                                tp_pips=tp_p,
                                planned_rr=2.0,
                                priority=2,
                                reason="ASIA_ORB_UP",
                            )
                        )
                    # Bearish ORB break (Phase 3B: strictly aligned with H1 trend)
                    elif (
                        c1 >= asia_l[i]
                        and c0 < asia_l[i] - 0.10 * atr_px
                        and body_r[i] >= 0.45
                        and 0.85 <= rng_atr[i] <= 2.30
                        and h1_dist[i] <= -0.25
                        and h1_slope[i] <= -0.05
                        and not pb_a_fired_day.get((utc_day, "SELL"), False)
                    ):
                        asia_mid = 0.5 * (asia_h[i] + asia_l[i])
                        raw_sl = max((asia_mid - c0) / 0.10, 1.35 * atr_p)
                        sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                        tp_p = round(sl_p * 2.0, 1)
                        pb_a_fired_day[(utc_day, "SELL")] = True
                        candidates.append(
                            SignalCandidate(
                                bar_idx=i,
                                decision_utc=int(close_utc[i]),
                                playbook="PB_A_SESSION_BREAKOUT",
                                regime_id=reg,
                                session_id=sid,
                                direction="SELL",
                                sl_pips=sl_p,
                                tp_pips=tp_p,
                                planned_rr=2.0,
                                priority=2,
                                reason="ASIA_ORB_DN",
                            )
                        )

            # Variant A2: Bollinger Squeeze Expansion aligned with H1 trend
            if (
                bb_rank[i - 1] <= 0.25
                and not np.isnan(bb_up[i])
                and body_r[i] >= 0.50
                and 1.00 <= rng_atr[i] <= 2.20
            ):
                if c0 > bb_up[i] and c1 <= bb_up[i - 1] and h1_dist[i] > 0.25 and h1_slope[i] > 0.05:
                    raw_sl = max((c0 - float(sw_l12[i])) / 0.10 + 0.2 * atr_p, 1.3 * atr_p)
                    sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                    tp_p = round(sl_p * 2.0, 1)
                    candidates.append(
                        SignalCandidate(
                            bar_idx=i,
                            decision_utc=int(close_utc[i]),
                            playbook="PB_A_SESSION_BREAKOUT",
                            regime_id=reg,
                            session_id=sid,
                            direction="BUY",
                            sl_pips=sl_p,
                            tp_pips=tp_p,
                            planned_rr=2.0,
                            priority=2,
                            reason="BB_SQUEEZE_UP",
                        )
                    )
                elif c0 < bb_lo[i] and c1 >= bb_lo[i - 1] and h1_dist[i] < -0.25 and h1_slope[i] < -0.05:
                    raw_sl = max((float(sw_h12[i]) - c0) / 0.10 + 0.2 * atr_p, 1.3 * atr_p)
                    sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                    tp_p = round(sl_p * 2.0, 1)
                    candidates.append(
                        SignalCandidate(
                            bar_idx=i,
                            decision_utc=int(close_utc[i]),
                            playbook="PB_A_SESSION_BREAKOUT",
                            regime_id=reg,
                            session_id=sid,
                            direction="SELL",
                            sl_pips=sl_p,
                            tp_pips=tp_p,
                            planned_rr=2.0,
                            priority=2,
                            reason="BB_SQUEEZE_DN",
                        )
                    )

        # ================================================================
        # PLAYBOOK B: Structured Trend Pullback (London / NY)
        # ================================================================
        if (
            reg in (int(MarketRegime.TREND_NORMAL), int(MarketRegime.TREND_HIGH_VOL))
            and sid in (int(SessionId.LONDON_OPEN), int(SessionId.LDN_NY_OVERLAP), int(SessionId.NY_LATE))
        ):
            # Bullish pullback to M15 EMA20/EMA50 value zone + rejection close
            bull_htf = (h1_dist[i] >= 0.45) and (h1_slope[i] >= 0.10) and (h4_dist[i] > -0.20)
            bear_htf = (h1_dist[i] <= -0.45) and (h1_slope[i] <= -0.10) and (h4_dist[i] < 0.20)

            if bull_htf and ema20[i] > ema50[i]:
                touched_zone = (l0 <= ema20[i] + 0.25 * atr_px) and (l0 >= ema50[i] - 0.60 * atr_px)
                bull_reject = (c0 > o0) and (c0 > ema20[i]) and (body_r[i] >= 0.35) and (up_w[i] <= 0.35)
                rsi_ok = 40.0 <= rsi[i] <= 63.0
                if touched_zone and bull_reject and rsi_ok and rng_atr[i] <= 2.2:
                    raw_sl = max((c0 - float(sw_l12[i])) / 0.10 + 0.25 * atr_p, 1.35 * atr_p)
                    sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                    tp_p = round(sl_p * 1.9, 1)
                    candidates.append(
                        SignalCandidate(
                            bar_idx=i,
                            decision_utc=int(close_utc[i]),
                            playbook="PB_B_TREND_PULLBACK",
                            regime_id=reg,
                            session_id=sid,
                            direction="BUY",
                            sl_pips=sl_p,
                            tp_pips=tp_p,
                            planned_rr=1.9,
                            priority=3,
                            reason="TREND_PB_UP",
                        )
                    )

            elif bear_htf and ema20[i] < ema50[i]:
                touched_zone = (h0 >= ema20[i] - 0.25 * atr_px) and (h0 <= ema50[i] + 0.60 * atr_px)
                bear_reject = (c0 < o0) and (c0 < ema20[i]) and (body_r[i] >= 0.35) and (lo_w[i] <= 0.35)
                rsi_ok = 37.0 <= rsi[i] <= 60.0
                if touched_zone and bear_reject and rsi_ok and rng_atr[i] <= 2.2:
                    raw_sl = max((float(sw_h12[i]) - c0) / 0.10 + 0.25 * atr_p, 1.35 * atr_p)
                    sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                    tp_p = round(sl_p * 1.9, 1)
                    candidates.append(
                        SignalCandidate(
                            bar_idx=i,
                            decision_utc=int(close_utc[i]),
                            playbook="PB_B_TREND_PULLBACK",
                            regime_id=reg,
                            session_id=sid,
                            direction="SELL",
                            sl_pips=sl_p,
                            tp_pips=tp_p,
                            planned_rr=1.9,
                            priority=3,
                            reason="TREND_PB_DN",
                        )
                    )

        # ================================================================
        # PLAYBOOK C: DISABLED in Phase 3B (Empirical Dev PF=0.766, -1500 USC drag)
        # ================================================================
        if False and (
            reg == int(MarketRegime.RANGE_LOW_VOL)
            and er_h1[i] < 0.35
            and sid in (int(SessionId.ASIA), int(SessionId.LONDON_OPEN), int(SessionId.LDN_NY_OVERLAP))
        ):
            # Sweep of Asian Low / PDL OR extreme VWAP lower band with bullish reclaim
            swept_low_lvl = (
                (asia_ok[i] and l0 < asia_l[i] and c0 > asia_l[i])
                or (not np.isnan(pdl[i]) and l0 < pdl[i] and c0 > pdl[i])
            )
            vwap_stretch_buy = (z_vwap[i - 1] <= -1.9 or z_vwap[i] <= -1.8) and (vwap[i] - c0) / 0.10 >= 1.2 * atr_p
            if (swept_low_lvl or vwap_stretch_buy) and (lo_w[i] >= 0.38 or (c0 > o0 and body_r[i] >= 0.40)) and rsi[i] <= 46.0:
                raw_sl = max((c0 - l0) / 0.10 + 0.30 * atr_p, 1.25 * atr_p)
                sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                tp_p = round(sl_p * 1.6, 1)
                candidates.append(
                    SignalCandidate(
                        bar_idx=i,
                        decision_utc=int(close_utc[i]),
                        playbook="PB_C_LIQ_SWEEP_REVERSION",
                        regime_id=reg,
                        session_id=sid,
                        direction="BUY",
                        sl_pips=sl_p,
                        tp_pips=tp_p,
                        planned_rr=1.6,
                        priority=1,
                        reason="SWEEP_RECLAIM_UP" if swept_low_lvl else "VWAP_MR_UP",
                    )
                )

            # Sweep of Asian High / PDH OR extreme VWAP upper band with bearish reclaim
            swept_high_lvl = (
                (asia_ok[i] and h0 > asia_h[i] and c0 < asia_h[i])
                or (not np.isnan(pdh[i]) and h0 > pdh[i] and c0 < pdh[i])
            )
            vwap_stretch_sell = (z_vwap[i - 1] >= 1.9 or z_vwap[i] >= 1.8) and (c0 - vwap[i]) / 0.10 >= 1.2 * atr_p
            if (swept_high_lvl or vwap_stretch_sell) and (up_w[i] >= 0.38 or (c0 < o0 and body_r[i] >= 0.40)) and rsi[i] >= 54.0:
                raw_sl = max((h0 - c0) / 0.10 + 0.30 * atr_p, 1.25 * atr_p)
                sl_p = _clamp_sl_pips(raw_sl, atr_p, min_sl_pips, float(med_sp[i]))
                tp_p = round(sl_p * 1.6, 1)
                candidates.append(
                    SignalCandidate(
                        bar_idx=i,
                        decision_utc=int(close_utc[i]),
                        playbook="PB_C_LIQ_SWEEP_REVERSION",
                        regime_id=reg,
                        session_id=sid,
                        direction="SELL",
                        sl_pips=sl_p,
                        tp_pips=tp_p,
                        planned_rr=1.6,
                        priority=1,
                        reason="SWEEP_RECLAIM_DN" if swept_high_lvl else "VWAP_MR_DN",
                    )
                )

    return candidates
