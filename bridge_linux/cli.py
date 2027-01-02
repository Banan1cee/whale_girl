"""whale-linux command line entry point."""

from __future__ import annotations

import argparse
import json
import os
import signal
import shutil
import stat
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
from .kernel_ipc import ipc_directory
from .migration import MigrationError, MigrationManager
from .paths import config_file, config_home, data_home, runtime_home
from .runtime_control import ControlClient, ControlError, ensure_control_token
from .session import probe_environment
from .state_store import secure_dir, write_json
from .supervisor import BRIDGE_START_STATES, RuntimeLock, SupervisorError, load_supervisor, request_runtime, run_supervisor
from .version_gate import VersionGateError, check_client_version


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


def _startup_complete(status: dict[str, Any]) -> bool:
    # 控制 socket 在内核和桥接启动前就已可用。桌面允许等待微信，但不能误报组件启动成功。
    if status.get("profile") != "desktop":
        return status.get("overall") == "running"
    components = status.get("components", {})
    kernel = components.get("kernel", {})
    bridge = components.get("bridge", {})
    return bool(
        kernel.get("running") and kernel.get("state") == "running"
        and bridge.get("running")
        and bridge.get("state") in BRIDGE_START_STATES
    )


def _prepare_runtime() -> Path:
    # 先安全创建和检查父目录，不能让锁文件递归建目录或修正已有公共目录的权限。
    if os.environ.get("WHALE_DESKTOP_IPC") == "1":
        return ipc_directory(os.environ)
    return secure_dir(runtime_home())


def _start_detached() -> dict[str, Any]:
    runtime = _prepare_runtime()
    log = runtime / "launch.log"
    handle = log.open("a", encoding="utf-8", buffering=1)
    command = [sys.executable, "-m", "bridge_linux.supervisor"]
    try:
        process = subprocess.Popen(
            command,
            cwd=str(_root()),
            env={**os.environ, "PYTHONPATH": str(_root()), "WHALE_LINUX_DETACHED": "1"},
            stdin=subprocess.DEVNULL,
            stdout=handle,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
    except OSError as exc:
        handle.close()
        raise SupervisorError("runtime_start_failed", str(exc)) from exc
    started = time.monotonic()
    deadline = started + 25
    while time.monotonic() < deadline:
        if process.poll() is not None:
            handle.close()
            raise SupervisorError("runtime_exited", f"runtime exited with {process.returncode}")
        status = _try_status()
        if status is not None and status.get("profile") in {"server-headless", "server-browser"}:
            # 托管模式还要依次等待独立桌面、内核、桥接和管理端口。
            deadline = started + 150
        if status is not None and _startup_complete(status):
            handle.close()
            return status
        time.sleep(0.25)
    handle.close()
    raise SupervisorError("runtime_not_ready", "runtime did not finish startup")


def command_init(args: argparse.Namespace) -> dict[str, Any]:
    path = _config_path()
    if path.exists():
        full = load_project_config(path)
    else:
        # init 先于内核创建文件，内核不会再复制模板。首次安装沿用桌面默认值，
        # 但模板中的桌面模式不能覆盖本机自动检测或安装命令指定的模式。
        full = load_project_config(_root() / "config" / "config.example.json")
        full.pop("linux", None)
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


def _node_version() -> tuple[bool, str]:
    bundled = _root() / "runtime" / "node"
    node = str(bundled) if bundled.is_file() else "node"
    try:
        result = subprocess.run(
            [node, str(_root() / "src" / "infra" / "nodeRuntime.js")],
            capture_output=True, text=True, timeout=4, check=False,
        )
        version = result.stdout.strip()
        if version.startswith("v") and len(version) < 32 and version[1:].replace(".", "").isdigit():
            return result.returncode == 0, version
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        pass
    return False, ""


def _desktop_checks(runtime_reachable: bool, *, node: tuple[bool, str] | None = None) -> dict[str, bool]:
    # 仅探测依赖，不接触微信窗口、麦克风或用户配置中的密钥。
    try:
        import gi
        gi.require_version("Atspi", "2.0")
        atspi = True
    except (ImportError, ValueError):
        atspi = False
    try:
        check_client_version()
        compatible = True
    except VersionGateError:
        compatible = False
    return {
        "display": bool(os.environ.get("DISPLAY")),
        "dbus": bool(os.environ.get("DBUS_SESSION_BUS_ADDRESS")),
        "atspi": atspi,
        "node": (node or _node_version())[0],
        "wechat": bool(shutil.which("wechat")),
        "compatible": compatible,
        "runtime": runtime_reachable,
        **{name: bool(shutil.which(name)) for name in ("pactl", "paplay", "ffprobe")},
    }


def _inspect_window(expected_pid: int) -> str:
    # 只验证主窗口和输入、发送、消息区域的归属，不切换会话，也不把控件内容送回启动器。
    if expected_pid < 0:
        return 'unconfirmed'
    from .atspi import AtspiBridgeError, AtspiWechat, inspect_wechat_tree
    try:
        application = AtspiWechat().find_application()
        pid = int(application.get_process_id())
        if pid <= 0 or (expected_pid and expected_pid != pid):
            return 'pid_changed'
        inspect_wechat_tree(application)
        return 'ready' if int(application.get_process_id()) == pid else 'pid_changed'
    except AtspiBridgeError as exc:
        return exc.code if exc.code in {'application_missing', 'application_ambiguous'} else 'controls_missing'
    except (ImportError, RuntimeError, ValueError, TypeError, AttributeError, OSError):
        return 'unavailable'


def command_desktop_inspect(args: argparse.Namespace) -> dict[str, Any]:
    node = _node_version()
    checks = _desktop_checks(_try_status() is not None, node=node)
    return {
        "ok": True, "desktopChecks": checks, "nodeVersion": node[1],
        "accessibility": _inspect_window(args.wechat_pid)
        if checks["display"] and checks["atspi"] and checks["dbus"] else "unavailable",
    }


def command_desktop_reset(args: argparse.Namespace) -> dict[str, Any]:
    if not args.confirm:
        return _error('confirmation_required', '请先确认重置')
    section = _read_full_config().get('linux') or {}
    if validate_linux_config(section, environ=os.environ)['profile'] != 'desktop':
        return _error('profile_mismatch', '只能重置桌面实例')
    socket, _ = control_paths(section, environ=os.environ)
    _prepare_runtime()
    with RuntimeLock():
        if socket.exists() or socket.is_symlink():
            return _error('runtime_busy', '请先退出该实例的后台')
        root = _root()
        bundled = root / 'runtime' / 'node'
        # 与正常启动使用同一目录和数据锁。禁止从 UI 指定额外清理目标。
        result = subprocess.run(
            [str(bundled) if bundled.is_file() else 'node',
             str(root / 'launcher_flutter' / 'scripts' / 'linux-reset.cjs'), '--confirm'],
            cwd=root, capture_output=True, text=True,
            env={**os.environ, 'WHALE_DATA_HOME': str(data_home()), 'WHALE_CONFIG_HOME': str(config_home())},
        )
        payload = json.loads(result.stdout or '{}')
        if result.returncode == 0 and payload.get('ok') is True:
            return payload
        if payload.get('partial'):
            return _error('rollback_incomplete', '部分文件未能还原。请保留数据和配置目录中的 .whale-reset- 备份。')
        return _error('reset_blocked', '请确认数据目录未被占用、可写且不包含异常链接。')


def command_doctor(_args: argparse.Namespace) -> dict[str, Any]:
    full = _read_full_config()
    raw = full.get("linux") if isinstance(full.get("linux"), dict) else {}
    try:
        section = validate_linux_config(raw, environ=os.environ)
    except ProfileError as exc:
        return _error(exc.code, str(exc))
    probe = probe_environment(section, environ=os.environ)
    reachable = _try_status() is not None
    return {
        "ok": probe.ok,
        "linux": section,
        "environment": probe.as_dict(),
        "runtimeReachable": reachable,
        "desktopChecks": _desktop_checks(reachable),
        "repair": [] if probe.ok else [
            "Install missing session dependencies.",
            "Confirm DISPLAY/DBUS for host-x11 or select server-headless.",
            "Install the exact supported WeChat package and verify its SHA-256.",
        ],
    }


def _release_previous_desktop(client: ControlClient, current: dict[str, Any]) -> bool:
    # 同一用户的多个解压目录共享控制路径。只有已认证的旧后台能决定自己是否空闲。
    if current.get("profile") != "desktop":
        return False
    pid = current.get("pid")
    if type(pid) is not int or pid <= 0:
        raise ControlError("runtime_identity_missing", "cannot identify the desktop supervisor")
    if Path(f"/proc/{pid}/cwd").samefile(_root()):
        return False
    result = client.request("retire-desktop", {"pid": pid})
    if result.get("stopping") is not True:
        raise ControlError("runtime_busy", "previous desktop supervisor is still active")
    deadline = time.monotonic() + 12
    while client.socket_path.exists() or client.socket_path.is_symlink():
        if time.monotonic() >= deadline:
            raise ControlError("runtime_busy", "previous desktop supervisor did not exit")
        time.sleep(0.1)
    return True


def command_desktop_prepare(_args: argparse.Namespace) -> dict[str, Any]:
    client = _runtime_client()
    path = client.socket_path
    if not path.exists() and not path.is_symlink():
        return {"ok": True}
    if path.is_symlink() or not path.is_socket():
        raise ControlError("control_socket_invalid", "expected a local control socket")
    observed = path.lstat()
    try:
        current = client.request("status")
    except ControlError as exc:
        # Flutter 只在控制路径不存在时才允许离线操作。超时、令牌错误或自定义路径都不能清理。
        if exc.code != "runtime_unavailable":
            raise
        if isinstance(exc.__cause__, FileNotFoundError) and not (path.exists() or path.is_symlink()):
            return {"ok": True}
        if not (isinstance(exc.__cause__, ConnectionRefusedError)
                and path == runtime_home() / "runtime.sock"
                and stat.S_ISSOCK(observed.st_mode) and observed.st_uid == os.getuid()
                and not (observed.st_mode & 0o077)):
            raise
        # 持有与 Supervisor 相同的运行锁，核对私有目录及文件身份，防止删除新会话的 socket。
        ipc_directory(os.environ)
        with RuntimeLock():
            if not os.path.samestat(path.lstat(), observed):
                raise ControlError("control_socket_changed", "control socket changed during startup")
            path.unlink()
        return {"ok": True}
    return {"ok": True, "released": _release_previous_desktop(client, current)}


def command_desktop_save(_args: argparse.Namespace) -> dict[str, Any]:
    # 配置只从 stdin 接收。先排除并发 Supervisor，再由 Node 持数据锁校验和写盘。
    request = json.load(sys.stdin)
    if not isinstance(request, dict):
        raise ControlError('config_invalid', 'invalid desktop settings request', 400)
    _prepare_runtime()
    with RuntimeLock():
        runtime = load_supervisor(_root())
        if runtime.control_socket.exists() or runtime.control_socket.is_symlink():
            raise ControlError('runtime_already_running', 'control socket already exists', 409)
        return runtime.save_offline(request)


def command_start(args: argparse.Namespace) -> dict[str, Any]:
    current = _try_status()
    if current is not None and not args.foreground and current.get("profile") == "desktop":
        if _release_previous_desktop(_runtime_client(), current):
            current = None
    if current is not None:
        if not current.get('components', {}).get('kernel', {}).get('running'):
            return {'ok': True, 'started': True, 'status': _runtime_client().request('start')}
        return {"ok": _startup_complete(current), "alreadyRunning": True, "status": current}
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
    return {"ok": True, "diagnostics": _runtime_client(timeout=40).request("diagnostics")}


def command_control(args: argparse.Namespace) -> dict[str, Any]:
    payload: dict[str, Any] = {}
    if args.owner:
        payload["owner"] = args.owner
    # 改变控制权时需等待窗口检查让出写锁。只发一次请求，避免重复接管或释放。
    client = _runtime_client() if args.action == 'control-status' else _runtime_client(timeout=40)
    return {"ok": True, "result": client.request(args.action, payload)}


def command_pairing(args: argparse.Namespace) -> dict[str, Any]:
    # 配对会更换密钥并重启控制台。允许等待界面探测释放控制锁，超时后不能自动重放。
    action = "pairing-revoke" if args.revoke else "pairing-create"
    return {"ok": True, "result": _runtime_client(timeout=40).request(action)}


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

    inspect = sub.add_parser('desktop-inspect')
    inspect.add_argument('--wechat-pid', type=int, default=0)
    inspect.set_defaults(func=command_desktop_inspect)
    reset = sub.add_parser('desktop-reset')
    reset.add_argument('--confirm', action='store_true')
    reset.set_defaults(func=command_desktop_reset)

    sub.add_parser("desktop-prepare").set_defaults(func=command_desktop_prepare)
    sub.add_parser("desktop-save").set_defaults(func=command_desktop_save)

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
