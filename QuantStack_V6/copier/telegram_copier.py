#!/usr/bin/env python3
"""
QUANT-STACK V6.1 Telegram Channel Signal Copier (Telethon Userbot)
Layer 1 (Calibrated 30-Day Parser) + Layer 3 (Numeric & Safety Guardrail), 0 ms, zero local LLM:
  1. INSTANT call ("GOLD BUY NOW") -> Immediate OPEN 1 Layer Market (temp SL 50p, TP1)
  2. Follow-up FULL message ("@3631 - 3628 SL 3624.00") within 5 min -> Auto MODIFY L1 SL/TP + Place 2 Pending Limits inside zone edges (L2 & L3)
  3. Standalone FULL signal with zone -> Direct OPEN 1 Layer Market + 2 Pending Limits inside zone edges (3-Layer total)
  4. Pending LIMIT signal -> 2 Pending Limits inside zone edges (4h expiry)
  5. Listens to both NewMessage and MessageEdited (within 5-min window + text-change dedup)
"""

import asyncio
import hashlib
import json
import os
import re
import sys
import time
import urllib.request
from pathlib import Path
from telethon import TelegramClient, events

from telegram_signal_parser import parse_group2_message, parse_message

ENV_PATH = Path("/root/vps-hub/.env")
STATE_PATH = Path("/root/vps-hub/data/telegram-bot-state.json")
MT5_FILES_DIR = Path(os.environ.get("MT5_FILES_DIR", "/opt/mt5/mt5/MQL5/Files"))
TELEMETRY_PATH = MT5_FILES_DIR / "MP_SFN_LiveTelemetry.json"
MARKET_STATE_PATH = MT5_FILES_DIR / "qs6_market_state.json"
SESSION_PATH = Path("/opt/quant_stack_v6/data/tg_userbot")
COPIER_STATE_PATH = Path(os.environ.get("COPIER_STATE_PATH", str(SESSION_PATH.parent / "copier_state.json")))

INSTANT_FOLLOWUP_WINDOW_SEC = 300  # 5 minutes window to match follow-up SL/TP to instant entry
EDIT_WINDOW_SEC = 300              # Ignore edits on messages older than 5 minutes
REENTRY_WINDOW_SEC = 7200          # 2 hours window to match "Balik Zone / Mari Reentry" to last full signal
SECONDARY_GRACE_SEC = float(os.environ.get("TG_SECONDARY_DELAY_SEC", "2.0"))
PRIMARY_CONFLICT_WINDOW_SEC = float(os.environ.get("TG_PRIMARY_CONFLICT_WINDOW_SEC", "180.0"))
SECONDARY_MAX_SL_PIPS = float(os.environ.get("TG_SECONDARY_MAX_SL_PIPS", "0.0"))
_CMD_SEQ = 0


def is_copier_paused() -> bool:
    try:
        if STATE_PATH.exists():
            st = json.loads(STATE_PATH.read_text(encoding="utf-8"))
            if bool(st.get("copierPaused", False)):
                return True
    except Exception:
        pass
    try:
        rt_path = MT5_FILES_DIR / "qs6_runtime_config.txt"
        if rt_path.exists():
            txt = rt_path.read_text(encoding="utf-8", errors="ignore")
            m_pause = re.search(r"^\s*pause_ea\s*=\s*(\d+)", txt, flags=re.MULTILINE)
            if m_pause and int(m_pause.group(1)) != 0:
                return True
            m_tg = re.search(r"^\s*tg_copier\s*=\s*(\d+)", txt, flags=re.MULTILINE)
            if m_tg and int(m_tg.group(1)) == 0:
                return True
    except Exception:
        pass
    return False


def get_mt5_activity_status(
    telemetry_path: Path = TELEMETRY_PATH,
    mt5_files_dir: Path = MT5_FILES_DIR,
    market_state_path: Path = MARKET_STATE_PATH,
) -> dict:
    """
    Inspect live MT5 telemetry, live bid/ask, & pending command queue.
    Returns counts/flags for EA internal positions, TG_SIGNAL_COPIER positions, and in-flight cmd files.
    """
    has_pending_cmd = False
    try:
        if mt5_files_dir.exists():
            has_pending_cmd = any(mt5_files_dir.glob("qs6_ext_cmd_*.txt"))
    except Exception:
        pass

    bid = 0.0
    ask = 0.0
    try:
        if market_state_path.exists():
            mkt = json.loads(market_state_path.read_text(encoding="utf-8", errors="replace"))
            bid = float(mkt.get("bid", 0.0) or 0.0)
            ask = float(mkt.get("ask", 0.0) or 0.0)
    except Exception:
        pass

    try:
        if not telemetry_path.exists():
            return {
                "telemetry_ok": False,
                "has_any_open_pos": False,
                "has_tg_open_pos": False,
                "has_unprotected_tg_pos": False,
                "has_ea_open_pos": False,
                "has_unprotected_ea_pos": False,
                "has_unprotected_any_pos": False,
                "active_directions": [],
                "has_pending_cmd": has_pending_cmd,
                "open_count": 0,
                "tg_open_positions": [],
                "ea_open_positions": [],
                "bid": bid,
                "ask": ask,
            }
        tel = json.loads(telemetry_path.read_text(encoding="utf-8", errors="replace"))
        positions = [p for p in tel.get("openPositions", []) if isinstance(p, dict)]
        # Also merge standalone Pure EA telemetry if present
        pure_tel_path = mt5_files_dir / "qs6_pure_live_telemetry.json"
        if pure_tel_path.exists() and pure_tel_path != telemetry_path:
            try:
                pure_tel = json.loads(pure_tel_path.read_text(encoding="utf-8", errors="replace"))
                seen_tkts = {str(p.get("ticket", "")) for p in positions}
                for p in pure_tel.get("openPositions", []):
                    if isinstance(p, dict) and str(p.get("ticket", "")) not in seen_tkts:
                        positions.append(p)
            except Exception:
                pass
        pending_orders = [o for o in tel.get("pendingOrders", []) if isinstance(o, dict)]
        tg_positions = [p for p in positions if p.get("playbook") == "TG_SIGNAL_COPIER"]
        ea_positions = [p for p in positions if p.get("playbook") != "TG_SIGNAL_COPIER"]
        has_tg = len(tg_positions) > 0
        has_tg_pending = len(pending_orders) > 0
        has_unprotected_tg = any(not bool(p.get("slProtected", False)) for p in tg_positions)
        has_ea = len(ea_positions) > 0
        has_unprotected_ea = any(not bool(p.get("slProtected", False)) for p in ea_positions)
        pending_dirs = sorted(
            {
                str(o.get("direction", "") or "").upper()
                for o in pending_orders
                if str(o.get("direction", "") or "").upper() in ("BUY", "SELL")
            }
        )
        active_dirs = sorted(
            {
                str(p.get("direction", "") or "").upper()
                for p in positions
                if str(p.get("direction", "") or "").upper() in ("BUY", "SELL")
            }
            | set(pending_dirs)
        )
        tg_summary = [
            {
                "direction": str(p.get("direction", "") or "").upper(),
                "openPrice": float(p.get("openPrice", 0.0) or 0.0),
                "slProtected": bool(p.get("slProtected", False)),
            }
            for p in tg_positions
        ]
        ea_summary = [
            {
                "direction": str(p.get("direction", "") or "").upper(),
                "openPrice": float(p.get("openPrice", 0.0) or 0.0),
                "slProtected": bool(p.get("slProtected", False)),
                "playbook": str(p.get("playbook", "") or ""),
            }
            for p in ea_positions
        ]
        return {
            "telemetry_ok": True,
            "has_any_open_pos": len(positions) > 0,
            "has_tg_open_pos": has_tg,
            "has_tg_pending_orders": has_tg_pending,
            "pending_directions": pending_dirs,
            "has_unprotected_tg_pos": has_unprotected_tg,
            "has_ea_open_pos": has_ea,
            "has_unprotected_ea_pos": has_unprotected_ea,
            "has_unprotected_any_pos": (has_unprotected_tg or has_unprotected_ea),
            "active_directions": active_dirs,
            "has_pending_cmd": has_pending_cmd,
            "open_count": len(positions),
            "tg_open_positions": tg_summary,
            "ea_open_positions": ea_summary,
            "bid": bid,
            "ask": ask,
        }
    except Exception:
        return {
            "telemetry_ok": False,
            "has_any_open_pos": False,
            "has_tg_open_pos": False,
            "has_unprotected_tg_pos": False,
            "has_ea_open_pos": False,
            "has_unprotected_ea_pos": False,
            "has_unprotected_any_pos": False,
            "active_directions": [],
            "has_pending_cmd": has_pending_cmd,
            "open_count": 0,
            "tg_open_positions": [],
            "ea_open_positions": [],
            "bid": bid,
            "ask": ask,
        }


def clamp_secondary_sl(
    sig: dict,
    route: str,
    activity: dict,
    max_sl_pips: float = SECONDARY_MAX_SL_PIPS,
) -> tuple[dict, dict | None]:
    """
    Cap Group 2 SL distance to at most `max_sl_pips` (default 60p = 6.00 on XAUUSD)
    relative to entry/reference price. Tighter SLs and profit-locking BE+ SLs are never modified.
    Returns (possibly_updated_sig, cap_info_or_None).
    """
    if max_sl_pips <= 0.0:
        return sig, None
    sl = float(sig.get("sl_price", 0.0) or 0.0)
    if sl <= 0.0:
        return sig, None

    direction = str(sig.get("direction", "") or "").upper()
    tg_pos = activity.get("tg_open_positions") or []

    # Resolve direction from active open TG position when route is EDIT_SL_ONLY (direction="ALL")
    if direction not in ("BUY", "SELL") and tg_pos:
        direction = str(tg_pos[0].get("direction", "") or "").upper()
    if direction not in ("BUY", "SELL"):
        return sig, None

    z_low = float(sig.get("zone_low", 0.0) or 0.0)
    z_high = float(sig.get("zone_high", 0.0) or 0.0)
    bid = float(activity.get("bid", 0.0) or 0.0)
    ask = float(activity.get("ask", 0.0) or 0.0)

    ref_px = 0.0
    if route in ("MODIFY", "FOLLOWUP_FULL", "EDIT_SL_ONLY"):
        matching = [p["openPrice"] for p in tg_pos if p.get("direction") == direction and p.get("openPrice", 0.0) > 0.0]
        if matching:
            ref_px = sum(matching) / len(matching)
        elif z_low > 0.0 and z_high > 0.0:
            ref_px = z_high if direction == "BUY" else z_low
        else:
            ref_px = ask if direction == "BUY" else bid
    elif route == "LIMIT":
        if z_low > 0.0 and z_high > 0.0:
            ref_px = z_high if direction == "BUY" else z_low
    else:
        # OPEN_FULL / REENTRY_FULL
        live_px = ask if direction == "BUY" else bid
        if live_px > 0.0:
            ref_px = live_px
        elif z_low > 0.0 and z_high > 0.0:
            ref_px = z_high if direction == "BUY" else z_low

    if ref_px <= 0.0:
        return sig, None

    max_dist = round(max_sl_pips * 0.10, 4)  # XAUUSD: 1 pip = 0.10
    if direction == "BUY":
        dist = ref_px - sl
        if dist > max_dist + 1e-6:
            new_sl = round(ref_px - max_dist, 2)
            out = dict(sig)
            out["sl_price"] = new_sl
            return out, {
                "orig_sl": sl,
                "new_sl": new_sl,
                "orig_pips": round(dist * 10.0, 1),
                "cap_pips": round(max_sl_pips, 1),
                "ref_px": round(ref_px, 2),
            }
    elif direction == "SELL":
        dist = sl - ref_px
        if dist > max_dist + 1e-6:
            new_sl = round(ref_px + max_dist, 2)
            out = dict(sig)
            out["sl_price"] = new_sl
            return out, {
                "orig_sl": sl,
                "new_sl": new_sl,
                "orig_pips": round(dist * 10.0, 1),
                "cap_pips": round(max_sl_pips, 1),
                "ref_px": round(ref_px, 2),
            }

    return sig, None


def has_open_tg_positions() -> bool:
    """Return True only when at least one open MT5 position belongs to TG_SIGNAL_COPIER."""
    return bool(get_mt5_activity_status().get("has_tg_open_pos", False))


def classify_channel(
    chat_id_str: str,
    title: str,
    primary_ids: set[str],
    primary_titles: list[str],
    secondary_ids: set[str],
    secondary_titles: list[str],
) -> str | None:
    """Return 'primary' (Group 1), 'secondary' (Group 2), or None if unmatched."""
    title_low = (title or "").lower()
    if (chat_id_str in primary_ids) or (bool(primary_titles) and any(f in title_low for f in primary_titles)):
        return "primary"
    if (chat_id_str in secondary_ids) or (bool(secondary_titles) and any(f in title_low for f in secondary_titles)):
        return "secondary"
    return None


def _extract_active_directions(activity: dict) -> set[str]:
    dirs = {
        str(d or "").upper()
        for d in (activity.get("active_directions") or [])
        if str(d or "").upper() in ("BUY", "SELL")
    }
    for d in activity.get("pending_directions") or []:
        du = str(d or "").upper()
        if du in ("BUY", "SELL"):
            dirs.add(du)
    if not dirs:
        for key in ("tg_open_positions", "ea_open_positions", "pending_orders"):
            for p in activity.get(key) or []:
                d = str(p.get("direction", "") or "").upper()
                if d in ("BUY", "SELL"):
                    dirs.add(d)
    return dirs


def evaluate_secondary_gate(
    now: float,
    activity: dict,
    last_primary_signal_utc: float,
    primary_last_instant: dict,
    active_tg_owner: str,
    conflict_window_sec: float = PRIMARY_CONFLICT_WINDOW_SEC,
    signal_dir: str = "",
) -> tuple[bool, str]:
    """
    Gate for Group 2 (Secondary) new entry signals (Priority 3: Group 1 > Pure EA > Group 2).
    - While any active position (Group 1 or Pure EA) is NOT BE+ protected -> BLOCKED.
    - Once all active positions ARE BE+ protected -> ALLOWED ONLY in the SAME direction
      (outside Group 1 conflict/instant window).
    """
    if not activity.get("telemetry_ok", False):
        return False, "SKIP_G2_TELEMETRY_UNAVAILABLE"
    if activity.get("has_pending_cmd", False):
        return False, "SKIP_G2_PENDING_CMD_IN_FLIGHT"
    if (
        bool(primary_last_instant.get("direction"))
        and (now - float(primary_last_instant.get("utc", 0.0))) <= INSTANT_FOLLOWUP_WINDOW_SEC
    ):
        return False, "SKIP_G2_PRIMARY_INSTANT_ACTIVE"
    if last_primary_signal_utc > 0.0 and (now - last_primary_signal_utc) <= conflict_window_sec:
        return False, "SKIP_G2_PRIMARY_CONFLICT_WINDOW"

    has_ea = bool(activity.get("has_ea_open_pos", False))
    has_unprot_ea = bool(activity.get("has_unprotected_ea_pos", has_ea))
    if has_ea and has_unprot_ea:
        return False, "SKIP_G2_EA_ACTIVE_ENTRY"

    has_tg = bool(activity.get("has_tg_open_pos", False))
    has_tg_pend = bool(activity.get("has_tg_pending_orders", False))
    has_unprot_tg = bool(activity.get("has_unprotected_tg_pos", has_tg))
    if has_tg and has_unprot_tg:
        return False, f"SKIP_G2_TG_ACTIVE_ENTRY(owner={active_tg_owner or 'unknown'})"

    if activity.get("has_any_open_pos", False) or has_ea or has_tg or has_tg_pend:
        sig_d = str(signal_dir or "").upper()
        active_dirs = _extract_active_directions(activity)
        if sig_d in ("BUY", "SELL") and active_dirs and sig_d not in active_dirs:
            return False, "SKIP_G2_OPPOSITE_DIR_ACTIVE"
        if has_tg_pend and not (has_ea or has_tg):
            return False, f"SKIP_G2_TG_PENDING_ACTIVE(owner={active_tg_owner or 'unknown'})"
        if sig_d in ("BUY", "SELL") and active_dirs == {sig_d}:
            return True, "OK_BE_SAME_DIR"
        if has_ea and not has_tg:
            return False, "SKIP_G2_EA_ACTIVE_ENTRY"
        return False, f"SKIP_G2_ACTIVE_ENTRY(owner={active_tg_owner or 'unknown'})"

    return True, "OK"


def _key_to_str(key: tuple[str, int]) -> str:
    return f"{key[0]}:{key[1]}"


def _str_to_key(raw: str) -> tuple[str, int] | None:
    if ":" not in raw:
        return None
    chat_s, msg_s = raw.rsplit(":", 1)
    try:
        return (chat_s, int(msg_s))
    except ValueError:
        return None


def load_copier_state(path: Path = COPIER_STATE_PATH) -> dict:
    state = {
        "primary": {
            "last_instant": {"direction": "", "utc": 0.0},
            "last_dispatched_key": None,
            "last_full_signal": {},
        },
        "secondary": {
            "last_instant": {"direction": "", "utc": 0.0},
            "last_dispatched_key": None,
            "last_full_signal": {},
        },
        "seen_hashes": {},
        "dispatched_msgs": {},
        "active_tg_owner": "",
        "active_tg_owner_utc": 0.0,
        "last_primary_signal_utc": 0.0,
    }
    try:
        if not path.exists():
            return state
        data = json.loads(path.read_text(encoding="utf-8"))
        # Primary state (backward-compatible with legacy flat keys)
        li = data.get("last_instant") or {}
        if isinstance(li, dict):
            state["primary"]["last_instant"]["direction"] = str(li.get("direction", "") or "")
            state["primary"]["last_instant"]["utc"] = float(li.get("utc", 0.0) or 0.0)
        ldk = data.get("last_dispatched_key")
        if isinstance(ldk, str):
            state["primary"]["last_dispatched_key"] = _str_to_key(ldk)
        lfs = data.get("last_full_signal")
        if isinstance(lfs, dict):
            state["primary"]["last_full_signal"] = lfs

        # Secondary (Group 2) state
        s_li = data.get("secondary_last_instant") or {}
        if isinstance(s_li, dict):
            state["secondary"]["last_instant"]["direction"] = str(s_li.get("direction", "") or "")
            state["secondary"]["last_instant"]["utc"] = float(s_li.get("utc", 0.0) or 0.0)
        s_ldk = data.get("secondary_last_dispatched_key")
        if isinstance(s_ldk, str):
            state["secondary"]["last_dispatched_key"] = _str_to_key(s_ldk)
        s_lfs = data.get("secondary_last_full_signal")
        if isinstance(s_lfs, dict):
            state["secondary"]["last_full_signal"] = s_lfs

        state["active_tg_owner"] = str(data.get("active_tg_owner", "") or "")
        state["active_tg_owner_utc"] = float(data.get("active_tg_owner_utc", 0.0) or 0.0)
        state["last_primary_signal_utc"] = float(data.get("last_primary_signal_utc", 0.0) or 0.0)

        for k_str, h in (data.get("seen_hashes") or {}).items():
            k = _str_to_key(k_str)
            if k is not None and isinstance(h, str):
                state["seen_hashes"][k] = h
        for k_str, v in (data.get("dispatched_msgs") or {}).items():
            k = _str_to_key(k_str)
            if k is not None and isinstance(v, dict):
                state["dispatched_msgs"][k] = v
    except Exception as exc:
        print(f"[TG_COPIER] Failed to load state ({path}): {exc}", flush=True)
    return state


def save_copier_state(
    state: dict,
    path: Path = COPIER_STATE_PATH,
) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        pri = state["primary"]
        sec = state["secondary"]
        seen_hashes = state["seen_hashes"]
        dispatched_msgs = state["dispatched_msgs"]
        payload = {
            "updated_utc": int(time.time()),
            "last_instant": pri["last_instant"],
            "last_dispatched_key": _key_to_str(pri["last_dispatched_key"]) if pri["last_dispatched_key"] else None,
            "last_full_signal": pri["last_full_signal"] or {},
            "secondary_last_instant": sec["last_instant"],
            "secondary_last_dispatched_key": _key_to_str(sec["last_dispatched_key"]) if sec["last_dispatched_key"] else None,
            "secondary_last_full_signal": sec["last_full_signal"] or {},
            "active_tg_owner": state.get("active_tg_owner", ""),
            "active_tg_owner_utc": float(state.get("active_tg_owner_utc", 0.0) or 0.0),
            "last_primary_signal_utc": float(state.get("last_primary_signal_utc", 0.0) or 0.0),
            "seen_hashes": {_key_to_str(k): v for k, v in list(seen_hashes.items())[-500:]},
            "dispatched_msgs": {_key_to_str(k): v for k, v in list(dispatched_msgs.items())[-500:]},
        }
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload, separators=(",", ":")), encoding="utf-8")
        os.replace(tmp, path)
    except Exception as exc:
        print(f"[TG_COPIER] Failed to save state ({path}): {exc}", flush=True)


def load_env(path: Path):
    if not path.exists():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip().strip('"').strip("'")
        if k and not os.environ.get(k):
            os.environ[k] = v


def notify_bot_subscribers(html_text: str):
    token = os.environ.get("TELEGRAM_BOT_TOKEN", "")
    if not token or not STATE_PATH.exists():
        return
    admin_raw = os.environ.get("TG_ADMIN_CHAT_IDS", "").strip()
    admin_ids = {s.strip() for s in admin_raw.split(",") if s.strip()} if admin_raw else set()
    try:
        st = json.loads(STATE_PATH.read_text(encoding="utf-8"))
        chats = [
            c for c in st.get("chatIds", [])
            if c not in st.get("mutedChatIds", [])
            and (not admin_ids or str(c) in admin_ids)
        ]
    except Exception:
        return
    for cid in chats:
        try:
            payload = json.dumps({
                "chat_id": cid,
                "text": html_text,
                "parse_mode": "HTML",
                "disable_web_page_preview": True,
            }).encode("utf-8")
            req = urllib.request.Request(
                f"https://api.telegram.org/bot{token}/sendMessage",
                data=payload,
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            urllib.request.urlopen(req, timeout=8).read()
        except Exception as exc:
            print(f"[TG_COPIER] notify error ({cid}): {exc}", flush=True)


def compute_zone_limit_prices(direction: str, zone_low: float, zone_high: float) -> tuple[float, float, float]:
    """Place 3 limit orders: near both zone edges (nudged 10% inside, max 0.30) plus exact midpoint."""
    width = max(0.0, zone_high - zone_low)
    offset = round(min(0.30, width * 0.10), 2) if width >= 0.05 else 0.0
    mid = round(0.5 * (zone_low + zone_high), 2)
    if direction == "BUY":
        return round(zone_high - offset, 2), mid, round(zone_low + offset, 2)
    return round(zone_low + offset, 2), mid, round(zone_high - offset, 2)


def write_ea_signal_command(action: str, sig: dict, source_name: str, msg_id: int, raw_text: str, sig_mode: str = "FULL"):
    global _CMD_SEQ
    _CMD_SEQ = (_CMD_SEQ + 1) % 10000
    ts_ms = int(time.time() * 1000)
    sig_id = f"TG_{action}_{msg_id}_{ts_ms}_{_CMD_SEQ:04d}"
    safe_source = source_name.replace("\n", " ").replace("=", ":").strip()[:48]
    safe_raw = " ".join(raw_text.splitlines()).replace("=", ":")[:180]
    body = "\n".join([
        f"id={sig_id}",
        f"action={action}",
        f"sig_mode={sig_mode}",
        f"utc={int(time.time())}",
        f"source={safe_source}",
        f"symbol={sig['symbol']}",
        f"direction={sig['direction']}",
        f"zone_low={sig['zone_low']:.2f}",
        f"zone_high={sig['zone_high']:.2f}",
        f"sl_price={sig['sl_price']:.2f}",
        f"tp1_pips={sig['tp1_pips']:.1f}",
        f"tp2_pips={sig['tp2_pips']:.1f}",
        f"tp1_price={float(sig.get('tp1_price', 0.0) or 0.0):.2f}",
        f"tp2_price={float(sig.get('tp2_price', 0.0) or 0.0):.2f}",
        f"raw_text={safe_raw}",
    ]) + "\n"

    fname = f"qs6_ext_cmd_{ts_ms}_{_CMD_SEQ:04d}.txt"
    tmp = MT5_FILES_DIR / f"{fname}.tmp"
    dst = MT5_FILES_DIR / fname
    tmp.write_text(body, encoding="utf-8")
    os.replace(tmp, dst)
    print(f"[TG_COPIER] Dispatched {action} {sig_id} -> {dst}", flush=True)


def _text_hash(text: str) -> str:
    norm = " ".join(text.split()).strip().lower()
    return hashlib.sha1(norm.encode("utf-8")).hexdigest()[:16]


def resolve_signal_dispatch(
    parsed: dict,
    now: float,
    key: tuple[str, int],
    is_edit: bool,
    last_instant: dict,
    dispatched_msgs: dict,
    has_open_pos: bool,
    last_dispatched_key: tuple[str, int] | None = None,
    last_full_signal: dict | None = None,
) -> tuple[str | None, str | None, dict | None, str]:
    """
    Decide what EA command to dispatch for a parsed signal message.
    Prevents edited messages that already dispatched a signal from opening duplicate entries/limits.
    Returns (action, sig_mode, payload_sig, route).
    """
    mode = parsed["mode"]
    recent_instant_active = (
        bool(last_instant["direction"])
        and (now - last_instant["utc"]) <= INSTANT_FOLLOWUP_WINDOW_SEC
    )

    if is_edit and key in dispatched_msgs:
        prev = dispatched_msgs[key]
        allow_instant_upgrade = (
            prev.get("action") == "OPEN"
            and prev.get("sig_mode") == "INSTANT"
            and mode in ("FULL", "MODIFY")
            and recent_instant_active
            and (mode == "MODIFY" or last_instant["direction"] == parsed["direction"])
        )
        if not allow_instant_upgrade:
            if last_dispatched_key is not None and key != last_dispatched_key:
                return None, None, None, "SKIP_STALE_EDIT_NOT_LATEST"
            new_sl = float(parsed.get("sl_price", 0.0))
            prev_sl = float(prev.get("sl_price", 0.0))
            if new_sl > 0.0 and abs(new_sl - prev_sl) >= 0.05 and has_open_pos:
                prev["sl_price"] = new_sl
                sl_sig = {
                    "symbol": parsed["symbol"],
                    "direction": "ALL",
                    "zone_low": 0.0,
                    "zone_high": 0.0,
                    "sl_price": new_sl,
                    "tp1_pips": 0.0,
                    "tp2_pips": 0.0,
                }
                return "MODIFY", "MODIFY", sl_sig, "EDIT_SL_ONLY"
            return None, None, None, f"SKIP_DUPLICATE_EDIT(prev={prev.get('action')}/{prev.get('sig_mode')})"

    def _record(act: str, smode: str, direction: str, sl_price: float):
        dispatched_msgs[key] = {
            "action": act,
            "sig_mode": smode,
            "direction": direction,
            "sl_price": float(sl_price),
        }
        if len(dispatched_msgs) > 500:
            for old_k in list(dispatched_msgs.keys())[:100]:
                dispatched_msgs.pop(old_k, None)

    def _save_last_full(sig_dict: dict):
        if last_full_signal is None:
            return
        if sig_dict.get("direction") in ("BUY", "SELL") and float(sig_dict.get("sl_price", 0.0)) > 0.0:
            last_full_signal.clear()
            last_full_signal.update({
                "symbol": sig_dict["symbol"],
                "direction": sig_dict["direction"],
                "zone_low": float(sig_dict.get("zone_low", 0.0)),
                "zone_high": float(sig_dict.get("zone_high", 0.0)),
                "sl_price": float(sig_dict.get("sl_price", 0.0)),
                "tp1_pips": float(sig_dict.get("tp1_pips", 60.0)),
                "tp2_pips": float(sig_dict.get("tp2_pips", 100.0)),
                "tp1_price": float(sig_dict.get("tp1_price", 0.0) or 0.0),
                "tp2_price": float(sig_dict.get("tp2_price", 0.0) or 0.0),
                "utc": now,
            })

    if mode == "REENTRY":
        if not last_full_signal or not last_full_signal.get("direction") or float(last_full_signal.get("sl_price", 0.0)) <= 0.0:
            return None, None, None, "SKIP_REENTRY_NO_PREV_SIGNAL"
        if (now - float(last_full_signal.get("utc", 0.0))) > REENTRY_WINDOW_SEC:
            return None, None, None, "SKIP_REENTRY_EXPIRED"
        req_dir = parsed.get("direction", "")
        prev_dir = str(last_full_signal["direction"])
        if req_dir and req_dir != prev_dir:
            return None, None, None, "SKIP_REENTRY_DIR_MISMATCH"
        re_sig = {
            "symbol": last_full_signal.get("symbol", "XAUUSD.r"),
            "direction": prev_dir,
            "zone_low": float(parsed["zone_low"]) if float(parsed.get("zone_low", 0.0)) > 0.0 else float(last_full_signal.get("zone_low", 0.0)),
            "zone_high": float(parsed["zone_high"]) if float(parsed.get("zone_high", 0.0)) > 0.0 else float(last_full_signal.get("zone_high", 0.0)),
            "sl_price": float(parsed["sl_price"]) if float(parsed.get("sl_price", 0.0)) > 0.0 else float(last_full_signal["sl_price"]),
            "tp1_pips": float(last_full_signal.get("tp1_pips", 60.0)),
            "tp2_pips": float(last_full_signal.get("tp2_pips", 100.0)),
            "tp1_price": float(last_full_signal.get("tp1_price", 0.0) or 0.0),
            "tp2_price": float(last_full_signal.get("tp2_price", 0.0) or 0.0),
        }
        _record("OPEN", "FULL", re_sig["direction"], re_sig["sl_price"])
        return "OPEN", "FULL", re_sig, "REENTRY_FULL"

    if mode == "LIMIT":
        _record("LIMIT", "LIMIT", parsed["direction"], parsed.get("sl_price", 0.0))
        _save_last_full(parsed)
        return "LIMIT", "LIMIT", parsed, "LIMIT"

    if mode == "INSTANT":
        last_instant["direction"] = parsed["direction"]
        last_instant["utc"] = now
        _record("OPEN", "INSTANT", parsed["direction"], 0.0)
        return "OPEN", "INSTANT", parsed, "INSTANT"

    if mode == "MODIFY":
        if not recent_instant_active:
            return None, None, None, "SKIP_STALE_MODIFY"
        out = dict(parsed)
        out["direction"] = last_instant["direction"]
        last_instant["direction"] = ""
        last_instant["utc"] = 0.0
        _record("MODIFY", "MODIFY", out["direction"], out.get("sl_price", 0.0))
        _save_last_full(out)
        return "MODIFY", "MODIFY", out, "MODIFY"

    # mode == "FULL"
    if recent_instant_active and last_instant["direction"] == parsed["direction"]:
        last_instant["direction"] = ""
        last_instant["utc"] = 0.0
        _record("MODIFY", "FULL", parsed["direction"], parsed.get("sl_price", 0.0))
        _save_last_full(parsed)
        return "MODIFY", "FULL", parsed, "FOLLOWUP_FULL"

    _record("OPEN", "FULL", parsed["direction"], parsed.get("sl_price", 0.0))
    _save_last_full(parsed)
    return "OPEN", "FULL", parsed, "OPEN_FULL"


def _parse_channel_filters(raw: str) -> tuple[set[str], list[str]]:
    items = [f.strip() for f in (raw or "").split(",") if f.strip()]
    numeric_ids = {f for f in items if f.lstrip("-").isdigit()}
    title_filters = [f.lower() for f in items if not f.lstrip("-").isdigit()]
    return numeric_ids, title_filters


def format_signal_notification(route: str, payload_sig: dict, title: str, role: str) -> str:
    badge = " [G2 CADANGAN]" if role == "secondary" else ""
    src_label = f"{title}{badge}"
    if route == "EDIT_SL_ONLY":
        return (
            f"🔧 <b>UPDATE SL (EDIT)</b> · {src_label}\n"
            f"🛑 SL <b>{payload_sig['sl_price']:.2f}</b> (posisi aktif saja, tanpa entry baru)"
        )
    tp1_px = float(payload_sig.get("tp1_price", 0.0) or 0.0)
    tp2_px = float(payload_sig.get("tp2_price", 0.0) or 0.0)
    if tp1_px > 0.0 and tp2_px > 0.0 and abs(tp2_px - tp1_px) >= 0.05:
        tp_group_label = f"🎯 TP <b>{tp1_px:.2f}</b> / <b>{tp2_px:.2f}</b>"
    elif tp2_px > 0.0:
        tp_group_label = f"🎯 TP <b>{tp2_px:.2f}</b>"
    elif tp1_px > 0.0:
        tp_group_label = f"🎯 TP <b>{tp1_px:.2f}</b>"
    else:
        tp_group_label = f"🎯 TP {payload_sig['tp1_pips']:.0f}p / {payload_sig['tp2_pips']:.0f}p"

    def _format_zone_levels(px_list: list[float], prefix_start: int) -> str:
        pts: list[float] = []
        for px in px_list:
            if px > 0.0 and all(abs(px - prev) >= 0.02 for prev in pts):
                pts.append(px)
        return " | ".join(f"L{prefix_start + idx} @<b>{px:.2f}</b>" for idx, px in enumerate(pts))

    if route == "LIMIT":
        l1_px, lmid_px, l2_px = compute_zone_limit_prices(
            payload_sig["direction"], payload_sig["zone_low"], payload_sig["zone_high"]
        )
        levels_txt = _format_zone_levels([l1_px, lmid_px, l2_px], 1)
        limit_cnt = levels_txt.count("@<b>")
        return (
            f"📌 <b>{payload_sig['direction']} LIMIT ({limit_cnt} Limit Zona)</b> · {src_label}\n"
            f"📍 {levels_txt} (GTC)\n"
            f"🛑 SL <b>{payload_sig['sl_price']:.2f}</b> | {tp_group_label}"
        )
    if route == "INSTANT":
        return (
            f"⚡ <b>{payload_sig['direction']} NOW (1 Market)</b> · {src_label}\n"
            f"🛡️ SL sementara 50p | 🎯 TP ikut grup\n"
            f"⏳ Menunggu zona &amp; SL/TP resmi..."
        )
    if route == "MODIFY":
        return (
            f"🔧 <b>UPDATE SL/TP ({payload_sig['direction']})</b> · {src_label}\n"
            f"🛑 SL <b>{payload_sig['sl_price']:.2f}</b> | {tp_group_label}"
        )
    has_zone = payload_sig["zone_low"] > 0.0 and payload_sig["zone_high"] > 0.0
    if route == "FOLLOWUP_FULL":
        if has_zone:
            z1, zmid, z2 = compute_zone_limit_prices(
                payload_sig["direction"], payload_sig["zone_low"], payload_sig["zone_high"]
            )
            levels_txt = _format_zone_levels([z1, zmid, z2], 2)
            limit_cnt = levels_txt.count("@<b>")
            return (
                f"🔧 <b>UPDATE L1 + {limit_cnt} LIMIT ({payload_sig['direction']})</b> · {src_label}\n"
                f"📍 {levels_txt} (GTC)\n"
                f"🛑 SL <b>{payload_sig['sl_price']:.2f}</b> | {tp_group_label}"
            )
        return (
            f"🔧 <b>UPDATE SL/TP L1 ({payload_sig['direction']})</b> · {src_label}\n"
            f"🛑 SL <b>{payload_sig['sl_price']:.2f}</b> | {tp_group_label}"
        )
    is_reentry = route == "REENTRY_FULL"
    icon = "🔁" if is_reentry else ("🟢" if payload_sig["direction"] == "BUY" else "🔴")
    hdr = f"REENTRY {payload_sig['direction']}" if is_reentry else f"SINYAL {payload_sig['direction']}"
    if has_zone:
        z1, zmid, z2 = compute_zone_limit_prices(
            payload_sig["direction"], payload_sig["zone_low"], payload_sig["zone_high"]
        )
        levels_txt = _format_zone_levels([z1, zmid, z2], 2)
        limit_cnt = levels_txt.count("@<b>")
        return (
            f"{icon} <b>{hdr} (1 MKT + {limit_cnt} LIMIT)</b> · {src_label}\n"
            f"📍 {levels_txt} (GTC)\n"
            f"🛑 SL <b>{payload_sig['sl_price']:.2f}</b> | {tp_group_label}"
        )
    return (
        f"{icon} <b>{hdr} (1 MKT)</b> · {src_label}\n"
        f"🛑 SL <b>{payload_sig['sl_price']:.2f}</b> | {tp_group_label}"
    )


class MultiGroupCoordinator:
    """
    Combines Group 1 (Primary, parse_message) and Group 2 (Secondary, parse_group2_message):
      - Group 1 always has priority (both same-direction and opposite-direction simultaneous signals).
      - Group 2 only executes new entries when BOTH Group 1 and EA internal have no active entry/signal,
        after a short grace delay so simultaneous Group 1 signals can preempt it cleanly.
      - Per-group state isolation ensures follow-up MODIFY / SET_BE / CLOSE_ALL never cross-contaminate.
    """

    def __init__(
        self,
        state: dict,
        *,
        secondary_grace_sec: float = SECONDARY_GRACE_SEC,
        conflict_window_sec: float = PRIMARY_CONFLICT_WINDOW_SEC,
        secondary_max_sl_pips: float = SECONDARY_MAX_SL_PIPS,
        activity_fn=None,
        paused_fn=None,
        dispatch_fn=None,
        notify_fn=None,
        save_fn=None,
        now_fn=None,
    ):
        self.state = state
        self.secondary_grace_sec = float(secondary_grace_sec)
        self.conflict_window_sec = float(conflict_window_sec)
        self.secondary_max_sl_pips = float(secondary_max_sl_pips)
        self._activity_fn = activity_fn or get_mt5_activity_status
        self._paused_fn = paused_fn or is_copier_paused
        self._dispatch_fn = dispatch_fn or write_ea_signal_command
        self._notify_fn = notify_fn or notify_bot_subscribers
        self._save_fn = save_fn or (lambda st: save_copier_state(st))
        self._now_fn = now_fn or time.time
        self.pending_secondary: dict | None = None

    def cancel_pending_secondary(self, reason: str = "PREEMPTED") -> bool:
        pending = self.pending_secondary
        if not pending:
            return False
        self.pending_secondary = None
        task = pending.get("task")
        if task and not task.done():
            task.cancel()
        print(
            f"[TG_COPIER] [G2->CANCELLED] reason={reason} msg_id={pending.get('msg_id')} "
            f"dir={pending.get('parsed', {}).get('direction', '')} from [{pending.get('title', '')}]",
            flush=True,
        )
        return True

    def _commit_signal_dispatch(
        self,
        role: str,
        parsed: dict,
        key: tuple[str, int],
        is_edit: bool,
        title: str,
        msg_id: int,
        raw_text: str,
        now: float,
        activity: dict,
    ) -> str:
        gstate = self.state[role]
        has_tg_open = bool(activity.get("has_tg_open_pos", False))
        action, sig_mode, payload_sig, route = resolve_signal_dispatch(
            parsed=parsed,
            now=now,
            key=key,
            is_edit=is_edit,
            last_instant=gstate["last_instant"],
            dispatched_msgs=self.state["dispatched_msgs"],
            has_open_pos=has_tg_open,
            last_dispatched_key=gstate["last_dispatched_key"],
            last_full_signal=gstate["last_full_signal"],
        )
        if not action or payload_sig is None or sig_mode is None:
            self._save_fn(self.state)
            print(f"[TG_COPIER] [{role.upper()}] Ignored msg_id={msg_id} route={route} from [{title}]", flush=True)
            return route

        sl_cap_info = None
        if role == "secondary":
            payload_sig, sl_cap_info = clamp_secondary_sl(
                payload_sig, route, activity, max_sl_pips=self.secondary_max_sl_pips
            )

        if sl_cap_info:
            # Keep persisted SL in sync with clamped SL
            if key in self.state["dispatched_msgs"]:
                self.state["dispatched_msgs"][key]["sl_price"] = payload_sig["sl_price"]
            if gstate["last_full_signal"] and float(gstate["last_full_signal"].get("sl_price", 0.0)) == sl_cap_info["orig_sl"]:
                gstate["last_full_signal"]["sl_price"] = payload_sig["sl_price"]
            print(
                f"[TG_COPIER] [G2-SL-CAP] Clamped SL {sl_cap_info['orig_sl']:.2f} ({sl_cap_info['orig_pips']:.1f}p) "
                f"-> {sl_cap_info['new_sl']:.2f} (max {sl_cap_info['cap_pips']:.0f}p) ref={sl_cap_info['ref_px']:.2f}",
                flush=True,
            )

        if route != "EDIT_SL_ONLY":
            gstate["last_dispatched_key"] = key

        if role == "primary":
            if route in ("INSTANT", "OPEN_FULL", "LIMIT", "REENTRY_FULL", "FOLLOWUP_FULL"):
                self.cancel_pending_secondary(reason=f"PREEMPTED_BY_PRIMARY({route}/{payload_sig.get('direction', '')})")
                self.state["last_primary_signal_utc"] = now
                self.state["active_tg_owner"] = "primary"
                self.state["active_tg_owner_utc"] = now
        else:
            if route in ("INSTANT", "OPEN_FULL", "LIMIT", "REENTRY_FULL", "FOLLOWUP_FULL"):
                self.state["active_tg_owner"] = "secondary"
                self.state["active_tg_owner_utc"] = now

        ea_source = f"[G2] {title}" if role == "secondary" else title
        self._dispatch_fn(action, payload_sig, ea_source, msg_id, raw_text, sig_mode=sig_mode)
        self._save_fn(self.state)
        notif_msg = format_signal_notification(route, payload_sig, title, role)
        if sl_cap_info:
            notif_msg += (
                f"\n✂️ SL Cap G2: {sl_cap_info['orig_sl']:.2f} ({sl_cap_info['orig_pips']:.0f}p) "
                f"→ <b>{sl_cap_info['new_sl']:.2f}</b> (maks {sl_cap_info['cap_pips']:.0f}p)"
            )
        self._notify_fn(notif_msg)
        return route

    async def _run_delayed_secondary(self, pending: dict) -> str:
        try:
            if self.secondary_grace_sec > 0:
                await asyncio.sleep(self.secondary_grace_sec)
        except asyncio.CancelledError:
            return "CANCELLED_BY_PRIMARY"

        if self.pending_secondary is not pending:
            return "REPLACED"
        self.pending_secondary = None

        if self._paused_fn():
            print(f"[TG_COPIER] [G2-SKIP] Paused before delayed dispatch msg_id={pending['msg_id']}", flush=True)
            return "SKIP_PAUSED"

        now = self._now_fn()
        activity = self._activity_fn()
        if (
            activity.get("telemetry_ok", False)
            and not bool(activity.get("has_tg_open_pos", False))
            and not bool(activity.get("has_tg_pending_orders", False))
            and not bool(activity.get("has_pending_cmd", False))
            and self.state.get("active_tg_owner")
            and (now - float(self.state.get("active_tg_owner_utc", 0.0) or 0.0)) >= 5.0
        ):
            self.state["active_tg_owner"] = ""
            self.state["active_tg_owner_utc"] = 0.0
        allowed, reason = evaluate_secondary_gate(
            now=now,
            activity=activity,
            last_primary_signal_utc=float(self.state.get("last_primary_signal_utc", 0.0)),
            primary_last_instant=self.state["primary"]["last_instant"],
            active_tg_owner=str(self.state.get("active_tg_owner", "")),
            conflict_window_sec=self.conflict_window_sec,
            signal_dir=str(pending.get("parsed", {}).get("direction", "") or ""),
        )
        if not allowed:
            self._save_fn(self.state)
            print(
                f"[TG_COPIER] [G2-SKIP] {reason} (after grace) msg_id={pending['msg_id']} from [{pending['title']}]",
                flush=True,
            )
            return reason

        return self._commit_signal_dispatch(
            role="secondary",
            parsed=pending["parsed"],
            key=pending["key"],
            is_edit=pending["is_edit"],
            title=pending["title"],
            msg_id=pending["msg_id"],
            raw_text=pending["raw_text"],
            now=now,
            activity=activity,
        )

    async def handle_message(
        self,
        role: str,
        chat_id_str: str,
        title: str,
        msg_id: int,
        text: str,
        *,
        is_edit: bool = False,
        msg_age_sec: float | None = None,
    ) -> str:
        clean_text = (text or "").strip()
        if not clean_text:
            return "EMPTY"

        now = self._now_fn()
        key = (chat_id_str, msg_id)
        h = _text_hash(clean_text)
        seen_hashes = self.state["seen_hashes"]

        if seen_hashes.get(key) == h:
            return "DUP_HASH"
        if is_edit and msg_age_sec is not None and msg_age_sec > EDIT_WINDOW_SEC:
            return "STALE_EDIT"

        if is_edit:
            print(f"[TG_COPIER] [{role.upper()}] Processing fresh edit msg_id={msg_id} from [{title}]", flush=True)

        seen_hashes[key] = h
        if len(seen_hashes) > 500:
            for old_k in list(seen_hashes.keys())[:100]:
                seen_hashes.pop(old_k, None)

        if self._paused_fn():
            print(f"[TG_COPIER] Paused — ignoring message from [{title}]", flush=True)
            return "PAUSED"

        # Separate dedicated parser function per group
        res = parse_group2_message(clean_text) if role == "secondary" else parse_message(clean_text)
        kind = res["kind"]
        guard_warn = res.get("guardrail_warn")

        if guard_warn:
            print(
                f"[TG_COPIER] [{role.upper()}] [L3-GUARD] msg_id={msg_id} warn={guard_warn} text={clean_text[:90]!r}",
                flush=True,
            )

        if kind == "NONE":
            return "NONE"

        activity = self._activity_fn()
        has_tg_open = bool(activity.get("has_tg_open_pos", False))
        has_tg_pending = bool(activity.get("has_tg_pending_orders", False))
        if (
            activity.get("telemetry_ok", False)
            and not has_tg_open
            and not has_tg_pending
            and not bool(activity.get("has_pending_cmd", False))
            and self.state.get("active_tg_owner")
            and (now - float(self.state.get("active_tg_owner_utc", 0.0) or 0.0)) >= 5.0
        ):
            self.state["active_tg_owner"] = ""
            self.state["active_tg_owner_utc"] = 0.0
        active_owner = str(self.state.get("active_tg_owner", "") or "")

        if kind == "MGMT":
            mgmt = res["mgmt"]
            mgmt_action = mgmt["action"]
            has_tg_pending = bool(activity.get("has_tg_pending_orders", False))
            if mgmt_action == "CANCEL_LIMIT":
                if not has_tg_pending:
                    self._save_fn(self.state)
                    return "SKIP_MGMT_NO_PENDING_LIMIT"
            elif not has_tg_open:
                self._save_fn(self.state)
                return "SKIP_MGMT_NO_TG_POS"
            if role == "secondary" and active_owner != "secondary":
                self._save_fn(self.state)
                print(
                    f"[TG_COPIER] [G2-SKIP] SKIP_G2_MGMT_NOT_OWNER (owner={active_owner or 'unknown'}) msg_id={msg_id}",
                    flush=True,
                )
                return "SKIP_G2_MGMT_NOT_OWNER"
            if role == "primary" and active_owner == "secondary":
                self._save_fn(self.state)
                print(f"[TG_COPIER] [G1-SKIP] SKIP_G1_MGMT_NOT_OWNER (owner=secondary) msg_id={msg_id}", flush=True)
                return "SKIP_G1_MGMT_NOT_OWNER"

            mgmt_sl = float(mgmt.get("sl_price", 0.0))
            dummy_sig = {
                "symbol": "XAUUSD.r",
                "direction": "ALL",
                "zone_low": 0.0,
                "zone_high": 0.0,
                "sl_price": mgmt_sl,
                "tp1_pips": 0.0,
                "tp2_pips": 0.0,
            }
            mgmt_mode = "MODIFY" if mgmt_action == "MODIFY" else "FULL"
            ea_source = f"[G2] {title}" if role == "secondary" else title
            self._dispatch_fn(mgmt_action, dummy_sig, ea_source, msg_id, clean_text, sig_mode=mgmt_mode)
            self._save_fn(self.state)
            if mgmt_action == "MODIFY":
                lbl = f"🔧 GESER SL → {mgmt_sl:.2f}"
            elif mgmt_action == "SET_BE":
                lbl = "🛡️ SET BE + TP MARKET L1"
            elif mgmt_action == "HOLD":
                lbl = "✊ HOLD POSISI (SL Pengaman +30p · Tunggu Cut Loss)"
            elif mgmt_action == "CANCEL_LIMIT":
                lbl = "🗑️ BATALKAN PENDING LIMIT"
            else:
                lbl = "🚨 CLOSE ALL"
            badge = " [G2 CADANGAN]" if role == "secondary" else ""
            self._notify_fn(f"<b>{lbl}</b> · {title}{badge}\n⚡ Dikirim ke EA MT5...")
            return f"MGMT_{mgmt_action}"

        parsed = res["signal"]

        # ---- GROUP 1 (PRIMARY): Preempts queued G2, but respects BE+ & Same-Direction Lock for active G2 / Pure EA ----
        if role == "primary":
            pri_mode = parsed["mode"]
            pri_dir = str(parsed.get("direction", "") or "").upper()
            has_unprotected_tg = bool(activity.get("has_unprotected_tg_pos", False))
            has_ea_open = bool(activity.get("has_ea_open_pos", False))
            has_unprotected_ea = bool(activity.get("has_unprotected_ea_pos", has_ea_open))
            if active_owner == "secondary" and has_tg_open:
                if pri_mode == "MODIFY" or (is_edit and key in self.state["dispatched_msgs"]):
                    self._save_fn(self.state)
                    print(
                        f"[TG_COPIER] [G1-SKIP] SKIP_G1_FOLLOWUP_NOT_OWNER (owner=secondary) msg_id={msg_id}",
                        flush=True,
                    )
                    return "SKIP_G1_FOLLOWUP_NOT_OWNER"
                if has_unprotected_tg:
                    self._save_fn(self.state)
                    print(
                        f"[TG_COPIER] [G1-SKIP] SKIP_G1_G2_UNPROTECTED_ACTIVE msg_id={msg_id} "
                        f"mode={pri_mode} dir={pri_dir} from [{title}]",
                        flush=True,
                    )
                    self._notify_fn(
                        f"⏸️ <b>SINYAL GRUP 1 DITAHAN ({pri_dir or pri_mode})</b> · {title}\n"
                        f"🛡️ Posisi aktif Grup 2 belum BE+ — tidak menumpuk, kontrol tetap di Grup 2."
                    )
                    return "SKIP_G1_G2_UNPROTECTED_ACTIVE"

            is_new_pri_entry = pri_mode != "MODIFY" and not (is_edit and key in self.state["dispatched_msgs"])
            if is_new_pri_entry:
                if has_ea_open and has_unprotected_ea:
                    self._save_fn(self.state)
                    print(
                        f"[TG_COPIER] [G1-SKIP] SKIP_G1_EA_UNPROTECTED_ACTIVE msg_id={msg_id} "
                        f"mode={pri_mode} dir={pri_dir} from [{title}]",
                        flush=True,
                    )
                    self._notify_fn(
                        f"⏸️ <b>SINYAL GRUP 1 DITAHAN ({pri_dir or pri_mode})</b> · {title}\n"
                        f"🛡️ Posisi aktif Pure EA belum BE+ — tidak menumpuk, tunggu SL+ dulu."
                    )
                    return "SKIP_G1_EA_UNPROTECTED_ACTIVE"

                if (
                    activity.get("has_any_open_pos", False)
                    or has_ea_open
                    or has_tg_open
                    or has_tg_pending
                ) and pri_dir in ("BUY", "SELL"):
                    active_dirs = _extract_active_directions(activity)
                    if active_dirs and pri_dir not in active_dirs:
                        act_dir_str = "/".join(sorted(active_dirs))
                        self._save_fn(self.state)
                        print(
                            f"[TG_COPIER] [G1-SKIP] SKIP_G1_OPPOSITE_DIR_ACTIVE msg_id={msg_id} "
                            f"dir={pri_dir} active={act_dir_str} from [{title}]",
                            flush=True,
                        )
                        self._notify_fn(
                            f"⏸️ <b>SINYAL GRUP 1 DITAHAN ({pri_dir})</b> · {title}\n"
                            f"🚫 Arah berlawanan dengan posisi aktif ({act_dir_str}) — anti beda arah aktif."
                        )
                        return "SKIP_G1_OPPOSITE_DIR_ACTIVE"

            return self._commit_signal_dispatch(
                role="primary",
                parsed=parsed,
                key=key,
                is_edit=is_edit,
                title=title,
                msg_id=msg_id,
                raw_text=clean_text,
                now=now,
                activity=activity,
            )

        # ---- GROUP 2 (SECONDARY): Only when Group 1 AND EA have no entry ----
        mode = parsed["mode"]
        sec_state = self.state["secondary"]
        sec_recent_instant = (
            bool(sec_state["last_instant"].get("direction"))
            and (now - float(sec_state["last_instant"].get("utc", 0.0))) <= INSTANT_FOLLOWUP_WINDOW_SEC
        )

        # Case 2A: Upgrade an in-flight queued Group 2 INSTANT (still inside grace window) with its zone/SL follow-up
        if self.pending_secondary is not None:
            p_sig = self.pending_secondary["parsed"]
            if p_sig.get("mode") == "INSTANT" and (
                mode == "MODIFY" or (mode == "FULL" and parsed.get("direction") == p_sig.get("direction"))
            ):
                upgraded = dict(parsed)
                upgraded["mode"] = "FULL"
                upgraded["direction"] = p_sig["direction"]
                self.pending_secondary["parsed"] = upgraded
                self.pending_secondary["raw_text"] = clean_text
                self.pending_secondary["msg_id"] = msg_id
                self.pending_secondary["key"] = key
                print(
                    f"[TG_COPIER] [G2-UPGRADE] Merged follow-up zone/SL into queued INSTANT {upgraded['direction']} "
                    f"zone={upgraded['zone_low']}-{upgraded['zone_high']} sl={upgraded['sl_price']}",
                    flush=True,
                )
                return "G2_QUEUED_UPGRADED"

        # Case 2B: Follow-up MODIFY / FOLLOWUP_FULL / EDIT_SL_ONLY for an ALREADY-dispatched Group 2 position
        is_sec_followup = (
            mode == "MODIFY"
            or (mode == "FULL" and sec_recent_instant and sec_state["last_instant"]["direction"] == parsed.get("direction"))
            or (is_edit and key in self.state["dispatched_msgs"])
        )
        if is_sec_followup:
            if active_owner != "secondary":
                self._save_fn(self.state)
                print(
                    f"[TG_COPIER] [G2-SKIP] SKIP_G2_FOLLOWUP_NOT_OWNER (owner={active_owner or 'none'}) msg_id={msg_id}",
                    flush=True,
                )
                return "SKIP_G2_FOLLOWUP_NOT_OWNER"
            return self._commit_signal_dispatch(
                role="secondary",
                parsed=parsed,
                key=key,
                is_edit=is_edit,
                title=title,
                msg_id=msg_id,
                raw_text=clean_text,
                now=now,
                activity=activity,
            )

        # Case 2C: New Group 2 entry (INSTANT / FULL / LIMIT / REENTRY) — must pass EA + Group 1 gate
        allowed, reason = evaluate_secondary_gate(
            now=now,
            activity=activity,
            last_primary_signal_utc=float(self.state.get("last_primary_signal_utc", 0.0)),
            primary_last_instant=self.state["primary"]["last_instant"],
            active_tg_owner=active_owner,
            conflict_window_sec=self.conflict_window_sec,
            signal_dir=str(parsed.get("direction", "") or ""),
        )
        if not allowed:
            self._save_fn(self.state)
            print(
                f"[TG_COPIER] [G2-SKIP] {reason} msg_id={msg_id} mode={mode} dir={parsed.get('direction', '')} from [{title}]",
                flush=True,
            )
            return reason

        # Queue Group 2 new entry for short grace delay so simultaneous Group 1 signal preempts it
        if self.secondary_grace_sec > 0:
            self.cancel_pending_secondary(reason="REPLACED_BY_NEWER_G2")
            pending = {
                "key": key,
                "parsed": parsed,
                "title": title,
                "msg_id": msg_id,
                "raw_text": clean_text,
                "is_edit": is_edit,
                "queued_at": now,
                "task": None,
            }
            pending["task"] = asyncio.create_task(self._run_delayed_secondary(pending))
            self.pending_secondary = pending
            print(
                f"[TG_COPIER] [G2-QUEUED] Waiting {self.secondary_grace_sec:.1f}s priority window "
                f"(msg_id={msg_id} {mode} {parsed.get('direction', '')} from [{title}])",
                flush=True,
            )
            return "G2_QUEUED"

        return self._commit_signal_dispatch(
            role="secondary",
            parsed=parsed,
            key=key,
            is_edit=is_edit,
            title=title,
            msg_id=msg_id,
            raw_text=clean_text,
            now=now,
            activity=activity,
        )


async def main():
    load_env(ENV_PATH)
    api_id = int(os.environ.get("TG_API_ID", "0") or "0")
    api_hash = os.environ.get("TG_API_HASH", "").strip()
    primary_ids, primary_titles = _parse_channel_filters(os.environ.get("TG_SOURCE_CHANNELS", ""))
    secondary_ids, secondary_titles = _parse_channel_filters(os.environ.get("TG_SECONDARY_CHANNELS", ""))
    grace_sec = float(os.environ.get("TG_SECONDARY_DELAY_SEC", str(SECONDARY_GRACE_SEC)) or SECONDARY_GRACE_SEC)
    conflict_sec = float(
        os.environ.get("TG_PRIMARY_CONFLICT_WINDOW_SEC", str(PRIMARY_CONFLICT_WINDOW_SEC))
        or PRIMARY_CONFLICT_WINDOW_SEC
    )
    max_sl_pips = float(
        os.environ.get("TG_SECONDARY_MAX_SL_PIPS", str(SECONDARY_MAX_SL_PIPS))
        or SECONDARY_MAX_SL_PIPS
    )

    if not primary_ids and not primary_titles:
        print("[TG_COPIER] ERROR: TG_SOURCE_CHANNELS belum diset (wajib numeric chat_id).", flush=True)
        sys.exit(1)

    if not api_id or not api_hash:
        print("[TG_COPIER] ERROR: TG_API_ID / TG_API_HASH belum diset.", flush=True)
        sys.exit(1)

    SESSION_PATH.parent.mkdir(parents=True, exist_ok=True)
    client = TelegramClient(str(SESSION_PATH), api_id, api_hash)
    await client.connect()
    if not await client.is_user_authorized():
        print("[TG_COPIER] ERROR: Session belum login OTP.", flush=True)
        sys.exit(1)

    me = await client.get_me()
    print(
        f"[TG_COPIER] Logged in as {me.first_name} (@{me.username}) | "
        f"G1_primary={sorted(primary_ids)} G2_secondary={sorted(secondary_ids)} "
        f"grace={grace_sec:.1f}s conflict_win={conflict_sec:.0f}s g2_max_sl={max_sl_pips:.0f}p | "
        f"mode=FULL_TELEGRAM_COPIER",
        flush=True,
    )

    state = load_copier_state()
    print(
        f"[TG_COPIER] Loaded state: seen={len(state['seen_hashes'])} dispatched={len(state['dispatched_msgs'])} "
        f"owner={state['active_tg_owner'] or 'NONE'} "
        f"G1_inst={state['primary']['last_instant']['direction'] or 'NONE'} "
        f"G2_inst={state['secondary']['last_instant']['direction'] or 'NONE'}",
        flush=True,
    )

    coordinator = MultiGroupCoordinator(
        state,
        secondary_grace_sec=grace_sec,
        conflict_window_sec=conflict_sec,
        secondary_max_sl_pips=max_sl_pips,
    )

    async def process_event(event, is_edit: bool = False):
        try:
            text = (event.raw_text or "").strip()
            if not text:
                return
            chat = await event.get_chat()
            title = getattr(chat, "title", "") or getattr(chat, "username", "") or str(event.chat_id)
            chat_id_str = str(event.chat_id)

            role = classify_channel(
                chat_id_str, title, primary_ids, primary_titles, secondary_ids, secondary_titles
            )
            if role is None:
                return

            msg_age_sec = None
            if is_edit:
                msg_date = getattr(event.message, "date", None)
                if msg_date is not None:
                    msg_age_sec = time.time() - msg_date.timestamp()

            await coordinator.handle_message(
                role=role,
                chat_id_str=chat_id_str,
                title=title,
                msg_id=event.id,
                text=text,
                is_edit=is_edit,
                msg_age_sec=msg_age_sec,
            )
        except Exception as exc:
            print(f"[TG_COPIER] Handler error: {exc}", flush=True)

    @client.on(events.NewMessage())
    async def on_new(event):
        await process_event(event, is_edit=False)

    @client.on(events.MessageEdited())
    async def on_edit(event):
        await process_event(event, is_edit=True)

    await client.run_until_disconnected()


if __name__ == "__main__":
    asyncio.run(main())
