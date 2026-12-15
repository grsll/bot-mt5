#!/usr/bin/env python3
"""
2-Layer Deterministic + Guardrail Parser for XAUUSD/GOLD Telegram signals
(VVIP ROOM IKYY 0.1 & standard formats).
Calibrated against 30-day real channel history (1,184 messages).

Architecture (0 ms, zero local LLM):
  - Layer 1 (Calibrated Deterministic Parser): Handles VVIP templates,
    explicit management commands (SL Move, Close All, Set BE), conditional/recap
    guards, and colloquial VVIP phrasings.
  - Layer 3 (Numeric & Safety Guardrail): Validates XAUUSD price ranges, zone width,
    and direction-vs-SL consistency (catches admin typos like SELL SL below entry).
"""

import re
from typing import Dict, List, Optional, Tuple

# ---------------------------------------------------------------------------
# Layer 1 Patterns (calibrated from 30-day VVIP ROOM IKYY 0.1 history)
# ---------------------------------------------------------------------------

IGNORE_PATTERNS = [
    r"\bhit\s*risk\b",
    r"\bhit\s*\+?\d+\s*pips?\b",
    r"\bhit\s+tp\b",
    r"\bstandby\b",
    r"\bprepare\b",
    r"\bpantau\b",
    r"\blimit\s+active\b",
    r"\bga\s+dapet\s+limit\b",
    r"\bsilahkan\s+secure\b",
    r"\bsecure\s+profit\b",
    r"\bfly+\s+again\b",
    r"\bprofit\s+running\b",
    r"\bclose\s+all\b",
    r"\bclose\s+now\b",
    r"\bbelum\s+rezeki\b",
    r"\bready\b",
    r"\btunggu\b",
    r"\bwait\b",
    r"\bhold\b",
    r"\bbreakeven\b",
    r"\bset\s+be\b",
    r"\balhamdulillah\b",
    r"\bboom\b",
    r"\bpengajuan\s+pengembalian\b",
    r"\bklik\s+support\b",
    r"\bjoin\s+now\b",
    r"\btidur\s+now\b",
]

# Messages that describe conditional/future cutloss ("Wait M5 Break Body 3970 Baru Cutloss",
# "Hold Jap Break Body 57.00 Cutloss!!", "Jika M15 Break Body Candle Kita Close!")
CONDITIONAL_CLOSE_PATTERNS = [
    r"\bbreak\s*body\b",
    r"\bbreak\s+m(?:1|5|15|30)\b",
    r"\bm(?:1|5|15|30)\s+break\b",
    r"\bjika\b",
    r"\bkalau\b",
    r"\bwait\b",
    r"\bhold\s+(?:jap|dulu)\b",
    r"\bbaru\s+(?:kita\s+)?cut\s*loss\b",
    r"\bbaru\s+(?:kita\s+)?close\b",
]

# Past-tense recap / commentary about closing or hitting BE (NOT an active command)
RECAP_MGMT_PATTERNS = [
    r"\bpilihan\s+tepat\b",
    r"\buntung\s+(?:udh|udah|sudah)\s+close\b",
    r"\bga\s+bisa\s+close\b",
    r"\bhit\s+break\s*even\b",
    r"\bhit\s+be\b",
    r"\bclose\s+di\s+harga\b",
    r"\bnice\s+close\b",
    r"\bkena\s+sl\b",
]

MGMT_BE_PATTERNS = [
    r"\bset\s+be\+?\b",
    r"\bset\s+sl\+?\b",
    r"\bpasang\s+be\+?\b",
    r"\bmove\s+be\+?\b",
    r"\bset\s+break\s*even\b",
    r"\bgeser\s+(?:sl|be)\b",
    r"\brapatkan\s+be\+?\b",
    r"\bhold\s+dengan\s+be\+?\b",
    r"\bsl\s*\+\b",
    r"\bmove\s+sl\s+to\s+(?:be|entry)\b",
    r"\bamankan\s+(?:profit|be)\b",
    r"\bsilahkan\s+secure\b",
    r"\bsecure\s+profit\b",
]

MGMT_CLOSE_PATTERNS = [
    r"\bclose\s+all\b",
    r"\bclose\s+now\b",
    r"\bcut\s*loss\b",
    r"\bcut\s*(?:now|all|dulu)\b",
    r"\bcl\s*(?:now|dulu|all)?\b",
    r"\btutup\s+semua\b",
    r"\barahan\s+mari\s+close\b",
    r"\bmari\s+close\s+dulu\b",
    r"\budah\s+bisa\s+close\b",
]

MGMT_HOLD_PATTERNS = [
    r"\bsaya\s+masih\s+hold\b",
    r"\bmasih\s+hold\b",
    r"\bhold\s+(?:dulu|jap)\b",
    r"\b(?:kita|tetap)\s+hold\b",
    r"^\s*hold\b",
]

MGMT_CANCEL_LIMIT_PATTERNS = [
    r"\blimit\s+(?:udah|sudah|udh)?\s*(?:ga|gak|ngga|nggak|engga|enggak|tidak|tak|bukan)\s*(?:aktif|active|fresh|valid)\b",
    r"\blimit\s+(?:not\s+active|inactive|not\s+fresh|expired|kadaluarsa|batal|cancel(?:led)?|hapus|delete|invalid)\b",
    r"\b(?:cancel|batal(?:kan)?|hapus|delete|remove|clear|buang|tutup|off)\s+(?:pending\s+)?limit\b",
    r"\b(?:udah|sudah|udh)\s+(?:ga|gak|ngga|nggak|engga|enggak|tidak|tak)\s+fresh\b",
    r"\b(?:ga|gak|ngga|nggak|engga|enggak|tidak|tak)\s+fresh\s+lagi\b",
    r"\b(?:ga|gak|ngga|nggak|engga|enggak|tidak)\s+dapet\s+limit\b",
    r"^\s*(?:cancel|batal(?:kan)?)(?:\s+(?:dulu|ya+|gess+|guys|semua|all|aja|dlu)){0,3}[\s!🎧🫡🔥✅❌]*$",
]


def _extract_sl_price(clean: str) -> float:
    m_sl = re.search(
        r"\b(?:sl|stop+loss)\b[^0-9\n]{0,14}(\d{4}(?:\.\d{1,2})?)",
        clean,
        flags=re.IGNORECASE,
    )
    if m_sl:
        val = float(m_sl.group(1))
        if 1500.0 <= val <= 9999.0:
            return val
    return 0.0


def _extract_zone(clean: str, is_limit: bool = False) -> Tuple[float, float]:
    # 1. Explicit range: "@3642 - 3645", "Entry : 3642 - 3645", "Zone : 3540 - 3537"
    m_zone = re.search(
        r"(?:@|(?:entry|zone|zona)\s*:?\s*)(\d{4}(?:\.\d{1,2})?)\s*[-–to/]+\s*(\d{4}(?:\.\d{1,2})?)",
        clean,
        flags=re.IGNORECASE,
    )
    if m_zone:
        a, b = float(m_zone.group(1)), float(m_zone.group(2))
        if 1500.0 <= a <= 9999.0 and 1500.0 <= b <= 9999.0:
            return min(a, b), max(a, b)

    # 2. Single price after @ / entry / zone
    m_single = re.search(
        r"(?:@|(?:entry|zone|zona)\s*:?\s*)(\d{4}(?:\.\d{1,2})?)",
        clean,
        flags=re.IGNORECASE,
    )
    if m_single:
        p = float(m_single.group(1))
        if 1500.0 <= p <= 9999.0:
            return p, p

    # 3. Direct after BUY/SELL LIMIT: "SELL LIMIT 3940 SL 3946.00"
    if is_limit:
        m_lim_range = re.search(
            r"\blimit\b[^0-9\n]{0,10}(\d{4}(?:\.\d{1,2})?)\s*[-–to/]+\s*(\d{4}(?:\.\d{1,2})?)",
            clean,
            flags=re.IGNORECASE,
        )
        if m_lim_range:
            a, b = float(m_lim_range.group(1)), float(m_lim_range.group(2))
            if 1500.0 <= a <= 9999.0 and 1500.0 <= b <= 9999.0:
                return min(a, b), max(a, b)
        m_lim_px = re.search(
            r"\blimit\b[^0-9\n]{0,10}(\d{4}(?:\.\d{1,2})?)",
            clean,
            flags=re.IGNORECASE,
        )
        if m_lim_px:
            p = float(m_lim_px.group(1))
            if 1500.0 <= p <= 9999.0:
                return p, p

    return 0.0, 0.0


def _extract_tp_prices(
    clean: str,
    direction: str,
    zone_low: float = 0.0,
    zone_high: float = 0.0,
    sl_price: float = 0.0,
) -> Tuple[float, float]:
    """
    Extract explicit TP1 and TP2 prices from TP lines (e.g. 'TP 3659 / 3655', 'TP1: 3659\\nTP2: 3655').
    Returns (tp1_price, tp2_price) or (0.0, 0.0) when no explicit price is found.
    """
    tp_prices: List[float] = []
    ref = 0.5 * (zone_low + zone_high) if zone_low > 0.0 and zone_high > 0.0 else 0.0
    for line in clean.splitlines():
        if not re.search(r"(?:take\s*profit|tp\d*)", line, flags=re.IGNORECASE):
            continue
        # Strip pips tokens so e.g. "TP 1000pips" isn't confused with price
        line_no_pips = re.sub(r"\b\d{2,4}\s*pips?\b", " ", line, flags=re.IGNORECASE)
        for m in re.finditer(r"(?<![.\d])(\d{4}(?:\.\d{1,2})?)(?![.\d])", line_no_pips):
            px = float(m.group(1))
            if not (1500.0 <= px <= 9999.0):
                continue
            if direction == "BUY":
                if ref > 0.0 and px <= ref:
                    continue
                if sl_price > 0.0 and px <= sl_price:
                    continue
            elif direction == "SELL":
                if ref > 0.0 and px >= ref:
                    continue
                if sl_price > 0.0 and px >= sl_price:
                    continue
            elif sl_price > 0.0:
                # Direction unknown (e.g. MODIFY): skip prices equal to SL
                if abs(px - sl_price) < 0.5:
                    continue
            if px not in tp_prices:
                tp_prices.append(px)

    if not tp_prices:
        return 0.0, 0.0

    is_buy = (direction == "BUY") or (not direction and sl_price > 0.0 and tp_prices[0] > sl_price)
    tp_prices.sort(reverse=not is_buy)
    tp1_price = tp_prices[0]
    tp2_price = tp_prices[1] if len(tp_prices) >= 2 else tp_prices[0]
    return tp1_price, tp2_price


def _extract_tps(clean: str, zone_low: float, zone_high: float, direction: str) -> Tuple[float, float, List[float]]:
    tp_pips: List[float] = []
    for line in clean.splitlines():
        if not re.search(r"(?:take\s*profit|tp\d*)", line, flags=re.IGNORECASE):
            continue
        if re.search(r"\bpips?\b|\d{2,4}\s*pips?", line, flags=re.IGNORECASE):
            # Strip TP1/TP2 labels so "TP1 50 / TP2 160 pips" doesn't capture "1" or "2"
            line_no_lbl = re.sub(r"\btp\d+\b", " ", line, flags=re.IGNORECASE)
            for m in re.finditer(r"(?<![.\d])(\d{2,4})(?![.\d])", line_no_lbl):
                val = float(m.group(1))
                if 15.0 <= val <= 1000.0 and val not in tp_pips:
                    tp_pips.append(val)

    # Fallback: Take Profit as absolute price
    if not tp_pips and zone_low > 0 and direction:
        ref = 0.5 * (zone_low + zone_high)
        for line in clean.splitlines():
            if not re.search(r"(?:take\s*profit|tp\d*)", line, flags=re.IGNORECASE):
                continue
            for m in re.finditer(r"(?<![.\d])(\d{4}(?:\.\d{1,2})?)(?![.\d])", line):
                px = float(m.group(1))
                if not (1500.0 <= px <= 9999.0):
                    continue
                if (direction == "BUY" and px > ref) or (direction == "SELL" and px < ref):
                    pips = round(abs(px - ref) * 10.0, 1)
                    if 15.0 <= pips <= 1000.0 and pips not in tp_pips:
                        tp_pips.append(pips)

    tp_pips.sort()
    tp1_pips = tp_pips[0] if len(tp_pips) >= 1 else 60.0
    tp2_pips = tp_pips[1] if len(tp_pips) >= 2 else max(100.0, tp1_pips + 40.0)
    return tp1_pips, tp2_pips, tp_pips


def parse_management_command(text: str) -> Optional[Dict]:
    """
    Detect admin management instructions (Layer 1):
      - {"action": "MODIFY", "sl_price": 3641.50}
      - {"action": "CLOSE_ALL", "sl_price": 0.0}
      - {"action": "SET_BE", "sl_price": 0.0}
    """
    if not text or len(text.strip()) < 2:
        return None
    clean = text.strip()
    low = clean.lower()

    # Do not mistake a new entry or LIMIT signal (with BUY/SELL + SL price) for a management command
    has_dir = bool(re.search(r"\b(buy+|sell+)\b", low))
    has_sl_px = _extract_sl_price(clean) > 0.0
    if has_dir and has_sl_px:
        return None

    # 1. Explicit SL move FIRST (handles "Hold Dulu SL Move 3764.00 Break Body M1 Cutloss !!"
    #    and "Hold Jap SL Move 3996.50!!" before conditional close check)
    m_move = re.search(
        r"(?:(?:geser|update|move|ubah|pindah)\s+sl\+?|sl\+?\s+(?:move|geser|pindah|ubah)|sl\+)\s*(?:ke|di|to|=|:|@)?\s*(\d{4}(?:\.\d{1,2})?)",
        clean,
        flags=re.IGNORECASE,
    )
    if m_move:
        px = float(m_move.group(1))
        if 1500.0 <= px <= 9999.0:
            return {"action": "MODIFY", "sl_price": px}

    # Ignore past-tense recaps / non-actionable commentary
    if any(re.search(p, low) for p in RECAP_MGMT_PATTERNS):
        if re.search(r"\bsilahkan\s+secure\b|\bsecure\s+profit\b", low):
            return {"action": "SET_BE", "sl_price": 0.0}
        return None

    if re.search(r"\b(xauusd|gold)\b", low) and has_dir:
        if not any(re.search(p, low) for p in MGMT_CLOSE_PATTERNS + MGMT_BE_PATTERNS):
            return None

    # 2. CLOSE_ALL — ONLY if NOT conditional ("Wait M5 Break Body 3970 Baru Cutloss!")
    is_conditional = any(re.search(p, low) for p in CONDITIONAL_CLOSE_PATTERNS)
    if not is_conditional:
        for pat in MGMT_CLOSE_PATTERNS:
            if re.search(pat, low):
                return {"action": "CLOSE_ALL", "sl_price": 0.0}

    # 3. SET_BE
    for pat in MGMT_BE_PATTERNS:
        if re.search(pat, low):
            return {"action": "SET_BE", "sl_price": 0.0}

    # 3b. CANCEL_LIMIT (cancel pending limit orders when group says limit is inactive / not fresh / cancelled)
    for pat in MGMT_CANCEL_LIMIT_PATTERNS:
        if re.search(pat, low):
            return {"action": "CANCEL_LIMIT", "sl_price": 0.0}

    # 4. HOLD (after MODIFY, CLOSE_ALL, SET_BE, CANCEL_LIMIT so "Hold Dengan BE+" and "Hold Dulu SL Move" keep priority)
    for pat in MGMT_HOLD_PATTERNS:
        if re.search(pat, low):
            return {"action": "HOLD", "sl_price": 0.0}

    return None


def parse_gold_signal(text: str) -> Optional[Dict]:
    if not text or len(text.strip()) < 6:
        return None

    clean = text.strip()
    low = clean.lower()

    has_gold = bool(re.search(r"\b(xauusd|gold)\b", low))
    m_limit = re.search(r"\b(buy+|sell+)\s+limit\b", low)
    is_limit = bool(m_limit)
    m_dir = m_limit if is_limit else re.search(r"\b(buy+|sell+)\b", low)
    raw_dir = m_dir.group(1).upper() if m_dir else ""
    direction = "BUY" if raw_dir.startswith("BUY") else ("SELL" if raw_dir.startswith("SELL") else "")

    # Ignore recap / chatter / prepare messages
    has_reentry_cue = bool(
        re.search(
            r"\b(?:(?:mari|boleh|gas|ayo|yuk)\s+(?:re[\s\-]*entry|rentry)|(?:balik|balek)\s+zon[ae]|masuk\s+lagi+|re[\s\-]*entry\s+(?:lagi|again|gold|buy|sell))\b",
            low,
        )
    )
    limit_safe_ignores = {r"\bbreakeven\b", r"\bset\s+be\b", r"\bhold\b"}
    for pat in IGNORE_PATTERNS:
        if is_limit and pat in limit_safe_ignores:
            continue
        if has_reentry_cue and pat in {r"\bbreakeven\b", r"\bset\s+be\b"}:
            continue
        if re.search(pat, low):
            return None

    sl_price = _extract_sl_price(clean)
    zone_low, zone_high = _extract_zone(clean, is_limit=is_limit)
    tp1_pips, tp2_pips, tp_pips = _extract_tps(clean, zone_low, zone_high, direction)

    # Case 0: Pending LIMIT signal
    if is_limit and direction and zone_low > 0.0 and sl_price > 0.0:
        return {
            "mode": "LIMIT",
            "symbol": "XAUUSD.r",
            "direction": direction,
            "zone_low": zone_low,
            "zone_high": zone_high,
            "sl_price": sl_price,
            "tp1_pips": tp1_pips,
            "tp2_pips": tp2_pips,
            "all_tp_pips": tp_pips,
        }

    # Case 1: FULL market signal (XAUUSD/GOLD + BUY/SELL + SL price, not a limit/stop)
    if has_gold and direction and sl_price > 0.0 and not is_limit and not re.search(r"\bstop\b", low):
        return {
            "mode": "FULL",
            "symbol": "XAUUSD.r",
            "direction": direction,
            "zone_low": zone_low,
            "zone_high": zone_high,
            "sl_price": sl_price,
            "tp1_pips": tp1_pips,
            "tp2_pips": tp2_pips,
            "all_tp_pips": tp_pips,
        }

    # Case 1B: Actionable REENTRY / "Balik Zone Reentry" / "Mari Reentry" / "Masuk Lagii"
    # Refers back to the last active zone+SL signal; skip conditional/future statements
    if has_reentry_cue and not re.search(r"\b(?:kalau|jika|nanti|limit|stop)\b", low):
        return {
            "mode": "REENTRY",
            "symbol": "XAUUSD.r",
            "direction": direction,
            "zone_low": zone_low,
            "zone_high": zone_high,
            "sl_price": sl_price,
            "tp1_pips": tp1_pips,
            "tp2_pips": tp2_pips,
            "all_tp_pips": tp_pips,
        }

    # Case 2: INSTANT call without SL yet
    # Includes VVIP IKYY phrasings: "R2 GOLD SELL NOW!!", "Mari Tekan Gold Buy Now",
    # "Gold Sell Mow Balik" (typo), "R12 Mari Gold Buy On High!!", "Gua Cicil Buy Dari Sekarang"
    has_now = bool(re.search(r"\b(now|mow|instant|entry\s+now|masuk|again)\b", low))
    has_tekan = bool(re.search(r"\b(tekan|mari\s+(?:try|gold)|gua\s+(?:try|cicil|ambil))\b", low))
    if direction and (has_now or has_tekan) and not re.search(r"\b(limit|stop)\b", low):
        if re.search(r"\b(?:run|running)\s+\+?\d+\s*pips?\b|\b\d+\s*pips?\s*[✅✔️💵]", low) and not has_tekan:
            return None
        if has_gold or has_tekan or len(clean) <= 32:
            return {
                "mode": "INSTANT",
                "symbol": "XAUUSD.r",
                "direction": direction,
                "zone_low": zone_low,
                "zone_high": zone_high,
                "sl_price": 0.0,
                "tp1_pips": tp1_pips,
                "tp2_pips": tp2_pips,
                "all_tp_pips": tp_pips,
            }

    # Case 3: Follow-up SL/TP-only message (no direction, but has explicit SL price)
    if sl_price > 0.0 and not direction and len(clean) <= 200:
        return {
            "mode": "MODIFY",
            "symbol": "XAUUSD.r",
            "direction": "",
            "zone_low": zone_low,
            "zone_high": zone_high,
            "sl_price": sl_price,
            "tp1_pips": tp1_pips,
            "tp2_pips": tp2_pips,
            "all_tp_pips": tp_pips,
        }

    return None


# ---------------------------------------------------------------------------
# Layer 3 — Numeric & Safety Guardrail
# ---------------------------------------------------------------------------

def validate_signal_guardrail(sig: Dict) -> Tuple[Optional[Dict], Optional[str]]:
    """
    Validate parsed signal before dispatching to MT5.
    Returns (validated_sig_or_None, warning_note_or_None).
    """
    mode = sig.get("mode", "")
    direction = sig.get("direction", "")
    sl = float(sig.get("sl_price", 0.0) or 0.0)
    z_low = float(sig.get("zone_low", 0.0) or 0.0)
    z_high = float(sig.get("zone_high", 0.0) or 0.0)
    warn = None

    if z_low > 0 and z_high > 0:
        if not (1500.0 <= z_low <= 9999.0 and 1500.0 <= z_high <= 9999.0):
            z_low, z_high = 0.0, 0.0
            warn = "invalid_zone_range_cleared"
        elif (z_high - z_low) > 20.0:
            return None, f"rejected_zone_too_wide:{z_low}-{z_high}"

    if sl > 0 and not (1500.0 <= sl <= 9999.0):
        sl = 0.0
        warn = "invalid_sl_range_cleared"

    # Direction vs SL sanity check when zone is known
    # Catches real admin typos like SELL @3560-3563 SL 3466.50 (100 pts wrong side!)
    if direction in ("BUY", "SELL") and z_low > 0 and sl > 0:
        if direction == "BUY":
            if sl >= z_high:
                if mode == "LIMIT":
                    return None, f"rejected_buy_limit_sl_above_zone:{sl}>={z_high}"
                warn = f"cleared_buy_sl_typo:{sl}>={z_high}"
                sl = 0.0
            elif (z_low - sl) > 35.0:
                if mode == "LIMIT":
                    return None, f"rejected_buy_sl_too_far:{z_low}-{sl}"
                warn = f"cleared_buy_sl_too_far:{sl}"
                sl = 0.0
        elif direction == "SELL":
            if sl <= z_low:
                if mode == "LIMIT":
                    return None, f"rejected_sell_limit_sl_below_zone:{sl}<={z_low}"
                warn = f"cleared_sell_sl_typo:{sl}<={z_low}"
                sl = 0.0
            elif (sl - z_high) > 35.0:
                if mode == "LIMIT":
                    return None, f"rejected_sell_sl_too_far:{sl}-{z_high}"
                warn = f"cleared_sell_sl_too_far:{sl}"
                sl = 0.0

    if mode == "LIMIT" and (not direction or z_low <= 0 or sl <= 0):
        return None, "rejected_incomplete_limit"
    if mode == "INSTANT" and direction not in ("BUY", "SELL"):
        return None, "rejected_instant_no_direction"
    if mode == "MODIFY" and sl <= 0:
        return None, "rejected_modify_no_sl"

    out = dict(sig)
    out["zone_low"] = z_low
    out["zone_high"] = z_high
    out["sl_price"] = sl
    if mode == "FULL" and sl == 0.0:
        # Downgrade to INSTANT (EA will apply safe temp SL 50p) rather than sending broken SL=0 in FULL
        out["mode"] = "INSTANT"
    return out, warn


def parse_message(text: str) -> Dict:
    """
    Unified Layer 1 + Layer 3 Guardrail entry point for Group 1 (Primary).
    (0 ms, zero local LLM)
    """
    mgmt = parse_management_command(text)
    if mgmt:
        return {"kind": "MGMT", "mgmt": mgmt, "signal": None, "guardrail_warn": None}

    sig = parse_gold_signal(text)
    if sig:
        validated, warn = validate_signal_guardrail(sig)
        if validated:
            return {"kind": "SIGNAL", "mgmt": None, "signal": validated, "guardrail_warn": warn}
        return {"kind": "NONE", "mgmt": None, "signal": None, "guardrail_warn": warn}

    return {"kind": "NONE", "mgmt": None, "signal": None, "guardrail_warn": None}


# ---------------------------------------------------------------------------
# Group 2 Dedicated Parser — Gold Cartel Family (-1003606782474)
# ---------------------------------------------------------------------------

def _extract_group2_standalone_zone(clean: str) -> Tuple[float, float]:
    """
    Match a standalone price-range line without '@' prefix (common in Gold Cartel Family),
    e.g.:
      3606-3610
      3570-3565
    Only matches when the entire line is a price range so chatter lines like
    'nanti zone sell lagi 4026-4034' are never matched.
    """
    for line in clean.splitlines():
        m = re.match(
            r"^\s*@?\s*(\d{4}(?:\.\d{1,2})?)\s*[-–/]\s*(\d{4}(?:\.\d{1,2})?)\s*$",
            line.strip(),
        )
        if m:
            a, b = float(m.group(1)), float(m.group(2))
            if 1500.0 <= a <= 9999.0 and 1500.0 <= b <= 9999.0:
                return min(a, b), max(a, b)
    return 0.0, 0.0


def _with_group2_tp_prices(sig: Dict, clean: str) -> Dict:
    tp1_px, tp2_px = _extract_tp_prices(
        clean,
        str(sig.get("direction", "") or ""),
        float(sig.get("zone_low", 0.0) or 0.0),
        float(sig.get("zone_high", 0.0) or 0.0),
        float(sig.get("sl_price", 0.0) or 0.0),
    )
    out = dict(sig)
    out["tp1_price"] = tp1_px
    out["tp2_price"] = tp2_px
    return out


def parse_group2_signal(text: str) -> Optional[Dict]:
    """
    Dedicated signal parser for Group 2 (Gold Cartel Family).
    Reuses core parse_gold_signal() and adds Group 2-specific patterns without
    altering Group 1 parsing behavior:
      1. Follow-up MODIFY / FULL with standalone zone line without '@' (e.g. '3606-3610\\nSL 3611...')
      2. Multiline BUY/SELL LIMIT where zone is on its own line without '@'
         (e.g. 'GOLD BUY LIMIT\\n3570-3565\\nSL 3562...')
      3. Full instant calls without explicit 'GOLD' keyword when direction + 'now' + zone + SL
         are all present (e.g. 'Petarung Sell Now!!\\n@3556-3560\\nSL 3562...')
    """
    if not text or len(text.strip()) < 6:
        return None

    clean = text.strip()
    low = clean.lower()

    base = parse_gold_signal(clean)
    if base is not None:
        # Enrich missing zone on MODIFY / FULL / LIMIT if a standalone zone line exists
        if float(base.get("zone_low", 0.0)) <= 0.0 and float(base.get("sl_price", 0.0)) > 0.0:
            z_low, z_high = _extract_group2_standalone_zone(clean)
            if z_low > 0.0:
                direction = str(base.get("direction", "") or "")
                tp1_pips, tp2_pips, tp_pips = _extract_tps(clean, z_low, z_high, direction)
                enriched = dict(base)
                enriched["zone_low"] = z_low
                enriched["zone_high"] = z_high
                enriched["tp1_pips"] = tp1_pips
                enriched["tp2_pips"] = tp2_pips
                enriched["all_tp_pips"] = tp_pips
                return _with_group2_tp_prices(enriched, clean)
        return _with_group2_tp_prices(base, clean)

    # Fallback patterns specific to Group 2 when base parser returned None
    m_limit = re.search(r"\b(buy+|sell+)\s+limit\b", low)
    is_limit = bool(m_limit)
    m_dir = m_limit if is_limit else re.search(r"\b(buy+|sell+)\b", low)
    raw_dir = m_dir.group(1).upper() if m_dir else ""
    direction = "BUY" if raw_dir.startswith("BUY") else ("SELL" if raw_dir.startswith("SELL") else "")
    if not direction:
        return None

    limit_safe_ignores = {r"\bbreakeven\b", r"\bset\s+be\b", r"\bhold\b"}
    for pat in IGNORE_PATTERNS:
        if is_limit and pat in limit_safe_ignores:
            continue
        if re.search(pat, low):
            return None

    sl_price = _extract_sl_price(clean)
    if sl_price <= 0.0:
        return None

    z_low, z_high = _extract_zone(clean, is_limit=is_limit)
    if z_low <= 0.0:
        z_low, z_high = _extract_group2_standalone_zone(clean)
    if z_low <= 0.0:
        return None

    tp1_pips, tp2_pips, tp_pips = _extract_tps(clean, z_low, z_high, direction)

    # Group 2 multiline LIMIT (e.g. "GOLD BUY LIMIT\n3570-3565\nSL 3562\nTP 3580...")
    if is_limit:
        return _with_group2_tp_prices({
            "mode": "LIMIT",
            "symbol": "XAUUSD.r",
            "direction": direction,
            "zone_low": z_low,
            "zone_high": z_high,
            "sl_price": sl_price,
            "tp1_pips": tp1_pips,
            "tp2_pips": tp2_pips,
            "all_tp_pips": tp_pips,
        }, clean)

    # Group 2 FULL market call without explicit GOLD/XAUUSD word (e.g. "Petarung Sell Now!!\n@3556-3560\nSL 3562")
    has_now = bool(re.search(r"\b(now|mow|instant|entry\s+now)\b", low))
    if has_now and not re.search(r"\bstop\b", low):
        return _with_group2_tp_prices({
            "mode": "FULL",
            "symbol": "XAUUSD.r",
            "direction": direction,
            "zone_low": z_low,
            "zone_high": z_high,
            "sl_price": sl_price,
            "tp1_pips": tp1_pips,
            "tp2_pips": tp2_pips,
            "all_tp_pips": tp_pips,
        }, clean)

    return None


def parse_group2_pips_update_be(text: str) -> Optional[Dict]:
    """
    Group 2 (Gold Cartel Family) specific: when admin reports running pips
    (e.g. 'Instan market gerak almost 50Pips', 'Running +45 pips') while not
    a new signal, SL/TP spec, or SL-hit recap, trigger SET_BE (SL+).
    """
    if not text or len(text.strip()) < 4:
        return None
    clean = text.strip()
    low = clean.lower()

    if any(re.search(p, low) for p in RECAP_MGMT_PATTERNS):
        return None
    if re.search(r"\b(?:hit\s+sl|sl\s+hit|cut\s*loss)\b", low):
        return None
    if re.search(r"\b(?:sl|stop\s*loss|max\s*sl|target|tp\d*)\b", low):
        return None

    m_pips = re.search(r"(?:^|[\s+~])(\d{2,3})\s*pips?\b", low)
    if not m_pips:
        return None
    pips_val = int(m_pips.group(1))
    if 25 <= pips_val <= 999:
        return {"action": "SET_BE", "sl_price": 0.0}
    return None


def parse_group2_message(text: str) -> Dict:
    """
    Unified Layer 1 + Layer 3 Guardrail entry point for Group 2 (Gold Cartel Family).
    """
    mgmt = parse_management_command(text)
    if mgmt:
        return {"kind": "MGMT", "mgmt": mgmt, "signal": None, "guardrail_warn": None}

    sig = parse_group2_signal(text)
    if sig:
        validated, warn = validate_signal_guardrail(sig)
        if validated:
            return {"kind": "SIGNAL", "mgmt": None, "signal": validated, "guardrail_warn": warn}
        return {"kind": "NONE", "mgmt": None, "signal": None, "guardrail_warn": warn}

    pips_be = parse_group2_pips_update_be(text)
    if pips_be:
        return {"kind": "MGMT", "mgmt": pips_be, "signal": None, "guardrail_warn": None}

    return {"kind": "NONE", "mgmt": None, "signal": None, "guardrail_warn": None}
