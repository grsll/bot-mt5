#!/usr/bin/env python3
"""Unit tests for Group 2 dedicated parser and MultiGroupCoordinator priority/EA gate."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from telegram_signal_parser import parse_group2_message, parse_message
from telegram_copier import (
    MultiGroupCoordinator,
    clamp_secondary_sl,
    classify_channel,
    format_signal_notification,
    get_mt5_activity_status,
    load_copier_state,
    save_copier_state,
)


def _fresh_state():
    return {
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


def _idle_activity():
    return {
        "telemetry_ok": True,
        "has_any_open_pos": False,
        "has_tg_open_pos": False,
        "has_unprotected_tg_pos": False,
        "has_ea_open_pos": False,
        "has_unprotected_ea_pos": False,
        "has_unprotected_any_pos": False,
        "active_directions": [],
        "has_pending_cmd": False,
        "open_count": 0,
        "tg_open_positions": [],
        "ea_open_positions": [],
        "bid": 0.0,
        "ask": 0.0,
    }


class TestGroup2Parser(unittest.TestCase):
    def test_group2_standalone_zone_without_at(self):
        msg = "3606-3610\nSL 3611\nTP 3600\nTP 3590\nTP MAX 3580"
        g1 = parse_message(msg)
        g2 = parse_group2_message(msg)
        # Group 1 parser untouched
        self.assertEqual(g1["kind"], "SIGNAL")
        self.assertEqual(g1["signal"]["zone_low"], 0.0)
        # Group 2 parser extracts standalone zone
        self.assertEqual(g2["kind"], "SIGNAL")
        self.assertEqual(g2["signal"]["mode"], "MODIFY")
        self.assertEqual(g2["signal"]["zone_low"], 3606.0)
        self.assertEqual(g2["signal"]["zone_high"], 3610.0)
        self.assertEqual(g2["signal"]["sl_price"], 3611.0)

    def test_group2_multiline_buy_limit(self):
        msg = "GOLD BUY LIMIT\n3570-3565\nSL 3562\nTP 3580\nTP 3590\nTP MAX 3600"
        g1 = parse_message(msg)
        g2 = parse_group2_message(msg)
        self.assertEqual(g1["kind"], "NONE")
        self.assertEqual(g2["kind"], "SIGNAL")
        self.assertEqual(g2["signal"]["mode"], "LIMIT")
        self.assertEqual(g2["signal"]["direction"], "BUY")
        self.assertEqual(g2["signal"]["zone_low"], 3565.0)
        self.assertEqual(g2["signal"]["zone_high"], 3570.0)
        self.assertEqual(g2["signal"]["sl_price"], 3562.0)

    def test_group2_chatter_and_typo_guardrail(self):
        self.assertEqual(parse_group2_message("nanti zone sell lagi 4026-4034")["kind"], "NONE")
        self.assertEqual(parse_group2_message("atauu nunggu zone sell 43-44?")["kind"], "NONE")
        typo = parse_group2_message("Petarung Sell Now!!\n@3556-4560\nSL 3562\nTP 3550")
        self.assertEqual(typo["kind"], "NONE")
        self.assertIn("rejected_zone_too_wide", typo["guardrail_warn"])

    def test_channel_classification(self):
        self.assertEqual(
            classify_channel("-1003506764454", "G1", {"-1003506764454"}, [], {"-1003606782474"}, []),
            "primary",
        )
        self.assertEqual(
            classify_channel("-1003606782474", "Gold Cartel Family", {"-1003506764454"}, [], {"-1003606782474"}, []),
            "secondary",
        )
        self.assertIsNone(
            classify_channel("-100999999", "Other", {"-1003506764454"}, [], {"-1003606782474"}, [])
        )


class TestMultiGroupCoordinator(unittest.IsolatedAsyncioTestCase):
    async def test_simultaneous_opposite_direction_primary_wins(self):
        dispatched = []
        notifs = []
        now_box = [10000.0]
        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.15,
            conflict_window_sec=180.0,
            activity_fn=_idle_activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            now_fn=lambda: now_box[0],
        )

        # Group 2 sends SELL first
        r2 = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 101, "Gold Sell Now✅")
        self.assertEqual(r2, "G2_QUEUED")
        await asyncio.sleep(0.03)

        # Group 1 sends BUY (opposite direction!) 30ms later
        r1 = await coord.handle_message("primary", "-1003506764454", "Group 1", 201, "GOLD BUY NOW")
        self.assertEqual(r1, "INSTANT")
        await asyncio.sleep(0.20)

        # Only Group 1 BUY must have been dispatched; Group 2 SELL was cancelled
        self.assertEqual(len(dispatched), 1)
        self.assertEqual(dispatched[0][0][1]["direction"], "BUY")
        self.assertEqual(dispatched[0][0][2], "Group 1")
        self.assertEqual(coord.state["active_tg_owner"], "primary")

    async def test_simultaneous_same_direction_takes_only_primary(self):
        dispatched = []
        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.15,
            conflict_window_sec=180.0,
            activity_fn=_idle_activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: None,
            save_fn=lambda st: None,
            now_fn=lambda: 20000.0,
        )

        await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 102, "Gold Buy Now✅")
        await asyncio.sleep(0.02)
        await coord.handle_message("primary", "-1003506764454", "Group 1", 202, "GOLD BUY NOW")
        await asyncio.sleep(0.20)

        self.assertEqual(len(dispatched), 1)
        self.assertEqual(dispatched[0][0][2], "Group 1")

    async def test_group2_blocked_when_ea_has_open_position(self):
        dispatched = []
        ea_busy = dict(_idle_activity(), has_any_open_pos=True, has_ea_open_pos=True, has_unprotected_ea_pos=True, open_count=1)
        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.05,
            activity_fn=lambda: ea_busy,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: None,
            save_fn=lambda st: None,
            now_fn=lambda: 30000.0,
        )

        r = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 103, "Gold Buy Now✅")
        self.assertEqual(r, "SKIP_G2_EA_ACTIVE_ENTRY")
        self.assertEqual(len(dispatched), 0)

    async def test_group2_executes_when_idle_and_handles_followup_and_mgmt_isolation(self):
        dispatched = []
        notifs = []
        activity = _idle_activity()
        now_box = [40000.0]
        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.05,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            now_fn=lambda: now_box[0],
        )

        # Idle -> Group 2 INSTANT queues and dispatches after grace window
        r = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 301, "Gold Sell Now✅")
        self.assertEqual(r, "G2_QUEUED")
        await asyncio.sleep(0.10)
        self.assertEqual(len(dispatched), 1)
        self.assertEqual(dispatched[0][0][0], "OPEN")
        self.assertEqual(dispatched[0][0][2], "[G2] Gold Cartel Family")
        self.assertEqual(coord.state["active_tg_owner"], "secondary")
        self.assertIn("[G2 CADANGAN]", notifs[0])

        # Now MT5 has an open TG position (owned by secondary)
        activity["has_any_open_pos"] = True
        activity["has_tg_open_pos"] = True
        now_box[0] += 20.0

        # Group 2 sends follow-up zone without '@' -> must succeed and extract 3606-3610
        r_mod = await coord.handle_message(
            "secondary",
            "-1003606782474",
            "Gold Cartel Family",
            302,
            "3606-3610\nSL 3611\nTP 3600\nTP 3590\nTP MAX 3580",
        )
        self.assertEqual(r_mod, "MODIFY")
        self.assertEqual(len(dispatched), 2)
        self.assertEqual(dispatched[1][0][1]["zone_low"], 3606.0)
        self.assertEqual(dispatched[1][0][1]["zone_high"], 3610.0)
        self.assertEqual(dispatched[1][0][1]["sl_price"], 3611.0)

        # Group 1 sends SET BE while Group 2 owns the position -> must be blocked
        r_g1_mgmt = await coord.handle_message("primary", "-1003506764454", "Group 1", 401, "Set BE+")
        self.assertEqual(r_g1_mgmt, "SKIP_G1_MGMT_NOT_OWNER")
        self.assertEqual(len(dispatched), 2)

        # Group 2 sends SET BE -> must succeed
        r_g2_mgmt = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 303, "Set BE+")
        self.assertEqual(r_g2_mgmt, "MGMT_SET_BE")
        self.assertEqual(len(dispatched), 3)

    async def test_group2_followup_during_grace_upgrades_queued_instant(self):
        dispatched = []
        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.12,
            activity_fn=_idle_activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: None,
            save_fn=lambda st: None,
            now_fn=lambda: 50000.0,
        )

        r1 = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 501, "Gold Buy Now✅")
        self.assertEqual(r1, "G2_QUEUED")
        await asyncio.sleep(0.02)
        r2 = await coord.handle_message(
            "secondary",
            "-1003606782474",
            "Gold Cartel Family",
            502,
            "3628-3632\nSL 3626\nTP 3638\nTP 3650\nTP MAX 3670",
        )
        self.assertEqual(r2, "G2_QUEUED_UPGRADED")
        await asyncio.sleep(0.15)

        self.assertEqual(len(dispatched), 1)
        self.assertEqual(dispatched[0][0][0], "OPEN")
        self.assertEqual(dispatched[0][1]["sig_mode"], "FULL")
        self.assertEqual(dispatched[0][0][1]["direction"], "BUY")
        self.assertEqual(dispatched[0][0][1]["zone_low"], 3628.0)
        self.assertEqual(dispatched[0][0][1]["sl_price"], 3626.0)

    async def test_group1_held_while_group2_unprotected_then_allowed_after_be(self):
        dispatched = []
        notifs = []
        activity = _idle_activity()
        now_box = [60000.0]
        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.05,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            now_fn=lambda: now_box[0],
        )

        # 1. Idle -> Group 2 enters first
        await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 601, "Gold Sell Now✅")
        await asyncio.sleep(0.10)
        self.assertEqual(len(dispatched), 1)
        self.assertEqual(coord.state["active_tg_owner"], "secondary")

        # 2. Group 2 position is now open (SELL) and NOT YET BE+
        activity["has_any_open_pos"] = True
        activity["has_tg_open_pos"] = True
        activity["has_unprotected_tg_pos"] = True
        activity["active_directions"] = ["SELL"]
        now_box[0] += 300.0  # 5 minutes later

        # 3. Group 1 sends BUY signal -> must be HELD so no stacking and G2 keeps control
        r_g1 = await coord.handle_message("primary", "-1003506764454", "Group 1", 701, "GOLD BUY NOW")
        self.assertEqual(r_g1, "SKIP_G1_G2_UNPROTECTED_ACTIVE")
        self.assertEqual(len(dispatched), 1)
        self.assertEqual(coord.state["active_tg_owner"], "secondary")
        self.assertIn("SINYAL GRUP 1 DITAHAN", notifs[-1])

        # Group 1's follow-up SL/TP also skipped
        r_g1_mod = await coord.handle_message(
            "primary", "-1003506764454", "Group 1", 702, "@3628-3632\nSL 3624\nTP 3640"
        )
        self.assertEqual(r_g1_mod, "SKIP_G1_FOLLOWUP_NOT_OWNER")
        self.assertEqual(len(dispatched), 1)

        # Group 2 STILL owns the trade and can trigger SET BE+
        r_g2_be = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 602, "Set BE+")
        self.assertEqual(r_g2_be, "MGMT_SET_BE")
        self.assertEqual(len(dispatched), 2)

        # 4. Now Group 2 SELL position is BE+ (slProtected=true -> has_unprotected_tg_pos=False)
        activity["has_unprotected_tg_pos"] = False
        now_box[0] += 60.0

        # Opposite direction (BUY while G2 SELL is open) MUST still be blocked (anti beda arah)
        r_g1_opp = await coord.handle_message("primary", "-1003506764454", "Group 1", 703, "GOLD BUY NOW")
        self.assertEqual(r_g1_opp, "SKIP_G1_OPPOSITE_DIR_ACTIVE")
        self.assertEqual(len(dispatched), 2)

        # Same direction (SELL while G2 SELL is BE+) IS allowed and takes ownership!
        r_g1_ok = await coord.handle_message("primary", "-1003506764454", "Group 1", 704, "GOLD SELL NOW")
        self.assertEqual(r_g1_ok, "INSTANT")
        self.assertEqual(len(dispatched), 3)
        self.assertEqual(coord.state["active_tg_owner"], "primary")

    async def test_group2_sl_cap_clamps_wide_sl_keeps_tight_and_be_sl(self):
        dispatched = []
        notifs = []
        activity = _idle_activity()
        now_box = [70000.0]
        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.05,
            secondary_max_sl_pips=60.0,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            now_fn=lambda: now_box[0],
        )

        # Group 2 enters BUY market
        await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 801, "Gold Buy Now✅")
        await asyncio.sleep(0.10)
        self.assertEqual(len(dispatched), 1)

        # Live position filled at 3633.00 -> Group 2 sends SL 3622.00 (110 pips away!)
        activity["has_any_open_pos"] = True
        activity["has_tg_open_pos"] = True
        activity["has_unprotected_tg_pos"] = True
        activity["tg_open_positions"] = [{"direction": "BUY", "openPrice": 3633.00, "slProtected": False}]
        now_box[0] += 25.0

        r_mod = await coord.handle_message(
            "secondary",
            "-1003606782474",
            "Gold Cartel Family",
            802,
            "@3633-3628\nSL 3622\nTP 3640\nTP MAX 3660",
        )
        self.assertEqual(r_mod, "MODIFY")
        self.assertEqual(len(dispatched), 2)
        # Clamped to 3633.00 - 6.00 (60 pips) = 3627.00!
        self.assertEqual(dispatched[1][0][1]["sl_price"], 3627.00)
        self.assertIn("SL Cap G2", notifs[-1])

        # Tighter SL (40 pips) must stay untouched
        sig_tight, info_tight = clamp_secondary_sl(
            {"direction": "BUY", "zone_low": 3628.0, "zone_high": 3633.0, "sl_price": 3629.0},
            "MODIFY",
            activity,
            max_sl_pips=60.0,
        )
        self.assertIsNone(info_tight)
        self.assertEqual(sig_tight["sl_price"], 3629.0)

        # Profit-locking BE+ SL (above openPrice for BUY) must NEVER be touched
        sig_be, info_be = clamp_secondary_sl(
            {"direction": "BUY", "zone_low": 0.0, "zone_high": 0.0, "sl_price": 3635.0},
            "EDIT_SL_ONLY",
            activity,
            max_sl_pips=60.0,
        )
        self.assertIsNone(info_be)
        self.assertEqual(sig_be["sl_price"], 3635.0)

        # Non-UTF-8 byte (e.g. Windows-1252 0x97 from MQL5) in telemetry must not crash reader
        with tempfile.TemporaryDirectory() as td:
            tel_p = Path(td) / "MP_SFN_LiveTelemetry.json"
            mkt_p = Path(td) / "qs6_market_state.json"
            tel_p.write_bytes(b'{"openPositions":[],"note":"test \x97 dash"}')
            mkt_p.write_text('{"bid":3630.10,"ask":3630.40}', encoding="utf-8")
            st = get_mt5_activity_status(tel_p, Path(td), mkt_p)
            self.assertTrue(st["telemetry_ok"])
            self.assertEqual(st["bid"], 3630.10)
            self.assertEqual(st["ask"], 3630.40)

    def test_state_persistence_and_legacy_compat(self):
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "copier_state.json"
            # Legacy format from v6.1 single-group
            p.write_text(
                json.dumps({
                    "last_instant": {"direction": "BUY", "utc": 12345.0},
                    "last_dispatched_key": "-1003506764454:99",
                    "last_full_signal": {"direction": "BUY", "sl_price": 3600.0},
                    "seen_hashes": {"-1003506764454:99": "abcd"},
                    "dispatched_msgs": {},
                }),
                encoding="utf-8",
            )
            st = load_copier_state(p)
            self.assertEqual(st["primary"]["last_instant"]["direction"], "BUY")
            self.assertEqual(st["primary"]["last_dispatched_key"], ("-1003506764454", 99))
            self.assertEqual(st["secondary"]["last_instant"]["direction"], "")

            st["active_tg_owner"] = "secondary"
            st["last_primary_signal_utc"] = 99999.0
            save_copier_state(st, p)
            st2 = load_copier_state(p)
            self.assertEqual(st2["active_tg_owner"], "secondary")
            self.assertEqual(st2["last_primary_signal_utc"], 99999.0)

    async def test_group2_follows_group_sl_and_tp_prices(self):
        # Multi-TP price on one line (TP 3660 / 3652) & multi-TP pips (TP 50 / 150 pips)
        r1 = parse_group2_message("GOLD SELL NOW\n3665-3669\nSL 3672.00\nTP 3660 / 3652")
        self.assertEqual(r1["kind"], "SIGNAL")
        self.assertEqual(r1["signal"]["sl_price"], 3672.0)
        self.assertEqual(r1["signal"]["tp1_price"], 3660.0)
        self.assertEqual(r1["signal"]["tp2_price"], 3652.0)
        self.assertEqual(r1["signal"]["tp1_pips"], 70.0)
        self.assertEqual(r1["signal"]["tp2_pips"], 150.0)

        r2 = parse_group2_message("GOLD BUY NOW\n@3620-3624\nSL 3615.00\nTP 50 / 160 pips")
        self.assertEqual(r2["kind"], "SIGNAL")
        self.assertEqual(r2["signal"]["tp1_pips"], 50.0)
        self.assertEqual(r2["signal"]["tp2_pips"], 160.0)
        self.assertEqual(r2["signal"]["tp1_price"], 0.0)
        self.assertEqual(r2["signal"]["tp2_price"], 0.0)

        # Uncapped SL (secondary_max_sl_pips=0.0) keeps exact SL 3672.00 and forwards tp2_price=3652.00
        dispatched = []
        coord = MultiGroupCoordinator(
            state=load_copier_state(Path("/nonexistent/copier_state_test_g2.json")),
            dispatch_fn=lambda act, sig, src, mid, raw, sig_mode="FULL": dispatched.append((act, sig, src, sig_mode)),
            notify_fn=lambda msg: None,
            save_fn=lambda st: None,
            activity_fn=_idle_activity,
            paused_fn=lambda: False,
            now_fn=lambda: 1000.0,
            secondary_grace_sec=0.0,
            secondary_max_sl_pips=0.0,
        )
        route = await coord.handle_message(
            "secondary", "-1003606782474", "Gold Cartel Family", 901,
            "GOLD SELL NOW\n3665-3669\nSL 3672.00\nTP 3660 / 3652",
        )
        self.assertEqual(route, "OPEN_FULL")
        self.assertEqual(len(dispatched), 1)
        self.assertEqual(dispatched[0][1]["sl_price"], 3672.0)
        self.assertEqual(dispatched[0][1]["tp2_price"], 3652.0)

    async def test_group_be_phrasings_dispatch_set_be_for_owner(self):
        dispatched = []
        notifs = []
        activity = _idle_activity()
        activity["has_any_open_pos"] = True
        activity["has_tg_open_pos"] = True
        activity["has_unprotected_tg_pos"] = True
        state = _fresh_state()
        state["active_tg_owner"] = "primary"
        coord = MultiGroupCoordinator(
            state=state,
            dispatch_fn=lambda act, sig, src, mid, raw, sig_mode="FULL": dispatched.append((act, sig, src, sig_mode)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            now_fn=lambda: 2000.0,
        )
        for i, msg in enumerate(["Pasang BE dulu", "Set SL+", "Amankan profit"], start=1):
            r = await coord.handle_message("primary", "-1003506764454", "Group 1", 950 + i, msg)
            self.assertEqual(r, "MGMT_SET_BE")
        self.assertEqual(len(dispatched), 3)
        self.assertTrue(all(d[0] == "SET_BE" for d in dispatched))
        self.assertIn("SET BE + TP MARKET L1", notifs[-1])

    async def test_hold_and_cutloss_and_break_m1_cl_signal(self):
        from telegram_signal_parser import parse_management_command, parse_message

        # 1. "SAYA MASIH HOLD" -> HOLD, "Hold Dengan BE+" -> SET_BE
        self.assertEqual(parse_management_command("SAYA MASIH HOLD"), {"action": "HOLD", "sl_price": 0.0})
        self.assertEqual(parse_management_command("Hold dulu"), {"action": "HOLD", "sl_price": 0.0})
        self.assertEqual(parse_management_command("Hold Dengan BE+"), {"action": "SET_BE", "sl_price": 0.0})

        # 2. Signal with "(Break M1 CL)" must NOT be misread as CLOSE_ALL
        sig_msg = "XAUUSD BUY NOW\n@3721 - 3718\nSL 3715.00 (Break M1 CL)\nTake Profit : 100 PIPS\nTake Profit : 300 PIPS"
        self.assertIsNone(parse_management_command(sig_msg))
        res_sig = parse_message(sig_msg)
        self.assertEqual(res_sig["kind"], "SIGNAL")
        self.assertEqual(res_sig["signal"]["sl_price"], 3715.0)

        # 3. Cut loss variants -> CLOSE_ALL
        for cl_msg in ["CUT LOSS", "CL NOW", "CUT NOW", "CL"]:
            self.assertEqual(parse_management_command(cl_msg), {"action": "CLOSE_ALL", "sl_price": 0.0})

        # 4. Coordinator dispatches HOLD then CLOSE_ALL for active primary owner
        dispatched = []
        notifs = []
        activity = _idle_activity()
        activity["has_any_open_pos"] = True
        activity["has_tg_open_pos"] = True
        activity["has_unprotected_tg_pos"] = True
        state = _fresh_state()
        state["active_tg_owner"] = "primary"
        coord = MultiGroupCoordinator(
            state=state,
            dispatch_fn=lambda act, sig, src, mid, raw, sig_mode="FULL": dispatched.append((act, sig, src, sig_mode)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            now_fn=lambda: 3000.0,
        )
        r_hold = await coord.handle_message("primary", "-1003506764454", "Group 1", 960, "SAYA MASIH HOLD")
        self.assertEqual(r_hold, "MGMT_HOLD")
        self.assertEqual(dispatched[-1][0], "HOLD")
        self.assertIn("HOLD POSISI", notifs[-1])

        r_cl = await coord.handle_message("primary", "-1003506764454", "Group 1", 961, "CUT LOSS")
        self.assertEqual(r_cl, "MGMT_CLOSE_ALL")
        self.assertEqual(dispatched[-1][0], "CLOSE_ALL")

    async def test_group2_pips_progress_message_triggers_set_be_only_for_g2_owner(self):
        from telegram_signal_parser import parse_group2_message, parse_message

        # Group 2 pips progress messages -> SET_BE
        for txt in ["Hihuuuu\n\nInstan market gerak almost 50Pips", "Running +45 pips", "Sudah 60pips"]:
            res = parse_group2_message(txt)
            self.assertEqual(res["kind"], "MGMT")
            self.assertEqual(res["mgmt"], {"action": "SET_BE", "sl_price": 0.0})

        # Non-progress / SL / TP / recap messages -> must NOT trigger SET_BE
        for bad in ["SL 50 pips", "Target 100 pips", "Kena SL 40 pips", "Gerak 10 pips"]:
            res = parse_group2_message(bad)
            self.assertEqual(res["kind"], "NONE")

        # Group 1 must NOT be affected
        self.assertEqual(parse_message("Instan market gerak almost 50Pips")["kind"], "NONE")

        # Coordinator dispatches SET_BE when Group 2 is active owner
        dispatched = []
        notifs = []
        activity = _idle_activity()
        activity["has_any_open_pos"] = True
        activity["has_tg_open_pos"] = True
        activity["has_unprotected_tg_pos"] = True
        state = _fresh_state()
        state["active_tg_owner"] = "secondary"
        coord = MultiGroupCoordinator(
            state=state,
            dispatch_fn=lambda act, sig, src, mid, raw, sig_mode="FULL": dispatched.append((act, sig, src, sig_mode)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            now_fn=lambda: 4000.0,
        )
        r = await coord.handle_message(
            "secondary", "-1003606782474", "Gold Cartel Family", 14166, "Hihuuuu\n\nInstan market gerak almost 50Pips"
        )
        self.assertEqual(r, "MGMT_SET_BE")
        self.assertEqual(dispatched[-1][0], "SET_BE")

    async def test_pure_ea_be_and_same_direction_lock_for_group1_and_group2(self):
        dispatched = []
        notifs = []
        activity = _idle_activity()
        activity["has_any_open_pos"] = True
        activity["has_ea_open_pos"] = True
        activity["has_unprotected_ea_pos"] = True
        activity["active_directions"] = ["BUY"]
        now_box = [80000.0]

        coord = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.0,
            conflict_window_sec=180.0,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            now_fn=lambda: now_box[0],
        )

        # 1. Pure EA BUY is NOT BE+ yet -> BOTH Group 1 (even BUY) and Group 2 must be blocked
        r_g1_unprot = await coord.handle_message("primary", "-1003506764454", "Group 1", 901, "GOLD BUY NOW")
        self.assertEqual(r_g1_unprot, "SKIP_G1_EA_UNPROTECTED_ACTIVE")
        r_g2_unprot = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 902, "Gold Buy Now✅")
        self.assertEqual(r_g2_unprot, "SKIP_G2_EA_ACTIVE_ENTRY")
        self.assertEqual(len(dispatched), 0)

        # 2. Pure EA BUY is now BE+ protected -> opposite direction (SELL) STILL blocked
        activity["has_unprotected_ea_pos"] = False
        r_g1_opp = await coord.handle_message("primary", "-1003506764454", "Group 1", 903, "GOLD SELL NOW")
        self.assertEqual(r_g1_opp, "SKIP_G1_OPPOSITE_DIR_ACTIVE")
        r_g2_opp = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 904, "Gold Sell Now✅")
        self.assertEqual(r_g2_opp, "SKIP_G2_OPPOSITE_DIR_ACTIVE")
        self.assertEqual(len(dispatched), 0)

        # 3. Pure EA BUY is BE+ protected -> same direction (BUY) ALLOWED for Group 2 if Group 1 silent
        r_g2_same = await coord.handle_message("secondary", "-1003606782474", "Gold Cartel Family", 905, "Gold Buy Now✅")
        self.assertEqual(r_g2_same, "INSTANT")
        self.assertEqual(len(dispatched), 1)
        self.assertEqual(dispatched[-1][0][1]["direction"], "BUY")

        # 4. Also check Group 1 same direction allowed after BE+ on Pure EA (fresh coordinator)
        dispatched2 = []
        coord2 = MultiGroupCoordinator(
            _fresh_state(),
            secondary_grace_sec=0.0,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched2.append((a, kw)),
            notify_fn=lambda msg: None,
            save_fn=lambda st: None,
            now_fn=lambda: 81000.0,
        )
        r_g1_same = await coord2.handle_message("primary", "-1003506764454", "Group 1", 906, "GOLD BUY NOW")
        self.assertEqual(r_g1_same, "INSTANT")
        self.assertEqual(len(dispatched2), 1)
        self.assertEqual(dispatched2[-1][0][1]["direction"], "BUY")

    async def test_pending_limit_opposite_dir_blocked_and_owner_resets_and_3limit_notif(self):
        dispatched = []
        notifs = []
        state = _fresh_state()
        state["active_tg_owner"] = "secondary"
        state["active_tg_owner_utc"] = 90000.0
        activity = {
            "telemetry_ok": True,
            "has_any_open_pos": False,
            "has_tg_open_pos": False,
            "has_tg_pending_orders": False,
            "has_unprotected_tg_pos": False,
            "has_ea_open_pos": False,
            "has_unprotected_ea_pos": False,
            "has_unprotected_any_pos": False,
            "active_directions": [],
            "pending_directions": [],
            "has_pending_cmd": False,
            "open_count": 0,
            "bid": 4000.0,
            "ask": 4000.2,
        }
        coord = MultiGroupCoordinator(
            state,
            secondary_grace_sec=0.0,
            activity_fn=lambda: activity,
            paused_fn=lambda: False,
            dispatch_fn=lambda *a, **kw: dispatched.append((a, kw)),
            notify_fn=lambda msg: notifs.append(msg),
            save_fn=lambda st: None,
            now_fn=lambda: 90120.0,
        )
        # Stale owner "secondary" should auto-clear when no TG pos & no pending orders exist
        r_mgmt_cleared = await coord.handle_message("primary", "-1003506764454", "Group 1", 910, "Set BE")
        self.assertEqual(r_mgmt_cleared, "SKIP_MGMT_NO_TG_POS")
        self.assertEqual(state["active_tg_owner"], "")

        # Opposite pending limit order (BUY LIMIT) blocks Group 1 SELL NOW
        activity["has_tg_pending_orders"] = True
        activity["pending_directions"] = ["BUY"]
        activity["active_directions"] = ["BUY"]
        r_opp_pend = await coord.handle_message("primary", "-1003506764454", "Group 1", 911, "GOLD SELL NOW")
        self.assertEqual(r_opp_pend, "SKIP_G1_OPPOSITE_DIR_ACTIVE")
        self.assertEqual(len(dispatched), 0)

        # Verify 3-Limit GTC notification text matches EA execution
        sig_3lim = {
            "direction": "BUY",
            "zone_low": 4000.0,
            "zone_high": 4005.0,
            "sl_price": 3995.0,
            "tp1_pips": 60.0,
            "tp2_pips": 100.0,
        }
        lim_txt = format_signal_notification("LIMIT", sig_3lim, "Group 1", "primary")
        self.assertIn("3 Limit Zona", lim_txt)
        self.assertIn("L1 @<b>4004.70</b> | L2 @<b>4002.50</b> | L3 @<b>4000.30</b> (GTC)", lim_txt)
        full_txt = format_signal_notification("OPEN_FULL", sig_3lim, "Group 1", "primary")
        self.assertIn("1 MKT + 3 LIMIT", full_txt)
        self.assertIn("L2 @<b>4004.70</b> | L3 @<b>4002.50</b> | L4 @<b>4000.30</b> (GTC)", full_txt)


if __name__ == "__main__":
    unittest.main(verbosity=2)
