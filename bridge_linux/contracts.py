"""Linux runtime profile contract and configuration normalization."""

from __future__ import annotations

import copy
import json
import os
import re
from pathlib import Path
from typing import Any, Mapping

SCHEMA_VERSION = 1
PROFILES = ("desktop", "server-headless", "server-browser")
SESSIONS = ("host-x11", "xvfb")
WECHAT_MODES = ("attached", "managed")


class ProfileError(ValueError):
    """A stable configuration error safe to expose to CLI and Web clients."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def _profile_defaults(profile: str) -> dict[str, Any]:
    if profile == "desktop":
        return {
            "profile": profile,
            "session": "host-x11",
            "wechat": {"mode": "attached", "executable": "/usr/bin/wechat"},
            "web": {"enabled": False},
            "browserDesktop": False,
        }
    if profile == "server-headless":
        return {
            "profile": profile,
            "session": "xvfb",
            "wechat": {"mode": "managed", "executable": "/usr/bin/wechat"},
            "web": {"enabled": True},
            "browserDesktop": False,
        }
    if profile == "server-browser":
        return {
            "profile": profile,
            "session": "xvfb",
            "wechat": {"mode": "managed", "executable": "/usr/bin/wechat"},
            "web": {"enabled": True},
            "browserDesktop": True,
        }
    raise ProfileError("profile_invalid", "Unknown Linux profile")


def default_linux_config(profile: str = "desktop") -> dict[str, Any]:
    base = _profile_defaults(profile)
    base.update({
        "schemaVersion": SCHEMA_VERSION,
        "control": {
            "transport": "unix",
            "socket": "$XDG_RUNTIME_DIR/whale-girl/runtime.sock",
            "tokenFile": "$XDG_RUNTIME_DIR/whale-girl/runtime.token",
        },
        "desktop": {
            "closeAction": "keep-running",
            "autoStart": False,
        },
        "ports": {
            "kernel": 8787,
            "web": 8788,
            "stream": 3001,
        },
        "stream": {
            "manager": "systemd",
        },
        "sessionOptions": {
            "display": "",
            "screen": "1440x900x24",
            "windowManager": "openbox",
            "audio": "auto",
        },
        "restart": {
            "maxAttempts": 3,
            "windowSeconds": 600,
            "initialBackoffSeconds": 1,
            "maxBackoffSeconds": 30,
            "stableAfterSeconds": 60,
        },
    })
    return base


def _as_object(value: Any, field: str) -> dict[str, Any]:
    if value is None:
        return {}
    if not isinstance(value, dict):
        raise ProfileError("config_invalid", f"{field} must be an object")
    return value


def _bool(value: Any, field: str) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        normalized = value.strip().lower()
        if normalized in {"1", "true", "yes", "on"}:
            return True
        if normalized in {"0", "false", "no", "off"}:
            return False
    raise ProfileError("config_invalid", f"{field} must be a boolean")


def _port(value: Any, field: str) -> int:
    try:
        port = int(value)
    except (TypeError, ValueError) as exc:
        raise ProfileError("config_invalid", f"{field} must be a port") from exc
    if not 1 <= port <= 65535:
        raise ProfileError("config_invalid", f"{field} is out of range")
    return port


def _merge(base: dict[str, Any], override: Mapping[str, Any]) -> dict[str, Any]:
    for key, value in override.items():
        if isinstance(value, Mapping) and isinstance(base.get(key), dict):
            _merge(base[key], value)
        else:
            base[key] = copy.deepcopy(value)
    return base


def _env_profile(environ: Mapping[str, str]) -> str:
    return str(environ.get("WHALE_LINUX_PROFILE") or "").strip().lower()


def recommend_profile(environ: Mapping[str, str] | None = None) -> str:
    env = os.environ if environ is None else environ
    explicit = _env_profile(env)
    if explicit:
        return validate_linux_config(
            {"profile": explicit},
            environ=env,
        )["profile"]
    has_x11 = bool(str(env.get("DISPLAY") or "").strip())
    has_wayland = bool(str(env.get("WAYLAND_DISPLAY") or "").strip())
    has_dbus = bool(str(env.get("DBUS_SESSION_BUS_ADDRESS") or "").strip())
    return "desktop" if (has_x11 or has_wayland) and has_dbus else "server-headless"


def validate_linux_config(
    linux: Mapping[str, Any] | None,
    *,
    environ: Mapping[str, str] | None = None,
) -> dict[str, Any]:
    """Return a complete, immutable copy of the effective Linux config."""
    env = os.environ if environ is None else environ
    source = _as_object(dict(linux or {}), "linux")
    profile = str(env.get("WHALE_LINUX_PROFILE") or source.get("profile") or "").strip().lower()
    if not profile:
        profile = recommend_profile(env)
    if profile not in PROFILES:
        raise ProfileError("profile_invalid", "profile must be desktop, server-headless, or server-browser")

    result = _merge(default_linux_config(profile), source)
    result["schemaVersion"] = SCHEMA_VERSION
    result["profile"] = profile
    wechat = _as_object(result.get("wechat"), "linux.wechat")
    web = _as_object(result.get("web"), "linux.web")
    control = _as_object(result.get("control"), "linux.control")
    desktop = _as_object(result.get("desktop"), "linux.desktop")
    ports = _as_object(result.get("ports"), "linux.ports")
    options = _as_object(result.get("sessionOptions"), "linux.sessionOptions")
    restart = _as_object(result.get("restart"), "linux.restart")
    stream = _as_object(result.get("stream"), "linux.stream")

    session = str(env.get("WHALE_LINUX_SESSION") or result.get("session") or "").strip().lower()
    mode = str(env.get("WHALE_WECHAT_MODE") or wechat.get("mode") or "").strip().lower()
    if session not in SESSIONS:
        raise ProfileError("session_invalid", "session must be host-x11 or xvfb")
    if mode not in WECHAT_MODES:
        raise ProfileError("wechat_mode_invalid", "wechat mode must be attached or managed")
    if profile != "desktop" and session != "xvfb":
        raise ProfileError("profile_conflict", "server profiles require an xvfb session")
    if session == "xvfb" and mode != "managed":
        raise ProfileError("profile_conflict", "xvfb sessions require managed WeChat")
    if profile == "desktop" and session == "xvfb" and mode == "attached":
        raise ProfileError("profile_conflict", "an isolated desktop requires managed WeChat")

    executable = str(env.get("WHALE_WECHAT_EXECUTABLE") or wechat.get("executable") or "").strip()
    if not executable:
        executable = "/usr/bin/wechat"
    browser = result.get("browserDesktop", False)
    if "WHALE_LINUX_BROWSER_DESKTOP" in env:
        browser = _bool(env["WHALE_LINUX_BROWSER_DESKTOP"], "WHALE_LINUX_BROWSER_DESKTOP")
    elif not isinstance(browser, bool):
        browser = _bool(browser, "linux.browserDesktop")
    if browser and session != "xvfb":
        raise ProfileError("profile_conflict", "browserDesktop requires an isolated xvfb session")
    if profile == "server-headless" and browser:
        raise ProfileError("profile_conflict", "server-headless cannot enable browserDesktop")
    if profile == "server-browser" and not browser:
        raise ProfileError("profile_conflict", "server-browser requires browserDesktop")

    web_enabled = web.get("enabled", profile != "desktop")
    if "WHALE_LINUX_WEB" in env:
        web_enabled = _bool(env["WHALE_LINUX_WEB"], "WHALE_LINUX_WEB")
    elif not isinstance(web_enabled, bool):
        web_enabled = _bool(web_enabled, "linux.web.enabled")
    if profile != "desktop" and not web_enabled:
        raise ProfileError("profile_conflict", "server profiles require the Web console")

    socket_path = str(control.get("socket") or "$XDG_RUNTIME_DIR/whale-girl/runtime.sock")
    token_path = str(control.get("tokenFile") or "$XDG_RUNTIME_DIR/whale-girl/runtime.token")
    if not socket_path or not token_path:
        raise ProfileError("control_path_invalid", "control socket and token paths are required")
    if control.get("transport", "unix") != "unix":
        raise ProfileError("control_transport_invalid", "only a Unix control transport is supported")

    kernel_port = _port(env.get("WHALE_KERNEL_PORT", ports.get("kernel", 8787)), "linux.ports.kernel")
    web_port = _port(env.get("WHALE_CONSOLE_PORT", ports.get("web", 8788)), "linux.ports.web")
    stream_port = _port(env.get("WHALE_STREAM_PORT", ports.get("stream", 3001)), "linux.ports.stream")
    occupied = [kernel_port]
    if web_enabled:
        occupied.append(web_port)
    if browser:
        occupied.append(stream_port)
    if len(occupied) != len(set(occupied)):
        raise ProfileError("port_conflict", "kernel, Web, and stream ports must be distinct")

    close_action = str(desktop.get("closeAction") or "keep-running").strip().lower()
    if close_action not in {"keep-running", "stop-runtime", "ask"}:
        raise ProfileError("close_action_invalid", "desktop.closeAction is invalid")
    window_manager = str(options.get("windowManager") or "openbox").strip().lower()
    if window_manager not in {"openbox", "fluxbox"}:
        raise ProfileError("window_manager_invalid", "sessionOptions.windowManager is invalid")
    stream_manager = str(
        env.get("WHALE_STREAM_MANAGER") or stream.get("manager") or "systemd"
    ).strip().lower()
    if stream_manager not in {"systemd", "supervisor"}:
        raise ProfileError("stream_manager_invalid", "linux.stream.manager is invalid")

    for key in ("maxAttempts", "windowSeconds", "initialBackoffSeconds",
                "maxBackoffSeconds", "stableAfterSeconds"):
        try:
            restart[key] = int(restart[key])
        except (KeyError, TypeError, ValueError) as exc:
            raise ProfileError("restart_invalid", f"linux.restart.{key} must be an integer") from exc
    if not 1 <= restart["maxAttempts"] <= 20:
        raise ProfileError("restart_invalid", "restart maxAttempts is out of range")
    if min(restart["windowSeconds"], restart["initialBackoffSeconds"],
           restart["maxBackoffSeconds"], restart["stableAfterSeconds"]) < 1:
        raise ProfileError("restart_invalid", "restart durations must be positive")

    result.update({
        "session": session,
        "wechat": {**wechat, "mode": mode, "executable": executable},
        "web": {**web, "enabled": web_enabled},
        "browserDesktop": browser,
        "control": {**control, "socket": socket_path, "tokenFile": token_path},
        "desktop": {**desktop, "closeAction": close_action},
        "ports": {
            "kernel": kernel_port,
            "web": web_port,
            "stream": stream_port,
        },
        "sessionOptions": {**options, "windowManager": window_manager},
        "stream": {**stream, "manager": stream_manager},
        "restart": restart,
    })
    return result


def load_project_config(path: Path) -> dict[str, Any]:
    try:
        raw = path.read_text("utf-8-sig")
    except FileNotFoundError:
        return {}
    try:
        value = json.loads(raw)
    except (TypeError, ValueError, json.JSONDecodeError) as exc:
        raise ProfileError("config_invalid_json", f"cannot parse {path.name}") from exc
    if not isinstance(value, dict):
        raise ProfileError("config_invalid", "configuration root must be an object")
    return value


def profile_payload(profile: str, **options: Any) -> dict[str, Any]:
    payload = _profile_defaults(profile)
    merge = {key: value for key, value in options.items() if value is not None}
    if "session" in merge:
        payload["session"] = merge.pop("session")
    if "wechatMode" in merge:
        payload.setdefault("wechat", {})["mode"] = merge.pop("wechatMode")
    if "wechatExecutable" in merge:
        payload.setdefault("wechat", {})["executable"] = merge.pop("wechatExecutable")
    if "browserDesktop" in merge:
        payload["browserDesktop"] = merge.pop("browserDesktop")
    if "webEnabled" in merge:
        payload.setdefault("web", {})["enabled"] = merge.pop("webEnabled")
    payload.update(merge)
    return validate_linux_config(payload)


_PROFILE_ID = re.compile(r"^[a-z][a-z0-9-]*$")


def assert_profile_name(value: str) -> str:
    if not _PROFILE_ID.fullmatch(str(value or "")):
        raise ProfileError("profile_invalid", "invalid profile identifier")
    return value


def _expand_control_path(value: str, environ: Mapping[str, str]) -> Path:
    text = str(value or "")
    runtime = str(environ.get("XDG_RUNTIME_DIR") or "").strip()
    home = str(environ.get("HOME") or str(Path.home()))
    data_root = Path(environ.get("XDG_DATA_HOME") or Path(home) / ".local" / "share")
    fallback_runtime = str(Path(environ.get("WHALE_DATA_HOME") or data_root / "whale-girl") / "runtime")
    if runtime:
        text = text.replace("$XDG_RUNTIME_DIR", runtime).replace("${XDG_RUNTIME_DIR}", runtime)
    else:
        for marker in ("$XDG_RUNTIME_DIR", "${XDG_RUNTIME_DIR}"):
            text = text.replace(marker + "/whale-girl", fallback_runtime)
            text = text.replace(marker, fallback_runtime)
    text = text.replace("$HOME", home).replace("${HOME}", home)
    path = Path(text).expanduser()
    if not path.is_absolute():
        path = Path(home) / path
    return path


def control_paths(
    linux: Mapping[str, Any] | None,
    *,
    environ: Mapping[str, str] | None = None,
) -> tuple[Path, Path]:
    env = os.environ if environ is None else environ
    section = validate_linux_config(linux, environ=env)
    control = section["control"]
    socket = _expand_control_path(
        str(env.get("WHALE_RUNTIME_SOCKET") or control.get("socket") or ""),
        env,
    )
    token = _expand_control_path(
        str(env.get("WHALE_RUNTIME_TOKEN_FILE") or control.get("tokenFile") or ""),
        env,
    )
    return socket, token
