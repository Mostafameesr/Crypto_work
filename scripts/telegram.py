#!/usr/bin/env python3
"""Send only verified build deliverables to the configured private Telegram chat."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

OUTPUTS = (
    "Crypto-Owner-debug.apk", "Crypto-Receiver-debug.apk",
    "Crypto-Owner-tests.apk", "Crypto-Receiver-tests.apk",
    "SHA256SUMS", "TEST-RESULTS.txt",
)
CHUNK = 45 * 1024 * 1024


def main():
    token = os.environ.get("TELEGRAM_BOT_TOKEN", "")
    chat = os.environ.get("TELEGRAM_CHAT_ID", "")
    if not re.fullmatch(r"\d{5,20}:[A-Za-z0-9_-]{20,120}", token) or not re.fullmatch(r"[1-9]\d{3,18}", chat):
        raise ValueError("Set the bot token and positive private chat ID.")

    def api(method, *fields):
        proc = subprocess.run(
            ["curl", "--proto", "=https", "--connect-timeout", "20", "--max-time", "180",
             "--silent", "--fail", "--request", "POST", f"https://api.telegram.org/bot{token}/{method}", *fields],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False, timeout=190,
        )
        if proc.returncode:
            raise ValueError("Telegram did not confirm the request. Check the bot and private chat.")
        try:
            reply = json.loads(proc.stdout)
            if reply.get("ok") is True and isinstance(reply.get("result"), dict):
                return reply["result"]
        except (ValueError, AttributeError):
            pass
        raise ValueError("Telegram did not confirm the request.")

    def check_destination(data):
        if data.get("type") != "private" or str(data.get("id")) != chat:
            raise ValueError("Delivery refused: destination is not the configured private chat.")

    check_destination(api("getChat", "--data-urlencode", f"chat_id={chat}"))
    if len(sys.argv) == 2 and sys.argv[1] == "check":
        print("Private Telegram destination verified.")
        return
    if len(sys.argv) != 3 or sys.argv[1] != "send":
        raise ValueError("Use telegram.py check or telegram.py send DIRECTORY.")

    directory = Path(sys.argv[2])
    for name in OUTPUTS:
        p = directory / name
        if p.is_symlink() or not p.is_file() or p.stat().st_size == 0:
            raise ValueError(f"Missing or invalid deliverable: {name}")

    def send(path, caption):
        reply = api(
            "sendDocument", "--form-string", f"chat_id={chat}", "--form",
            f"document=@{path}", "--form-string", f"caption={caption}",
        )
        check_destination(reply.get("chat") or {})
        if not isinstance(reply.get("message_id"), int):
            raise ValueError("Telegram did not provide a delivery receipt.")

    with TemporaryDirectory(prefix="crypto-telegram-") as tmp:
        for name in OUTPUTS:
            path = directory / name
            if path.stat().st_size <= CHUNK:
                send(path, name)
                continue
            total = (path.stat().st_size + CHUNK - 1) // CHUNK
            with path.open("rb") as source:
                for part in range(1, total + 1):
                    chunk = Path(tmp) / f"{name}.part-{part:03d}"
                    chunk.write_bytes(source.read(CHUNK))
                    send(chunk, f"{name}: part {part}/{total}. Concatenate parts in numeric order, then verify SHA-256.")
                    chunk.unlink()
    print("Telegram confirmed all private deliveries.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.TimeoutExpired) as problem:
        # Do not print process arguments, provider response bodies, or the bot token.
        if isinstance(problem, ValueError):
            print(str(problem), file=sys.stderr)
        else:
            print("Private Telegram transfer failed or timed out.", file=sys.stderr)
        raise SystemExit(1)
