"""whale-linux command line entry point."""

from __future__ import annotations

import argparse
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

from .backup import BackupError, BackupManager
from .contracts import (
    ProfileError,
    control_paths,
    load_project_config,
    profile_payload,
    recommend_profile,
    validate_linux_config,
)
from .migration import MigrationError, MigrationManager
from .paths import config_file, config_home, data_home, runtime_home
from .runtime_control import ControlClient, ControlError, ensure_control_token
from .session import probe_environment
from .state_store import secure_dir, write_json
from .supervisor import SupervisorError, load_supervisor, request_runtime, run_supervisor


def _root() -> Path:
    configured = str(os.environ.get("WHALE_ROOT") or "").strip()
    if configured:
        return Path(configured).expanduser().resolve()
    return Path(__file__).resolve().parents[1]


def _json(value: Any) -> None:
    print(json.dumps(value, ensure_ascii=False, sort_keys=True))


def _error(code: str, message: str, status: int = 1) -> dict[str, Any]:
    return {"ok": False, "error": {"code": code, "message": message, "status": status}}


def _config_path() -> Path:
    return config_file()


def _read_full_config() -> dict[str, Any]:
    return load_project_config(_config_path())


def _save_full_config(value: dict[str, Any]) -> None:
    path = _config_path()
    secure_dir(path.parent)
    write_json(path, value)


def _runtime_client(timeout: float = 12) -> ControlClient:
    full = _read_full_config()
    raw = full.get("linux") if isinstance(full.get("linux"), dict) else {}
    socket_path, token_path = control_paths(raw, environ=os.environ)
    return ControlClient(socket_path=socket_path, token_path=token_path, timeout=timeout)


def _try_status(timeout: float = 2) -> dict[str, Any] | None:
    try:
        return _runtime_client(timeout=timeout).request("status")
    except (ControlError, OSError, ValueError, AttributeError):
        return None


def _start_detached() -> dict[str, Any]:
    runtime = runtime_home()
    secure_dir(runtime)
    log = runtime / "launch.log"
    handle = log.open("a", encoding="utf-8", buffering=1)
    command = [sys.executable, "-m", "bridge_linux.supervisor"]
    try:
        process = subprocess.Popen(
            command,
            cwd=str(_root()),
            env={**os.environ, "PYTHONPATH": str(_root())},
            stdin=subprocess.DEVNULL,
            stdout=handle,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
    except OSError as exc:
        handle.close()
        raise SupervisorError("runtime_start_failed", str(exc)) from exc
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        if process.poll() is not None:
            handle.close()
            raise SupervisorError("runtime_exited", f"runtime exited with {process.returncode}")
        status = _try_status()
        if status is not None:
            handle.close()
            return status
        time.sleep(0.25)
    handle.close()
    raise SupervisorError("runtime_not_ready", "runtime did not expose its control socket")


def command_init(args: argparse.Namespace) -> dict[str, Any]:
    full = _read_full_config()
    current = full.get("linux") if isinstance(full.get("linux"), dict) else {}
    profile = args.profile or recommend_profile(os.environ)
    if current.get("profile") and not args.profile and not args.force:
        profile = str(current["profile"])
    section = profile_payload(
        profile,
        session=args.session,
        wechatMode=args.wechat_mode,
        wechatExecutable=args.wechat,
        browserDesktop=args.browser_desktop,
        webEnabled=args.web_enabled,
    )
    full["linux"] = section
    _save_full_config(full)
    ensure_control_token()
    secure_dir(data_home())
    secure_dir(runtime_home())
    return {
        "ok": True,
        "config": str(_config_path()),
        "linux": section,
        "next": "Run whale-linux doctor, then whale-linux start.",
    }


def command_doctor(_args: argparse.Namespace) -> dict[str, Any]:
    full = _read_full_config()
    raw = full.get("linux") if isinstance(full.get("linux"), dict) else {}
    try:
        section = validate_linux_config(raw, environ=os.environ)
    except ProfileError as exc:
        return _error(exc.code, str(exc))
    probe = probe_environment(section, environ=os.environ)
    return {
        "ok": probe.ok,
        "linux": section,
        "environment": probe.as_dict(),
        "runtimeReachable": _try_status() is not None,
        "repair": [] if probe.ok else [
            "Install missing session dependencies.",
            "Confirm DISPLAY/DBUS for host-x11 or select server-headless.",
            "Install the exact supported WeChat package and verify its SHA-256.",
        ],
    }


def command_start(args: argparse.Namespace) -> dict[str, Any]:
    current = _try_status()
    if current is not None:
        if not current.get('components', {}).get('kernel', {}).get('running'):
            return {'ok': True, 'started': True, 'status': _runtime_client().request('start')}
        return {"ok": True, "alreadyRunning": True, "status": current}
    if args.foreground:
        exit_code = run_supervisor(_root())
        return {"ok": exit_code == 0, "exitCode": exit_code}
    return {"ok": True, "started": True, "status": _start_detached()}


def command_stop(_args: argparse.Namespace) -> dict[str, Any]:
    status = _try_status()
    if status is None:
        return {"ok": True, "alreadyStopped": True}
    try:
        return {"ok": True, "result": _runtime_client().request("stop")}
    except ControlError:
        return {"ok": True, "result": {"stopping": True}, "status": status}


def command_restart(_args: argparse.Namespace) -> dict[str, Any]:
    return {"ok": True, "result": _runtime_client().request("restart-kernel")}


def command_reload(_args: argparse.Namespace) -> dict[str, Any]:
    client = _runtime_client(timeout=45)
    result = client.request("restart-runtime", {"confirm": True})
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        status = client.request("status")
        if status.get("restartPending") is not True:
            if status.get("restartError"):
                raise ControlError(str(status["restartError"]), "runtime reload failed", 500)
            return {"ok": True, "result": result, "status": status}
        time.sleep(0.5)
    raise ControlError("runtime_restart_timeout", "runtime reload did not finish in time", 504)


def command_status(_args: argparse.Namespace) -> dict[str, Any]:
    status = _try_status()
    if status is not None:
        return {"ok": True, **status}
    state = Path(runtime_home()) / "runtime-state.json"
    try:
        previous = json.loads(state.read_text("utf-8"))
    except (OSError, ValueError, json.JSONDecodeError):
        previous = {}
    return {"ok": False, "running": False, "status": previous}


def command_logs(args: argparse.Namespace) -> dict[str, Any]:
    return {"ok": True, "logs": _runtime_client().request(
        "logs", {"component": args.component, "lines": args.lines}
    )}


def command_diagnostics(_args: argparse.Namespace) -> dict[str, Any]:
    return {"ok": True, "diagnostics": _runtime_client().request("diagnostics")}


def command_control(args: argparse.Namespace) -> dict[str, Any]:
    payload: dict[str, Any] = {}
    if args.owner:
        payload["owner"] = args.owner
    return {"ok": True, "result": _runtime_client().request(args.action, payload)}


def command_pairing(args: argparse.Namespace) -> dict[str, Any]:
    if args.revoke:
        return {"ok": True, "result": _runtime_client().request("pairing-revoke")}
    return {"ok": True, "result": _runtime_client().request("pairing-create")}


def command_backup(args: argparse.Namespace) -> dict[str, Any]:
    manager = BackupManager()
    destination = Path(args.output).expanduser() if args.output else None
    return manager.create(destination, include_secrets=args.include_secrets, same_machine=args.same_machine)


def command_restore(args: argparse.Namespace) -> dict[str, Any]:
    manager = BackupManager()
    archive = Path(args.archive).expanduser()
    if args.preflight:
        return manager.preflight(
            archive,
            Path(args.target).expanduser() if args.target else None,
            Path(args.config_target).expanduser() if args.config_target else None,
        )
    return manager.restore(
        archive,
        Path(args.target).expanduser() if args.target else None,
        confirm=args.confirm,
        target_config_root=Path(args.config_target).expanduser()
        if args.config_target else None,
    )


def command_migrate(args: argparse.Namespace) -> dict[str, Any]:
    manager = MigrationManager(BackupManager())
    return manager.preflight(
        Path(args.archive).expanduser(),
        source=args.source,
        target=args.target,
        running_instances=args.running_instances,
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="whale-linux")
    sub = parser.add_subparsers(dest="command", required=True)
    init = sub.add_parser("init")
    init.add_argument("--profile", choices=("desktop", "server-headless", "server-browser"))
    init.add_argument("--session", choices=("host-x11", "xvfb"))
    init.add_argument("--wechat-mode", choices=("attached", "managed"))
    init.add_argument("--wechat", help="path to the official WeChat executable")
    init.add_argument("--browser-desktop", action=argparse.BooleanOptionalAction, default=None)
    init.add_argument("--web-enabled", action=argparse.BooleanOptionalAction, default=None)
    init.add_argument("--force", action="store_true")
    init.set_defaults(func=command_init)

    doctor = sub.add_parser("doctor")
    doctor.set_defaults(func=command_doctor)

    start = sub.add_parser("start")
    start.add_argument("--foreground", action="store_true")
    start.set_defaults(func=command_start)

    stop = sub.add_parser("stop")
    stop.set_defaults(func=command_stop)
    restart = sub.add_parser("restart")
    restart.set_defaults(func=command_restart)
    reload_parser = sub.add_parser("reload")
    reload_parser.set_defaults(func=command_reload)
    status = sub.add_parser("status")
    status.set_defaults(func=command_status)
    logs = sub.add_parser("logs")
    logs.add_argument("--component", default="bridge",
                      choices=("supervisor", "kernel", "bridge", "web", "stream"))
    logs.add_argument("--lines", type=int, default=200)
    logs.set_defaults(func=command_logs)
    diagnostics = sub.add_parser("diagnostics")
    diagnostics.set_defaults(func=command_diagnostics)
    for name in ("control-status", "control-claim", "control-release", "control-recover"):
        control = sub.add_parser(name)
        control.add_argument("--owner", default="cli")
        control.set_defaults(func=command_control, action=name)
    pairing = sub.add_parser("pairing")
    pairing.add_argument("--revoke", action="store_true")
    pairing.set_defaults(func=command_pairing)
    backup = sub.add_parser("backup")
    backup.add_argument("--output", "-o")
    backup.add_argument("--include-secrets", action="store_true")
    backup.add_argument('--same-machine', action='store_true')
    backup.set_defaults(func=command_backup)
    restore = sub.add_parser("restore")
    restore.add_argument("archive")
    restore.add_argument("--target")
    restore.add_argument("--config-target")
    restore.add_argument("--preflight", action="store_true")
    restore.add_argument("--confirm", action="store_true")
    restore.set_defaults(func=command_restore)
    migrate = sub.add_parser("migrate")
    migrate.add_argument("archive")
    migrate.add_argument("--source", required=True)
    migrate.add_argument("--target", required=True)
    migrate.add_argument("--running-instances", type=int, default=0)
    migrate.set_defaults(func=command_migrate)
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        result = args.func(args)
    except (ControlError, ProfileError, SupervisorError, BackupError, MigrationError, OSError, ValueError) as exc:
        result = _error(str(getattr(exc, "code", type(exc).__name__)), str(exc))
    if not isinstance(result, dict):
        result = {"ok": False, "error": {"code": "invalid_result", "message": "command returned no result"}}
    _json(result)
    return 0 if result.get("ok") is True or (args.command == "stop" and result.get("ok") is True) else 1


if __name__ == "__main__":
    raise SystemExit(main())
