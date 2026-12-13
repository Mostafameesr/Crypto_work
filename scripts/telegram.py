#!/usr/bin/env python3
"""Send only verified build deliverables to the configured private Telegram chat."""
from datetime import datetime, timezone
import hashlib
from html import escape
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
from zoneinfo import ZoneInfo

REPORTS = (
    "TEST-RESULTS.txt", "BUILD-DETAILS.json", "SHA256SUMS",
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
    optimized = (directory / "Crypto-Public-preview.apk").is_file()
    channel = "preview" if optimized else "debug"
    roles = ("المالك", "المستلم", "العامة") if optimized else ("المالك", "المستلم")
    names = ("Owner", "Receiver", "Public") if optimized else ("Owner", "Receiver")
    OUTPUTS = tuple(f"Crypto-{role}-{channel}.apk" for role in names) + REPORTS
    for name in OUTPUTS:
        p = directory / name
        if p.is_symlink() or not p.is_file() or p.stat().st_size == 0:
            raise ValueError(f"Missing or invalid deliverable: {name}")

    inventory = {}
    for line in (directory / "SHA256SUMS").read_text(encoding="ascii").splitlines():
        digest, separator, name = line.partition("  ")
        name = name.removeprefix("./")
        if not separator or name in inventory or name not in OUTPUTS[:-1] or not re.fullmatch("[a-f0-9]{64}", digest):
            raise ValueError("Invalid build checksum manifest.")
        inventory[name] = digest
    if set(inventory) != set(OUTPUTS) - {"SHA256SUMS"}:
        raise ValueError("Incomplete build checksum manifest.")
    for name, expected in inventory.items():
        with (directory / name).open("rb") as data:
            if hashlib.file_digest(data, "sha256").hexdigest() != expected:
                raise ValueError("Build checksum verification failed.")
    meta = json.loads((directory / "BUILD-DETAILS.json").read_text(encoding="utf-8"))
    if meta.get("schema") != 1 or meta.get("channel") != channel:
        raise ValueError("Invalid private build report.")
    label = f"#{int(meta['run_id'])} · محاولة {int(meta['run_attempt'])}"
    link = f"https://github.com/Mostafameesr/Crypto_work/actions/runs/{int(meta['run_id'])}"
    when = datetime.fromisoformat(meta["ended_utc"])
    cairo = when.astimezone(ZoneInfo("Africa/Cairo")).strftime("%Y-%m-%d · %H:%M:%S %Z")
    utc = when.astimezone(timezone.utc).strftime("%H:%M:%S UTC")
    time_line = f"<b>🕒 القاهرة:</b> {escape(cairo)}  |  {escape(utc)}"
    who = meta["android_tests"]
    elapsed = int(meta["duration_seconds"])
    totals = sum((directory / name).stat().st_size for name in OUTPUTS)
    apps = []
    for role, name in zip(roles, OUTPUTS):
        item = meta["apks"][name]
        if item["sha256"] != inventory[name] or item["bytes"] != (directory / name).stat().st_size:
            raise ValueError("Private build report does not match the APKs.")
        version = escape(str(item["version_name"])[:60])
        vcode = escape(str(item["version_code"])[:30])
        certificates = item.get("signing_cert_sha256", [])
        if not certificates or any(not re.fullmatch(r"[a-f0-9]{64}", x) for x in certificates):
            raise ValueError("Invalid APK signing certificate fingerprint.")
        print_hint = "، ".join(f"<code>{value[:12]}\u2026</code>" for value in certificates[:3])
        apps.append(f"• <b>{role}</b>  {version} ({vcode}) · {item['bytes'] / 1048576:.2f} MiB")
        apps.append(f"  بصمة شهادة التوقيع: {print_hint}")

    def report(status):
        return "\n".join([
            "<b>🔐 Crypto Android | بناء خاص</b>", "",
            f"<b>{status}</b> · {escape(label)}", time_line,
            f"<b>⏱ مدة البناء:</b> {elapsed // 60} د {elapsed % 60} ث",
            f"<b>🌿 الفرع:</b> <code>{escape(meta['source_branch'])}</code>",
            f"<b>🔖 النسخة:</b> <code>{escape(meta['source_sha'])}</code>", "",
            f"<b>📦 الحزم · {channel.upper()}</b>", *apps,
            "المالك والعامة لهما نفس الحزمة وتوقيعان مختلفان. لا تحذف نسخة المالك. لا تُفعّل خادم الإنتاج على نسخة اختبار مؤقتة." if optimized else "",
            "• ARM64 و x86_64 · البصمات الكاملة في ملف التقرير. لا تستبدل بها النسخة الرسمية الموقّعة.", "",
            f"<b>🧪 اختبار Android 17:</b> {int(who['owner'])} للمالك و{int(who['receiver'])} للمستلم.",
            "<b>✅ التحقق:</b> الأصناف والتوقيع والمحاذاة وSHA-256 وخادم D1 التجريبي المحلي.", "",
            f"<b>📎 الناتج:</b> {len(OUTPUTS)} ملفات أصلية · {totals / 1048576:.2f} MiB، في الردود على هذه الرسالة.",
            f"<a href=\"{link}\">فتح صفحة التشغيل</a>",
        ])

    def receipt(reply):
        check_destination(reply.get("chat") or {})
        ident = reply.get("message_id")
        if not isinstance(ident, int) or ident <= 0:
            raise ValueError("Telegram did not provide a delivery receipt.")
        return ident

    def message(text, identifier=None):
        params = [
            "--data-urlencode", f"chat_id={chat}",
            "--data-urlencode", f"text={text}", "--data-urlencode", "parse_mode=HTML",
            "--data-urlencode", 'link_preview_options={"is_disabled":true}',
        ]
        method = "sendMessage"
        if identifier is not None:
            method = "editMessageText"
            params += ["--data-urlencode", f"message_id={identifier}"]
        return receipt(api(method, *params))

    anchor = message(report("جارٍ إرفاق الملفات"))

    def send(path, caption):
        reply = api(
            "sendDocument", "--form-string", f"chat_id={chat}", "--form",
            f"document=@{path}", "--form-string", f"caption={caption}",
            "--form-string", "reply_parameters=" + json.dumps({"message_id": anchor}),
            "--form-string", "disable_notification=true",
        )
        receipt(reply)
        document = reply.get("document") or {}
        if document.get("file_name") != path.name:
            raise ValueError("Telegram confirmed a different filename.")
        if document.get("file_size") not in (None, path.stat().st_size):
            raise ValueError("Telegram confirmed a different file size.")

    try:
        with TemporaryDirectory(prefix="crypto-telegram-") as tmp:
            for index, name in enumerate(OUTPUTS, 1):
                path = directory / name
                caption = f"{index}/{len(OUTPUTS)} · {name} · {path.stat().st_size / 1048576:.2f} MiB"
                if path.stat().st_size <= CHUNK:
                    send(path, caption)
                    continue
                total = (path.stat().st_size + CHUNK - 1) // CHUNK
                with path.open("rb") as source:
                    for part in range(1, total + 1):
                        chunk = Path(tmp) / f"{name}.part-{part:03d}"
                        chunk.write_bytes(source.read(CHUNK))
                        send(chunk, f"{caption} · جزء {part}/{total}. اجمع الأجزاء بالترتيب ثم افحص SHA-256.")
                        chunk.unlink()
    except (OSError, ValueError, subprocess.TimeoutExpired):
        try:
            message(report("⚠️ الإرسال لم يكتمل"), anchor)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            pass
        raise
    message(report("✅ وصل الناتج كاملاً"), anchor)
    print("Telegram confirmed all private deliveries.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as problem:
        # Do not print process arguments, provider response bodies, or the bot token.
        if isinstance(problem, ValueError) and not isinstance(problem, json.JSONDecodeError):
            print(str(problem), file=sys.stderr)
        else:
            print("Private Telegram transfer failed or timed out.", file=sys.stderr)
        raise SystemExit(1)
