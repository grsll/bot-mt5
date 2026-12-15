#!/usr/bin/env python3
"""Interactive 1-time setup wizard for Telethon Userbot (VVIP Signal Copier)."""

import asyncio
import os
from pathlib import Path
from telethon import TelegramClient

ENV_PATH = Path("/root/vps-hub/.env")
SESSION_PATH = Path("/opt/quant_stack_v6/data/tg_userbot")


def upsert_env(key: str, val: str):
    lines = ENV_PATH.read_text(encoding="utf-8").splitlines() if ENV_PATH.exists() else []
    out = []
    found = False
    for l in lines:
        if l.strip().startswith(f"{key}="):
            out.append(f'{key}="{val}"')
            found = True
        else:
            out.append(l)
    if not found:
        out.append(f'{key}="{val}"')
    ENV_PATH.write_text("\n".join(out) + "\n", encoding="utf-8")


async def run_setup():
    print("=== SETUP TELEGRAM USERBOT SIGNAL COPIER ===")
    print("Dapatkan API ID & API Hash gratis di: https://my.telegram.org -> API development tools\n")
    api_id = int(input("Masukkan TG_API_ID (angka): ").strip())
    api_hash = input("Masukkan TG_API_HASH: ").strip()
    channel_kw = input("Kata kunci nama channel [default: VVIP ROOM IKYY]: ").strip() or "VVIP ROOM IKYY"

    upsert_env("TG_API_ID", str(api_id))
    upsert_env("TG_API_HASH", api_hash)
    upsert_env("TG_SOURCE_CHANNELS", channel_kw)

    SESSION_PATH.parent.mkdir(parents=True, exist_ok=True)
    client = TelegramClient(str(SESSION_PATH), api_id, api_hash)
    await client.start()
    me = await client.get_me()
    print(f"\nLogin BERHASIL sebagai: {me.first_name} (@{me.username})")

    print("\nChannel/Grup yang cocok dengan kata kunci:")
    async for d in client.iter_dialogs():
        if channel_kw.lower() in (d.name or "").lower():
            print(f"  - {d.name} (id={d.id})")
    await client.disconnect()
    print("\nSelesai! Sekarang jalankan:")
    print("  systemctl enable --now quant-v6-tg-copier.service")


if __name__ == "__main__":
    asyncio.run(run_setup())
