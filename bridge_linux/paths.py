"""XDG paths and local kernel endpoint resolution."""

from __future__ import annotations

import json
import os
import stat
from pathlib import Path
from typing import Mapping
from urllib.parse import urlsplit, urlunsplit


def _home() -> Path:
    return Path.home()


def data_home(environ: Mapping[str, str] | None = None) -> Path:
    env = os.environ if environ is None else environ
    configured = env.get("WHALE_DATA_HOME")
    if configured:
        return Path(configured).expanduser()
    xdg = env.get("XDG_DATA_HOME")
    return Path(xdg).expanduser() / "whale-girl" if xdg else _home() / ".local" / "share" / "whale-girl"


def config_home(environ: Mapping[str, str] | None = None) -> Path:
    env = os.environ if environ is None else environ
    configured = env.get("WHALE_CONFIG_HOME")
    if configured:
        return Path(configured).expanduser()
    xdg = env.get("XDG_CONFIG_HOME")
    return Path(xdg).expanduser() / "whale-girl" if xdg else _home() / ".config" / "whale-girl"


def runtime_home(environ: Mapping[str, str] | None = None) -> Path:
    env = os.environ if environ is None else environ
    runtime = env.get("XDG_RUNTIME_DIR")
    if runtime:
        return Path(runtime).expanduser() / "whale-girl"
    return data_home(env) / "runtime"


def runtime_state_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(runtime_home(environ)) / "runtime-state.json"


def runtime_socket_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(runtime_home(environ)) / "runtime.sock"


def runtime_token_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(runtime_home(environ)) / "runtime.token"


def runtime_pairing_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(runtime_home(environ)) / "pairing.json"


def runtime_lock_file(
    name: str = "supervisor.lock",
    environ: Mapping[str, str] | None = None,
) -> Path:
    safe = "".join(ch for ch in str(name) if ch.isalnum() or ch in ".-_")
    if not safe or safe in {".", ".."}:
        raise ValueError("invalid runtime lock name")
    return secure_dir(runtime_home(environ) / "locks") / safe


def control_lease_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(runtime_home(environ)) / "control-lease.json"


def ui_jobs_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(data_home(environ)) / "wechat-linux-ui-jobs.json"


def bridge_ready_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(runtime_home(environ)) / "bridge-ready.json"


def bridge_log_file(environ: Mapping[str, str] | None = None) -> Path:
    return secure_dir(data_home(environ) / "logs") / "wechat-linux-bridge.log"


def runtime_log_file(
    component: str = "supervisor",
    environ: Mapping[str, str] | None = None,
) -> Path:
    clean = "".join(ch for ch in str(component) if ch.isalnum() or ch in ".-_")
    return secure_dir(data_home(environ) / "logs") / f"linux-{clean or 'runtime'}.log"


def secure_dir(path: Path) -> Path:
    path = Path(path)
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        path.chmod(stat.S_IRWXU)
    except OSError:
        pass
    return path


def db_cache_root() -> Path:
    return secure_dir(runtime_home() / "wechat-linux" / "db")


def bridge_state_file() -> Path:
    return secure_dir(data_home()) / "wechat-linux-bridge-state.json"


def bridge_outbox_file() -> Path:
    return secure_dir(data_home()) / "wechat-linux-bridge-outbox.json"


def config_file(environ: Mapping[str, str] | None = None) -> Path:
    return config_home(environ) / "config.json"


def _loopback_url(value: str) -> str:
    parts = urlsplit(value)
    if parts.scheme != "http" or not parts.hostname:
        raise ValueError("内核地址必须是本机 HTTP 地址")
    if parts.hostname not in {"127.0.0.1", "localhost", "::1"}:
        raise ValueError("内核地址只允许回环地址")
    path = parts.path.rstrip("/")
    return urlunsplit(("http", parts.netloc, path, "", ""))


def kernel_base_url() -> str:
    configured = str(os.environ.get("WHALE_BOT_URL") or "").strip()
    if configured:
        if configured.endswith("/webhook/wechat"):
            configured = configured[: -len("/webhook/wechat")]
        return _loopback_url(configured)

    explicit = str(os.environ.get("WHALE_KERNEL_PORT") or "").strip()
    if explicit:
        try:
            port = int(explicit)
        except ValueError as exc:
            raise ValueError("WHALE_KERNEL_PORT 不是有效端口") from exc
        if not 0 < port < 65536:
            raise ValueError("WHALE_KERNEL_PORT 超出范围")
        return f"http://127.0.0.1:{port}"

    port_file = os.environ.get("WHALE_KERNEL_PORT_FILE")
    candidates = []
    if port_file:
        candidates.append(Path(port_file).expanduser())
    candidates.extend([
        data_home() / "server-port.txt",
        config_home().parent / "server-port.txt",
    ])
    for path in candidates:
        try:
            port = int(path.read_text("utf-8").strip())
        except (OSError, ValueError):
            continue
        if 0 < port < 65536:
            return f"http://127.0.0.1:{port}"

    port = 8787
    try:
        config = json.loads(config_file().read_text("utf-8-sig"))
        value = int((((config or {}).get("server") or {}).get("port")) or port)
        if 0 < value < 65536:
            port = value
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        pass
    return f"http://127.0.0.1:{port}"
