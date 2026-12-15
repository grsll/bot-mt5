#!/usr/bin/env python3
"""
Fetch last N days (default 30) of messages from configured TG_SOURCE_CHANNELS
and save as JSONL for parser analysis & benchmarking.
"""
import asyncio
import json
import os
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path
from telethon import TelegramClient

ENV_PATH = Path("/root/vps-hub/.env")
SESSION_PATH = Path("/opt/quant_stack_v6/data/tg_userbot")
OUT_PATH = Path("/opt/quant_stack_v6/data/tg_history_30d.jsonl")
DAYS = int(sys.argv[1]) if len(sys.argv) > 1 else 30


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


async def main():
    load_env(ENV_PATH)
    api_id = int(os.environ.get("TG_API_ID", "0") or "0")
    api_hash = os.environ.get("TG_API_HASH", "").strip()
    source_filter_raw = os.environ.get("TG_SOURCE_CHANNELS", "").strip()
    raw_filters = [f.strip() for f in source_filter_raw.split(",") if f.strip()]
    numeric_ids = {int(f) for f in raw_filters if f.lstrip("-").isdigit()}
    title_filters = [f.lower() for f in raw_filters if not f.lstrip("-").isdigit()]

    client = TelegramClient(str(SESSION_PATH), api_id, api_hash)
    await client.connect()
    if not await client.is_user_authorized():
        print("ERROR: session not authorized", file=sys.stderr)
        sys.exit(1)

    cutoff = datetime.now(timezone.utc) - timedelta(days=DAYS)
    targets = []
    async for dialog in client.iter_dialogs():
        cid = dialog.id
        title = dialog.name or ""
        if (cid in numeric_ids) or (title_filters and any(f in title.lower() for f in title_filters)):
            targets.append((dialog.entity, cid, title))

    print(f"Matched {len(targets)} target chat(s): {[(cid, t) for _, cid, t in targets]}", flush=True)

    rows = []
    for entity, cid, title in targets:
        count = 0
        async for msg in client.iter_messages(entity, offset_date=None):
            if msg.date and msg.date < cutoff:
                break
            text = (msg.raw_text or "").strip()
            if not text:
                continue
            rows.append({
                "chat_id": cid,
                "chat_title": title,
                "id": msg.id,
                "date": msg.date.isoformat() if msg.date else "",
                "edit_date": msg.edit_date.isoformat() if msg.edit_date else None,
                "reply_to_msg_id": msg.reply_to.reply_to_msg_id if msg.reply_to else None,
                "sender_id": msg.sender_id,
                "has_media": bool(msg.media),
                "text": text,
            })
            count += 1
        print(f"Fetched {count} text messages from [{title}] ({cid}) since {cutoff.date()}", flush=True)

    # Sort chronologically (oldest -> newest)
    rows.sort(key=lambda r: (r["date"], r["id"]))
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with OUT_PATH.open("w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    print(f"Saved {len(rows)} messages to {OUT_PATH}", flush=True)
    await client.disconnect()


if __name__ == "__main__":
    asyncio.run(main())
