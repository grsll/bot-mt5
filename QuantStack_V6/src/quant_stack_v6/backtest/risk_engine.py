"""Cent Account (10,000 USC) Risk Management & Equity Protection Engine."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Dict, List, Optional


@dataclass
class OpenPositionRisk:
    trade_id: int
    direction: str
    lot: float
    sl_pips: float
    risk_usc: float
    is_be_protected: bool = False


@dataclass
class RiskDecision:
    approved: bool
    lot: float
    risk_usc: float
    reason: str


class CentRiskEngine:
    """Enforces QUANT-STACK V6.0 money management on 10,000 USC Cent account."""

    def __init__(
        self,
        initial_balance_usc: float = 10000.0,
        pip_value_per_001_lot_usc: float = 0.10,
        min_lot: float = 0.01,
        lot_step: float = 0.01,
        max_lot: float = 50.0,
        base_risk_pct: float = 0.0060,
        hard_risk_cap_pct: float = 0.0125,
        max_open_heat_pct: float = 0.0150,
        max_same_dir_positions: int = 1,
        allow_second_if_first_be: bool = True,
        min_lot_reject_ratio: float = 1.25,
        soft_daily_loss_pct: float = 0.0200,
        hard_daily_loss_pct: float = 0.0300,
        max_weekly_dd_pct: float = 0.0600,
        hwm_tier1_dd_pct: float = 0.0800,
        hwm_tier2_dd_pct: float = 0.1200,
        hwm_tier3_halt_pct: float = 0.1500,
        consec_sl_pause_count: int = 3,
        consec_sl_pause_minutes: int = 120,
        consec_sl_throttle_count: int = 5,
    ) -> None:
        self.balance_usc = float(initial_balance_usc)
        self.hwm_usc = float(initial_balance_usc)
        self.pip_value_per_001_lot_usc = float(pip_value_per_001_lot_usc)
        self.min_lot = float(min_lot)
        self.lot_step = float(lot_step)
        self.max_lot = float(max_lot)

        self.base_risk_pct = float(base_risk_pct)
        self.hard_risk_cap_pct = float(hard_risk_cap_pct)
        self.max_open_heat_pct = float(max_open_heat_pct)
        self.max_same_dir_positions = int(max_same_dir_positions)
        self.allow_second_if_first_be = bool(allow_second_if_first_be)
        self.min_lot_reject_ratio = float(min_lot_reject_ratio)

        self.soft_daily_loss_pct = float(soft_daily_loss_pct)
        self.hard_daily_loss_pct = float(hard_daily_loss_pct)
        self.max_weekly_dd_pct = float(max_weekly_dd_pct)
        self.hwm_tier1_dd_pct = float(hwm_tier1_dd_pct)
        self.hwm_tier2_dd_pct = float(hwm_tier2_dd_pct)
        self.hwm_tier3_halt_pct = float(hwm_tier3_halt_pct)

        self.consec_sl_pause_count = int(consec_sl_pause_count)
        self.consec_sl_pause_sec = int(consec_sl_pause_minutes) * 60
        self.consec_sl_throttle_count = int(consec_sl_throttle_count)

        self.cur_day: int = -1
        self.day_start_balance: float = float(initial_balance_usc)
        self.cur_week: tuple[int, int] = (-1, -1)
        self.week_start_balance: float = float(initial_balance_usc)

        self.consec_sl: int = 0
        self.cooldown_until_utc: int = 0
        self.streak_throttled: bool = False
        self.global_halted: bool = False

    def _sync_periods(self, utc_epoch: int, floating_usc: float = 0.0) -> None:
        import datetime as dt

        d_obj = dt.datetime.fromtimestamp(utc_epoch, tz=dt.timezone.utc)
        day_id = utc_epoch // 86400
        iso = d_obj.isocalendar()
        week_id = (iso.year, iso.week)
        eq = self.balance_usc + floating_usc

        if day_id != self.cur_day:
            self.cur_day = day_id
            self.day_start_balance = eq
        if week_id != self.cur_week:
            self.cur_week = week_id
            self.week_start_balance = eq
        if eq > self.hwm_usc:
            self.hwm_usc = eq

    def on_trade_closed(self, net_usc: float, net_r: float, close_utc: int) -> None:
        self.balance_usc += float(net_usc)
        if self.balance_usc > self.hwm_usc:
            self.hwm_usc = self.balance_usc

        if net_r < -0.25:
            self.consec_sl += 1
            if self.consec_sl >= self.consec_sl_pause_count:
                self.cooldown_until_utc = close_utc + self.consec_sl_pause_sec
            if self.consec_sl >= self.consec_sl_throttle_count:
                self.streak_throttled = True
        elif net_r >= 1.0:
            self.consec_sl = 0
            self.streak_throttled = False
        elif net_usc > 0:
            self.consec_sl = 0

        hwm_dd = (self.hwm_usc - self.balance_usc) / self.hwm_usc if self.hwm_usc > 0 else 0.0
        if hwm_dd >= self.hwm_tier3_halt_pct:
            self.global_halted = True

    def _dd_multiplier(self, equity_usc: float) -> tuple[float, Optional[str]]:
        if self.global_halted or equity_usc <= 0:
            return 0.0, "GLOBAL_HWM_HALT"

        hwm_dd = (self.hwm_usc - equity_usc) / self.hwm_usc if self.hwm_usc > 0 else 0.0
        if hwm_dd >= self.hwm_tier3_halt_pct:
            self.global_halted = True
            return 0.0, "GLOBAL_HWM_HALT"

        week_dd = (self.week_start_balance - equity_usc) / self.week_start_balance if self.week_start_balance > 0 else 0.0
        if week_dd >= self.max_weekly_dd_pct:
            return 0.0, "WEEKLY_DD_LIMIT"

        day_dd = (self.day_start_balance - equity_usc) / self.day_start_balance if self.day_start_balance > 0 else 0.0
        if day_dd >= self.hard_daily_loss_pct:
            return 0.0, "DAILY_HARD_LOSS_LIMIT"

        m_dd = 1.0
        if hwm_dd >= self.hwm_tier2_dd_pct:
            m_dd = min(m_dd, 0.25)
        elif hwm_dd >= self.hwm_tier1_dd_pct:
            m_dd = min(m_dd, 0.50)

        if day_dd >= self.soft_daily_loss_pct:
            m_dd = min(m_dd, 0.50)

        if self.streak_throttled:
            m_dd = min(m_dd, 0.50)
        return m_dd, None

    def evaluate_entry(
        self,
        utc_epoch: int,
        direction: str,
        sl_pips: float,
        atr_ratio_m15: float,
        open_positions: List[OpenPositionRisk],
        floating_usc: float = 0.0,
        m_edge: float = 1.0,
    ) -> RiskDecision:
        self._sync_periods(utc_epoch, floating_usc)
        equity_usc = self.balance_usc + floating_usc

        if utc_epoch < self.cooldown_until_utc:
            return RiskDecision(False, 0.0, 0.0, "CONSEC_SL_COOLDOWN")

        m_dd, halt_reason = self._dd_multiplier(equity_usc)
        if halt_reason is not None or m_dd <= 0.0:
            return RiskDecision(False, 0.0, 0.0, halt_reason or "DD_HALT")

        # Same-direction exposure & free-roll rule
        same_dir = [p for p in open_positions if p.direction == direction]
        if len(same_dir) >= self.max_same_dir_positions:
            if not (self.allow_second_if_first_be and len(same_dir) == 1 and same_dir[0].is_be_protected):
                return RiskDecision(False, 0.0, 0.0, "MAX_SAME_DIR_EXPOSURE")

        # Volatility targeting multiplier [0.50, 1.00]
        m_vol = 1.0 if atr_ratio_m15 <= 1.30 else max(0.50, 1.30 / atr_ratio_m15)
        risk_pct_eff = min(self.hard_risk_cap_pct, self.base_risk_pct * m_vol * m_edge * m_dd)
        target_risk_usc = equity_usc * risk_pct_eff

        # Open heat check (sum of current unprotected risk)
        cur_open_heat = sum(0.0 if p.is_be_protected else p.risk_usc for p in open_positions)
        max_heat_usc = equity_usc * self.max_open_heat_pct
        if cur_open_heat >= max_heat_usc:
            return RiskDecision(False, 0.0, 0.0, "MAX_OPEN_HEAT")

        avail_heat_usc = max_heat_usc - cur_open_heat
        budget_usc = min(target_risk_usc, avail_heat_usc)

        # Cent lot calculation: 0.01 lot = pip_value_per_001_lot_usc (0.10 USC/pip)
        # => 1.00 lot = 10.0 USC/pip
        usc_per_pip_per_1lot = self.pip_value_per_001_lot_usc / self.min_lot
        loss_per_1lot_usc = max(1e-6, sl_pips * usc_per_pip_per_1lot)

        raw_lot = budget_usc / loss_per_1lot_usc
        min_lot_risk_usc = loss_per_1lot_usc * self.min_lot

        if raw_lot < self.min_lot:
            if min_lot_risk_usc > self.min_lot_reject_ratio * budget_usc:
                return RiskDecision(False, 0.0, 0.0, "REJECT_MIN_LOT_OVER_RISK")
            lot = self.min_lot
        else:
            steps = int((raw_lot + 1e-9) // self.lot_step)
            lot = round(min(self.max_lot, max(self.min_lot, steps * self.lot_step)), 2)

        actual_risk_usc = round(lot * loss_per_1lot_usc, 4)
        return RiskDecision(True, lot, actual_risk_usc, "APPROVED")
