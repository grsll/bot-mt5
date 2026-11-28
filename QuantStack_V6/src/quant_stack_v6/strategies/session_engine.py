"""Session permission matrix & trade window validation for XAUUSD V6.0 (Phase 3B Refined)."""

from __future__ import annotations

from quant_stack_v6.data_engine.utc_dst import SessionId


def is_session_tradable(session_id: int) -> bool:
    # Phase 3B empirical decision: ASIA disabled (negative expectancy after 2.8p spread)
    return session_id in (
        int(SessionId.LONDON_OPEN),
        int(SessionId.LDN_NY_OVERLAP),
        int(SessionId.NY_LATE),
    )


def allowed_playbooks_for_session(session_id: int) -> tuple[str, ...]:
    if session_id == int(SessionId.LONDON_OPEN):
        return ("PB_A_SESSION_BREAKOUT", "PB_B_TREND_PULLBACK")
    if session_id == int(SessionId.LDN_NY_OVERLAP):
        return ("PB_A_SESSION_BREAKOUT", "PB_B_TREND_PULLBACK")
    if session_id == int(SessionId.NY_LATE):
        return ("PB_B_TREND_PULLBACK",)
    return ()
