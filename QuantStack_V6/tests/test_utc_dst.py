"""Unit tests for UTC & EU/US DST conversion and session classification."""

import datetime as dt
import numpy as np

from quant_stack_v6.data_engine.utc_dst import (
    SessionId,
    classify_session_utc,
    classify_session_utc_vectorized,
    server_epoch_to_utc_epoch_series,
    server_offset_seconds_from_naive_server_dt,
)


def test_valetax_winter_and_summer_offsets():
    # Nov 26 (US Standard Time): Valetax server is UTC+2 (7200s)
    winter_srv = dt.datetime(2026, 11, 26, 14, 46, 0)
    assert server_offset_seconds_from_naive_server_dt(winter_srv) == 7200

    # July 15 (US EDT): Valetax server is UTC+3 (10800s)
    summer_srv = dt.datetime(2026, 7, 15, 14, 46, 0)
    assert server_offset_seconds_from_naive_server_dt(summer_srv) == 10800


def test_vectorized_server_epoch_conversion():
    winter_ep = int(dt.datetime(2026, 11, 26, 12, 0, tzinfo=dt.timezone.utc).timestamp())
    summer_ep = int(dt.datetime(2026, 7, 15, 12, 0, tzinfo=dt.timezone.utc).timestamp())
    utc_eps = server_epoch_to_utc_epoch_series(np.array([winter_ep, summer_ep]))
    assert utc_eps[0] == winter_ep - 7200
    assert utc_eps[1] == summer_ep - 10800


def test_eu_us_dst_mismatch_weeks():
    # Nov 1, 2026: US fell back to EST (01 Nov), UK already on GMT (25 Oct) -> 13:00 UTC is 13:00 LDN & 08:00 NY
    # Wait: Oct 28, 2026 is IN the mismatch week (UK fell back Oct 25 to GMT, US still on EDT until Nov 1):
    # At 12:30 UTC on Oct 28: London=12:30 (open), NY=08:30 (open) -> LDN_NY_OVERLAP
    t_oct28 = dt.datetime(2026, 10, 28, 12, 30, tzinfo=dt.timezone.utc)
    assert classify_session_utc(t_oct28) == SessionId.LDN_NY_OVERLAP

    # At 07:30 UTC on Oct 28 (London is GMT, opens 08:00 GMT = 08:00 UTC): still ASIA!
    t_oct28_early = dt.datetime(2026, 10, 28, 7, 30, tzinfo=dt.timezone.utc)
    assert classify_session_utc(t_oct28_early) == SessionId.ASIA

    # Vectorized matches scalar
    vec = classify_session_utc_vectorized(np.array([int(t_oct28.timestamp()), int(t_oct28_early.timestamp())]))
    assert vec[0] == int(SessionId.LDN_NY_OVERLAP)
    assert vec[1] == int(SessionId.ASIA)
