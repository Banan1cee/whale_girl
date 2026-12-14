#!/usr/bin/env python3
"""Read-only deployment checks shared by Docker and native Linux installs."""

import argparse
import base64
import json
import sys
import urllib.error
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from bridge_linux.cli import _runtime_client
from bridge_linux.runtime_control import ControlError
from bridge_linux.version_gate import check_client_version


def verify(expect_profile=None, require_qr=False, require_login=False):
    checks = []

    def record(name, ok, **details):
        checks.append({"name": name, "ok": bool(ok), **details})

    client = _runtime_client(timeout=15)
    status = client.request("diagnostics")
    record("runtime", status.get("overall") == "running", profile=status.get("profile"))
    if expect_profile:
        record("profile", status.get("profile") == expect_profile)
    session = status.get("session", {})
    record("wechat", session.get("wechat") in {"running", "attached"})
    if session.get("backend") == "xvfb":
        record("audio", session.get("components", {}).get("audio") == "running")
    record("display", status.get("environment", {}).get("checks", {}).get("display", {}).get("ok"))
    record("dbus", status.get("environment", {}).get("checks", {}).get("dbus", {}).get("ok"))
    info = check_client_version()
    record("wechat-version", True, version=info.version)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    endpoints = [("console", status["ports"]["web"])] if status.get("webEnabled") else []
    for name, port in endpoints:
        with opener.open(f"http://127.0.0.1:{port}/", timeout=8) as response:
            record(name, response.status == 200)
    if status.get("browserDesktop"):
        try:
            opener.open(f"http://127.0.0.1:{status['ports']['stream']}/", timeout=8)
            record("desktop-auth", False, reason="unauthenticated_access")
        except urllib.error.HTTPError as exc:
            record("desktop-auth", exc.code == 401)
        stream = status.get("components", {}).get("stream", {})
        record("desktop-process", stream.get("running"))
    login = client.request("login-status")
    record("login-probe", login.get("status") in {
        "awaiting_login", "awaiting_scan", "awaiting_phone", "logged_in", "verification_required",
    }, status=login.get("status"), reason=login.get("reason"))
    if require_login:
        record("logged-in", login.get("status") == "logged_in")
    if require_qr:
        qr = client.request("login-qr")
        png = base64.b64decode(qr.get("data", ""), validate=True)
        record("login-qr", qr.get("mime") == "image/png" and png.startswith(b"\x89PNG\r\n\x1a\n"))
    return {"ok": all(item["ok"] for item in checks), "checks": checks, "bodyLogged": False}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--expect-profile", choices=("desktop", "server-headless", "server-browser"))
    parser.add_argument("--require-qr", action="store_true")
    parser.add_argument("--require-login", action="store_true")
    args = parser.parse_args()
    try:
        result = verify(args.expect_profile, args.require_qr, args.require_login)
    except (ControlError, OSError, ValueError, RuntimeError) as exc:
        result = {"ok": False, "error": getattr(exc, "code", type(exc).__name__)}
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
