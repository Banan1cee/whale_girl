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

    # 微信界面检查单次可达 20 秒，还可能等待登录维护，和控制台使用相同的总等待时间。
    client = _runtime_client(timeout=40)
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
    error = None
    try:
        login = client.request("login-status")
    except ControlError as exc:
        error = exc.code
        login = {"reason": error}
    record("login-probe", login.get("status") in {
        "awaiting_login", "awaiting_scan", "awaiting_phone", "logged_in", "verification_required",
    }, status=login.get("status"), reason=login.get("reason"))
    if require_login:
        record("logged-in", login.get("status") == "logged_in")
    if require_qr and error:
        record("login-qr", False, reason="login_probe_failed")
    elif require_qr:
        try:
            qr = client.request("login-qr")
            png = base64.b64decode(qr.get("data", ""), validate=True)
            if qr.get("mime") != "image/png" or not png.startswith(b"\x89PNG\r\n\x1a\n"):
                error = "invalid_qr"
        except ControlError as exc:
            error = exc.code
        except (ValueError, TypeError):
            error = "invalid_qr"
        # 断网时也要保留已完成的检查和登录诊断，不输出二维码或异常正文。
        record("login-qr", error is None, **({"reason": error} if error else {}))
    result = {"ok": all(item["ok"] for item in checks), "checks": checks, "bodyLogged": False}
    if error:
        result["error"] = error
    return result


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
