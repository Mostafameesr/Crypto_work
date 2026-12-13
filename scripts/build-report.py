#!/usr/bin/env python3
"""Generate private release metadata; never publish stdout or runner logs."""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def signing_certificates(aapt2, apk):
    apksigner = Path(aapt2).with_name("apksigner")
    output = subprocess.check_output(
        [str(apksigner), "verify", "--print-certs", str(apk)], text=True, timeout=45
    )
    values = re.findall(r"^(?:Signer #\d+|V\d+(?:\.\d+)? Signer:) certificate SHA-256 digest:\s*([a-fA-F0-9:]+)\s*$", output, re.M)
    normalized = [value.replace(":", "").lower() for value in values]
    if not normalized or not all(re.fullmatch(r"[a-f0-9]{64}", value) for value in normalized):
        raise ValueError("Invalid APK signing certificate fingerprint.")
    return sorted(set(normalized))


def make_report(directory, source_sha, started, owner_count, receiver_count, aapt2):
    if not re.fullmatch(r"[a-f0-9]{40}", source_sha):
        raise ValueError("invalid revision")
    run_id, attempt = (os.environ[key] for key in ("GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT"))
    if not run_id.isdigit() or not attempt.isdigit():
        raise ValueError("invalid run ID")
    optimized = (directory / "Crypto-Public-preview.apk").is_file()
    filenames = ("Crypto-Owner-preview.apk", "Crypto-Receiver-preview.apk", "Crypto-Public-preview.apk") if optimized else (
        "Crypto-Owner-debug.apk", "Crypto-Receiver-debug.apk",
    )
    inventory = {}
    for filename in filenames:
        apk = directory / filename
        out = subprocess.check_output([aapt2, "dump", "badging", str(apk)], text=True, timeout=25)
        fields = dict(re.findall(r"(\w+)='([^']*)'", next(x for x in out.splitlines() if x.startswith("package:"))))
        with apk.open("rb") as source:
            inventory[filename] = {
                "bytes": apk.stat().st_size, "sha256": hashlib.file_digest(source, "sha256").hexdigest(),
                "package": fields["name"], "version_name": fields.get("versionName", ""),
                "version_code": fields.get("versionCode", ""),
                "signing_cert_sha256": signing_certificates(aapt2, apk),
            }
    ended = datetime.now(timezone.utc).replace(microsecond=0)
    return {
        "schema": 1, "channel": "preview" if optimized else "debug", "source_branch": os.environ.get("SOURCE_BRANCH", "main"),
        "source_sha": source_sha, "started_utc": started, "ended_utc": ended.isoformat(),
        "duration_seconds": max(0, int((ended - datetime.fromisoformat(started)).total_seconds())),
        "run_id": int(run_id), "run_attempt": int(attempt),
        "emulator": "Android 17 / x86_64", "apk_abis": ["arm64-v8a", "x86_64"],
        "checks": ["Rust protocol", "isolated Worker/D1", "Crypto v2 and Go/Rust wire compatibility", "Android lint", "debug unit tests",
                   "APK IDs, signatures and alignment", "Android instrumentation"],
        "android_tests": {"owner": int(owner_count), "receiver": int(receiver_count)},
        "apks": inventory,
    }


if __name__ == "__main__":
    dest = Path(sys.argv[1])
    (dest / "BUILD-DETAILS.json").write_text(
        json.dumps(make_report(dest, *sys.argv[2:]), indent=2) + "\n", encoding="utf-8"
    )
