"""Deterministic UTC & Daylight Saving Time (DST) Engine for XAUUSD.

Handles:
1. Converting Valetax broker server timestamps (EET/EEST aligned to NY 17:00 = 00:00 server)
   into exact UTC epoch seconds without OS timezone ambiguity.
2. Classifying UTC timestamps into institutional XAUUSD sessions while accounting for
   independent US (EDT/EST) and EU/London (BST/GMT) DST transition schedules, including
   the March and October/November DST mismatch weeks.
"""

from __future__ import annotations

import datetime as dt
from enum import IntEnum
from zoneinfo import ZoneInfo

import numpy as np
import pandas as pd


TZ_NY = ZoneInfo("America/New_York")
TZ_LONDON = ZoneInfo("Europe/London")
TZ_UTC = dt.timezone.utc


class SessionId(IntEnum):
    ROLLOVER_DEAD = 0
    ASIA = 1
    LONDON_OPEN = 2
    LDN_NY_OVERLAP = 3
    NY_LATE = 4
    FRIDAY_CUTOFF = 5
    WEEKEND = 6


SESSION_NAMES = {
    SessionId.ROLLOVER_DEAD: "ROLLOVER_DEAD",
    SessionId.ASIA: "ASIA",
    SessionId.LONDON_OPEN: "LONDON_OPEN",
    SessionId.LDN_NY_OVERLAP: "LDN_NY_OVERLAP",
    SessionId.NY_LATE: "NY_LATE",
    SessionId.FRIDAY_CUTOFF: "FRIDAY_CUTOFF",
    SessionId.WEEKEND: "WEEKEND",
}


def is_us_dst_at_utc(utc_dt: dt.datetime) -> bool:
    """Return True if America/New_York is in EDT (UTC-4) at the given UTC datetime."""
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=TZ_UTC)
    return bool(utc_dt.astimezone(TZ_NY).dst())


def is_uk_dst_at_utc(utc_dt: dt.datetime) -> bool:
    """Return True if Europe/London is in BST (UTC+1) at the given UTC datetime."""
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=TZ_UTC)
    return bool(utc_dt.astimezone(TZ_LONDON).dst())


def server_offset_seconds_from_naive_server_dt(naive_srv_dt: dt.datetime) -> int:
    """Return Valetax server UTC offset in seconds (7200 in US Winter, 10800 in US Summer).

    ValetaxIntl-Live2 aligns midnight server time (00:00) with New York 17:00 (rollover),
    meaning Server Time = NY Local Time + 7 hours = UTC+2 (EST) or UTC+3 (EDT).
    """
    # Treat server_dt - 7h as naive America/New_York wall clock, then get NY UTC offset.
    ny_wall = naive_srv_dt - dt.timedelta(hours=7)
    ny_aware = ny_wall.replace(tzinfo=TZ_NY, fold=0)
    ny_offset = ny_aware.utcoffset()
    ny_sec = int(ny_offset.total_seconds()) if ny_offset is not None else -18000
    return ny_sec + 7 * 3600


def server_epoch_to_utc_epoch_series(server_epochs: np.ndarray) -> np.ndarray:
    """Vectorized conversion of MT5 pseudo-epoch server timestamps to true UTC epoch seconds."""
    epochs = np.asarray(server_epochs, dtype=np.int64)
    srv_ts = pd.to_datetime(epochs, unit="s", utc=True)
    ny_wall_naive = (srv_ts - pd.Timedelta(hours=7)).tz_localize(None)
    ny_local = ny_wall_naive.tz_localize(TZ_NY, ambiguous="infer", nonexistent="shift_forward")
    utc_ts = ny_local.tz_convert(TZ_UTC).as_unit("s")
    return utc_ts.asi8.astype(np.int64)


def classify_session_utc(utc_dt: dt.datetime) -> SessionId:
    """Classify a single UTC datetime into XAUUSD institutional session."""
    if utc_dt.tzinfo is None:
        utc_dt = utc_dt.replace(tzinfo=TZ_UTC)
    else:
        utc_dt = utc_dt.astimezone(TZ_UTC)

    wd = utc_dt.weekday()  # Mon=0 .. Sun=6
    us_dst = is_us_dst_at_utc(utc_dt)

    # Rollover dead-zone around NY 17:00:
    # EST (winter): 21:45 - 22:30 UTC ; EDT (summer): 20:45 - 21:30 UTC
    roll_start_min = (20 * 60 + 45) if us_dst else (21 * 60 + 45)
    roll_end_min = (21 * 60 + 30) if us_dst else (22 * 60 + 30)
    utc_min = utc_dt.hour * 60 + utc_dt.minute

    if wd == 5:
        return SessionId.WEEKEND
    if wd == 6 and utc_min < roll_end_min:
        return SessionId.WEEKEND
    if wd == 4 and utc_min >= (18 * 60 + 30):
        return SessionId.FRIDAY_CUTOFF

    if roll_start_min <= utc_min < roll_end_min:
        return SessionId.ROLLOVER_DEAD

    # Local London & NY times handle March / Oct-Nov DST mismatch weeks automatically
    ldn = utc_dt.astimezone(TZ_LONDON)
    ny = utc_dt.astimezone(TZ_NY)
    ldn_min = ldn.hour * 60 + ldn.minute
    ny_min = ny.hour * 60 + ny.minute

    # London open window: 08:00 - 16:30 London local
    in_london = (8 * 60) <= ldn_min < (16 * 60 + 30)
    # NY institutional session: 08:00 - 17:00 NY local
    in_ny = (8 * 60) <= ny_min < (17 * 60)

    if in_london and in_ny:
        return SessionId.LDN_NY_OVERLAP
    if in_london:
        return SessionId.LONDON_OPEN
    if in_ny:
        return SessionId.NY_LATE

    # Asian session: between rollover end and London open
    if not in_london and not in_ny and (utc_min >= roll_end_min or utc_min < (8 * 60)):
        return SessionId.ASIA

    return SessionId.NY_LATE


def classify_session_utc_vectorized(utc_epochs: np.ndarray) -> np.ndarray:
    """Vectorized institutional session classifier for UTC epoch array."""
    s_idx = pd.to_datetime(np.asarray(utc_epochs, dtype=np.int64), unit="s", utc=True)
    ldn = s_idx.tz_convert(TZ_LONDON)
    ny = s_idx.tz_convert(TZ_NY)

    wd = s_idx.day_of_week.to_numpy()
    utc_min = (s_idx.hour * 60 + s_idx.minute).to_numpy()
    ldn_min = (ldn.hour * 60 + ldn.minute).to_numpy()
    ny_min = (ny.hour * 60 + ny.minute).to_numpy()

    # NY UTC offset in hours (-4 EDT, -5 EST)
    ny_utcoff_h = np.array([int(x.total_seconds() // 3600) for x in ny.map(lambda z: z.utcoffset())], dtype=np.int8)
    us_dst = ny_utcoff_h == -4

    roll_start = np.where(us_dst, 20 * 60 + 45, 21 * 60 + 45)
    roll_end = np.where(us_dst, 21 * 60 + 30, 22 * 60 + 30)

    in_london = (ldn_min >= 8 * 60) & (ldn_min < 16 * 60 + 30)
    in_ny = (ny_min >= 8 * 60) & (ny_min < 17 * 60)

    out = np.full(len(utc_epochs), int(SessionId.NY_LATE), dtype=np.int8)
    is_asia = (~in_london) & (~in_ny) & ((utc_min >= roll_end) | (utc_min < 8 * 60))
    out[is_asia] = int(SessionId.ASIA)
    out[in_ny] = int(SessionId.NY_LATE)
    out[in_london] = int(SessionId.LONDON_OPEN)
    out[in_london & in_ny] = int(SessionId.LDN_NY_OVERLAP)

    in_roll = (utc_min >= roll_start) & (utc_min < roll_end)
    out[in_roll] = int(SessionId.ROLLOVER_DEAD)

    is_fri_cut = (wd == 4) & (utc_min >= 18 * 60 + 30)
    out[is_fri_cut] = int(SessionId.FRIDAY_CUTOFF)

    is_wknd = (wd == 5) | ((wd == 6) & (utc_min < roll_end))
    out[is_wknd] = int(SessionId.WEEKEND)
    return out
