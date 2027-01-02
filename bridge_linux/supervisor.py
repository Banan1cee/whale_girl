"""Linux runtime supervisor for session, Node kernel, bridge, Web, and stream."""

from __future__ import annotations

import copy
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Mapping

from .kernel_http import KernelIdentityError, LocalKernel
from .kernel_ipc import KernelEndpoint, ipc_directory
from .contracts import ProfileError, control_paths, load_project_config, validate_linux_config
from .backup import BackupManager
from .capabilities import capability_report
from .ui_probe import capture_login_qr, login_action, login_status, probe as probe_ui
from .startup_ui import RememberedLogin
from .settings import sending_enabled
from .migration import MigrationManager
from .paths import (
    bridge_log_file,
    bridge_ready_file,
    config_file,
    data_home,
    runtime_lock_file,
    runtime_log_file,
    runtime_pairing_file,
    runtime_state_file,
    ui_jobs_file,
)
from .runtime_control import (
    ControlClient,
    ControlError,
    ControlLease,
    ControlServer,
    READ_ONLY_ACTIONS,
)
from .session import (
    BaseSession,
    SessionError,
    create_session,
    probe_environment,
)
from .state_store import read_json, secure_dir, write_json

STATE_VERSION = 1
BRIDGE_START_STATES = frozenset({"waiting-client", "waiting-login", "initializing", "running"})
CONFIG_READ_PATHS = frozenset({
    "/api/config",
    "/api/settings",
    "/api/persona",
    "/api/persona/presets",
    "/api/features",
    "/api/reminders",
    "/api/diary",
    "/api/moments/settings",
    "/api/moments/publish-settings",
    "/api/stickers/status",
})
CONFIG_WRITE_PATHS = frozenset({
    "/api/config",
    "/api/config/reset",
    "/api/config/clear-secrets",
    "/api/settings",
    "/api/persona",
    "/api/persona/preset",
    "/api/persona/preset/save",
    "/api/persona/preset/delete",
    "/api/persona/preset/rename",
    "/api/features",
    "/api/moments/settings",
    "/api/moments/publish-settings",
})


# 人设包和离线账号选择只由本地桌面提供，不扩大服务器配置接口的范围。
DESKTOP_WRITE_PATHS = frozenset({"/api/persona/export", "/api/persona/preset/reset-market", "/api/wechat/account"})


class SupervisorError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


class RuntimeLock:
    """One supervisor per runtime directory; PID contents are diagnostic only."""

    def __init__(self, path: Path | None = None):
        self.path = Path(path or runtime_lock_file())
        self._file: Any = None

    def acquire(self) -> "RuntimeLock":
        secure_dir(self.path.parent)
        self._file = self.path.open("a+", encoding="utf-8")
        try:
            import fcntl

            fcntl.flock(self._file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except ImportError:
            # The Windows path exists only so the module and contract can be
            # inspected during development. Runtime execution is Linux-only.
            pass
        except BlockingIOError as exc:
            self._file.close()
            self._file = None
            raise SupervisorError("runtime_already_running", "another supervisor owns this runtime") from exc
        self._file.seek(0)
        self._file.truncate()
        self._file.write(f"{os.getpid()}\n")
        self._file.flush()
        try:
            os.chmod(self.path, 0o600)
        except OSError:
            pass
        return self

    def release(self) -> None:
        file = self._file
        self._file = None
        if file is None:
            return
        try:
            import fcntl

            fcntl.flock(file.fileno(), fcntl.LOCK_UN)
        except (ImportError, OSError):
            pass
        try:
            file.close()
        except OSError:
            pass

    def __enter__(self) -> "RuntimeLock":
        return self.acquire()

    def __exit__(self, *_args: Any) -> None:
        self.release()


@dataclass
class ComponentSpec:
    name: str
    argv: list[str]
    env: dict[str, str]
    cwd: Path
    log_path: Path
    required: bool = True
    restartable: bool = True


@dataclass
class ComponentRuntime:
    spec: ComponentSpec
    process: subprocess.Popen | None = None
    log_handle: Any = None
    state: str = "stopped"
    pid: int = 0
    started_at: float = 0.0
    stopped_at: float = 0.0
    exit_code: int | None = None
    reason: str = ""
    restarts: list[float] = field(default_factory=list)
    next_restart_at: float = 0.0
    stable_since: float = 0.0


def _redact_line(line: str, limit: int = 1000) -> str:
    text = str(line or "").replace("\x00", "")[:limit]
    for marker in ("token=", "apiKey=", "api_key=", "password=", "authorization="):
        lowered = text.casefold()
        index = lowered.find(marker.casefold())
        while index >= 0:
            start = index + len(marker)
            end = start
            while end < len(text) and text[end] not in " \t\r\n,;\"'":
                end += 1
            text = text[:start] + "[REDACTED]" + text[end:]
            lowered = text.casefold()
            index = lowered.find(marker.casefold(), start + 10)
    return text


def affects_runtime_config(body: Mapping[str, Any] | None) -> bool:
    if not isinstance(body, Mapping):
        return False
    patch = body.get("patch", body)
    if not isinstance(patch, Mapping):
        return False
    for key in patch:
        parts = [part for part in str(key).strip().split(".") if part]
        if parts[:1] == ["linux"] or parts == ["server"] or parts[:2] == ["server", "allowRemote"]:
            return True
    return False


def _tail(path: Path, lines: int = 200) -> list[str]:
    try:
        content = path.read_text("utf-8", errors="replace").splitlines()
    except OSError:
        return []
    return [_redact_line(line) for line in content[-max(1, min(2000, int(lines))):]]


class Supervisor:
    def __init__(
        self,
        root: Path,
        *,
        environ: Mapping[str, str] | None = None,
        full_config: Mapping[str, Any] | None = None,
        config_path: Path | None = None,
        session_factory: Callable[..., BaseSession] = create_session,
        popen: Callable[..., subprocess.Popen] = subprocess.Popen,
        control_server_factory: Callable[..., ControlServer] = ControlServer,
        clock: Callable[[], float] = time.time,
        sleep: Callable[[float], None] = time.sleep,
    ):
        self.root = Path(root).resolve()
        self.environ = dict(os.environ if environ is None else environ)
        self.environ.pop('WHALE_CONTROL_STDIN', None)
        self.config_path = Path(config_path or config_file(self.environ))
        self.full_config = copy.deepcopy(dict(full_config or {}))
        self.config = validate_linux_config(
            self.full_config.get("linux") if isinstance(self.full_config.get("linux"), dict) else {},
            environ=self.environ,
        )
        self.control_socket, self.control_token = control_paths(
            self.config,
            environ=self.environ,
        )
        self._endpoint: KernelEndpoint | None = None
        self._http_kernel: LocalKernel | None = None
        self.session_factory = session_factory
        self.popen = popen
        self.control_server_factory = control_server_factory
        self.clock = clock
        self.sleep = sleep
        self.stop_event = threading.Event()
        self._component_lock = threading.RLock()
        self._status_lock = threading.RLock()
        self._maintenance_control: dict[str, Any] | None = None
        self._components: dict[str, ComponentRuntime] = {}
        self._session: BaseSession | None = None
        self._control: ControlServer | None = None
        self._lock: RuntimeLock | None = None
        self._fatal = ""
        self._reload_pending = False
        self._reload_error = ""
        self._configuration_dirty = False
        self._last_notice_check = 0.0
        self._remembered_login = RememberedLogin()
        self._notice_status = {"status": "not_checked", "dismissed": False}
        self._started_at = 0.0
        if self.environ.get("WHALE_DESKTOP_IPC") == "1":
            # 在状态文件的兼容路径创建或 chmod 目录之前先拒绝非私有目录。
            ipc_directory(self.environ)
        self._state = self._load_state()
        self.lease = ControlLease(self.control_socket.with_name("control-lease.json"))
        self._pairing: dict[str, Any] = self._load_pairing()

    def _load_pairing(self) -> dict[str, Any]:
        value = read_json(runtime_pairing_file(self.environ), {})
        if not isinstance(value, dict):
            return {}
        token = str(value.get("token") or "")
        expires = float(value.get("expiresAt") or 0)
        if not re.fullmatch(r"[a-f0-9]{48}", token) or expires <= self.clock():
            try:
                runtime_pairing_file(self.environ).unlink()
            except OSError:
                pass
            return {}
        return {"token": token, "expiresAt": expires}

    def _load_state(self) -> dict[str, Any]:
        value = read_json(runtime_state_file(self.environ), {})
        if not isinstance(value, dict) or value.get("version") != STATE_VERSION:
            return {"version": STATE_VERSION, "pairing": {}}
        value.setdefault("pairing", {})
        return value

    def _save_state(self) -> None:
        state = self.status()
        state["pairing"] = {
            "active": bool(self._pairing.get("token")),
            "expiresAt": float(self._pairing.get("expiresAt") or 0),
        }
        write_json(runtime_state_file(self.environ), state)

    def _node_runtime(self) -> str:
        bundled = self.root / "runtime" / "node"
        return str(bundled) if bundled.is_file() else "node"

    def _component_log_path(self, name: str) -> Path:
        if name == "bridge":
            return bridge_log_file(self.environ)
        return runtime_log_file(name, self.environ)

    def _base_env(self) -> dict[str, str]:
        env = dict(self.environ)
        if self._session is not None:
            env.update(self._session.environment)
        env.setdefault("PYTHONIOENCODING", "utf-8")
        env.setdefault("PYTHONUTF8", "1")
        env.setdefault("WHALE_DATA_HOME", str(data_home(self.environ)))
        env.setdefault("WHALE_CONFIG_HOME", str(self.config_path.parent))
        for key in ("WHALE_DESKTOP_KEY", "WHALE_DESKTOP_PIPE", "WHALE_DESKTOP_PID", "WHALE_CONTROL_STDIN"):
            env.pop(key, None)
        env["WHALE_KERNEL_PORT"] = str(self.config["ports"]["kernel"])
        env["WHALE_CONSOLE_PORT"] = str(self.config["ports"]["web"])
        env["WHALE_STREAM_PORT"] = str(self.config["ports"]["stream"])
        env["PYTHONPATH"] = (
            str(self.root)
            if not env.get("PYTHONPATH")
            else str(self.root) + os.pathsep + env["PYTHONPATH"]
        )
        return env

    def _component_names(self) -> list[str]:
        # 启动顺序与健康检查使用同一组组件，避免仅有内核进程时就报告服务可用。
        names = ["kernel", "bridge"]
        if self.config["web"]["enabled"]:
            names.append("web")
        if self.config["browserDesktop"] and self.config["stream"]["manager"] == "supervisor":
            names.append("stream")
        return names

    def _managed_web_settings(self) -> dict[str, Any]:
        # Compose / systemd 切换版型时可以复用原配置。仅标记部署明确覆盖的字段，
        # 不能把 _base_env 为子进程补上的端口也误判为只读。
        fields = {
            "WHALE_LINUX_PROFILE": "profile",
            "WHALE_LINUX_SESSION": "session",
            "WHALE_WECHAT_MODE": "wechat.mode",
            "WHALE_LINUX_BROWSER_DESKTOP": "browserDesktop",
            "WHALE_LINUX_WEB": "web.enabled",
            "WHALE_KERNEL_PORT": "ports.kernel",
            "WHALE_CONSOLE_PORT": "ports.web",
            "WHALE_STREAM_PORT": "ports.stream",
        }
        managed = {}
        for variable, path in fields.items():
            if not self.environ.get(variable):
                continue
            value = self.config
            for part in path.split("."):
                value = value[part]
            managed["linux." + path] = value
        return managed

    def _specs(self) -> list[ComponentSpec]:
        names = self._component_names()
        specs = []
        base = self._base_env()
        kernel_env = {**base, "PORT": str(self.config["ports"]["kernel"])}
        specs.append(ComponentSpec(
            "kernel",
            [self._node_runtime(), "server.js", "--no-browser"],
            kernel_env,
            self.root,
            self._component_log_path("kernel"),
        ))
        bridge_env = dict(base)
        # 修改控制路径要等整个服务重启。桥接单独重启时仍须读取当前服务的暂停许可。
        bridge_env["WHALE_RUNTIME_SOCKET"] = str(self.control_socket)
        bridge_env["WHALE_RUNTIME_TOKEN_FILE"] = str(self.control_token)
        bridge_env.pop("WHALE_MANAGED_KERNEL_PID", None)
        bridge_env.pop("WHALE_MANAGED_INSTANCE", None)
        if self._http_kernel is not None:
            bridge_env["WHALE_MANAGED_KERNEL_PID"] = str(self._http_kernel.pid)
            bridge_env["WHALE_MANAGED_INSTANCE"] = self._http_kernel.instance
        specs.append(ComponentSpec(
            "bridge",
            [sys.executable, "-u", "-m", "bridge_linux", "--daemon", "--supervised"],
            bridge_env,
            self.root,
            self._component_log_path("bridge"),
        ))
        if "web" in names:
            console_env = {**base}
            if self._pairing.get("token"):
                console_env["WHALE_CONSOLE_PAIRING_KEY"] = str(self._pairing["token"])
                console_env["WHALE_CONSOLE_PAIRING_EXPIRES_AT"] = str(
                    int(float(self._pairing.get("expiresAt") or 0) * 1000)
                )
            console_env["WHALE_LINUX_RUNTIME"] = "1"
            console_env["WHALE_LINUX_MANAGED_SETTINGS"] = json.dumps(self._managed_web_settings())
            console_env["WHALE_MOMENTS_TEXT"] = "1"
            specs.append(ComponentSpec(
                "web",
                [self._node_runtime(), "tools/remote-console/server.js", "--linux"],
                console_env,
                self.root,
                self._component_log_path("web"),
            ))
        if "stream" in names:
            stream_env = {**base}
            if self._session is not None:
                stream_env.update(self._session.environment)
            specs.append(ComponentSpec(
                "stream",
                [str(self.root / "installer" / "linux" / "selkies" / "start.sh")],
                stream_env,
                self.root,
                self._component_log_path("stream"),
            ))
        return specs

    def _popen_component(self, spec: ComponentSpec) -> ComponentRuntime:
        secure_dir(spec.log_path.parent)
        handle = spec.log_path.open("a", encoding="utf-8", buffering=1)
        handle.write(
            json.dumps({
                "event": "start",
                "component": spec.name,
                "at": self.clock(),
            }, ensure_ascii=False) + "\n"
        )
        reader_fd = None
        options = {}
        environment = dict(spec.env)
        # 写端只由 Supervisor 持有，异常退出时 Node 的 watchParentPipe 才会收到 EOF。
        environment.pop('WHALE_CONTROL_STDIN', None)
        if spec.name == "kernel":
            environment["WHALE_CONTROL_STDIN"] = "1"
        if self._endpoint and spec.name in {"kernel", "bridge"}:
            environment.update(self._endpoint.environment())
        environment.pop('WHALE_WECHAT_MEMORY_FD', None)
        environment.pop('WHALE_WECHAT_MEMORY_PID', None)
        if spec.name == 'bridge' and self.config['wechat']['mode'] == 'managed':
            from .session import wechat_pids
            candidates = wechat_pids()
            if len(candidates) == 1:
                pid = candidates[0]
                try:
                    # Only the owning parent opens memory; the bridge inherits a read-only handle.
                    stat = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
                    if int(stat[1]) == os.getpid():
                        reader_fd = os.open(f'/proc/{pid}/mem', os.O_RDONLY)
                        environment['WHALE_WECHAT_MEMORY_FD'] = str(reader_fd)
                        environment['WHALE_WECHAT_MEMORY_PID'] = str(pid)
                        options['pass_fds'] = (reader_fd,)
                except (OSError, ValueError, IndexError):
                    pass
        try:
            process = self.popen(
                spec.argv,
                cwd=str(spec.cwd),
                env=environment,
                stdin=subprocess.PIPE if spec.name == "kernel" else subprocess.DEVNULL,
                close_fds=True,
                stdout=handle,
                stderr=subprocess.STDOUT,
                start_new_session=True,
                **options,
            )
        except Exception:
            handle.close()
            raise
        finally:
            if reader_fd is not None:
                os.close(reader_fd)
        return ComponentRuntime(
            spec=spec,
            process=process,
            log_handle=handle,
            state="starting",
            pid=int(process.pid),
            started_at=self.clock(),
        )

    def _clear_endpoint(self) -> None:
        with self._component_lock:
            endpoint = self._endpoint
            self._endpoint = None
            self._http_kernel = None
        if endpoint is not None:
            endpoint.cleanup()

    def _require_ipc_config(self, full=None, linux=None) -> None:
        if self.environ.get("WHALE_DESKTOP_IPC") != "1":
            return
        full = self.full_config if full is None else full
        linux = self.config if linux is None else linux
        server = full.get("server", {})
        if (
            linux["profile"] != "desktop"
            or linux["web"]["enabled"]
            or str(self.environ.get("WHALE_BOT_URL") or "").strip()
            or not isinstance(server, Mapping)
            or server.get("allowRemote")
        ):
            raise SupervisorError("ipc_mode_conflict", "IPC requires a local desktop profile")

    def _validate_runtime_config(self, full: Mapping[str, Any]) -> dict[str, Any]:
        try:
            linux = full.get("linux", self.config)
            if not isinstance(linux, dict):
                raise ProfileError("config_invalid", "linux must be an object")
            updated = validate_linux_config(linux, environ=self.environ)
            self._require_ipc_config(full, updated)
            return updated
        except (ProfileError, SupervisorError) as exc:
            raise ControlError(exc.code, str(exc)) from exc

    def _check_kernel_config(self) -> None:
        self._require_ipc_config()
        if self.environ.get("WHALE_DESKTOP_IPC") == "1":
            # Node 启动时重新读取文件，运行中的快照可能早于外部编辑。
            self._validate_runtime_config(load_project_config(self.config_path))

    def _prepare_runtime_save(self, body: dict[str, Any]) -> dict[str, Any]:
        body = copy.deepcopy(body)
        patch = body.get('patch', body)
        if 'linux.profile' in patch:
            from .contracts import default_linux_config
            defaults = default_linux_config(str(patch['linux.profile']))
            for key in ('session', 'browserDesktop'):
                patch.setdefault('linux.' + key, defaults[key])
            patch.setdefault('linux.wechat.mode', defaults['wechat']['mode'])
            patch.setdefault('linux.web.enabled', defaults['web']['enabled'])

        candidate = load_project_config(self.config_path) or copy.deepcopy(self.full_config)
        candidate.setdefault('linux', copy.deepcopy(self.config))
        # configWriter 按字段展开 server 对象，也接受点号补丁。预检须在在线、离线分流之前。
        fields = []
        for key, value in patch.items():
            if key == 'server' and isinstance(value, dict):
                fields.extend((f'server.{subkey}', item) for subkey, item in value.items())
            else:
                fields.append((str(key), value))
        for key, value in fields:
            parts = [part for part in key.strip().split('.') if part]
            if parts[:1] == ['server'] and self.environ.get('WHALE_DESKTOP_IPC') == '1':
                if parts == ['server'] or parts[:2] == ['server', 'allowRemote']:
                    # 只有标准字段会由 Node 转成布尔值；别名或整段 JSON 不能绕过校验。
                    if key.strip() != 'server.allowRemote' or str(value).strip().lower() not in {
                        'false', '0', 'no', 'off', '关',
                    }:
                        raise ControlError('ipc_mode_conflict', 'IPC requires server.allowRemote=false')
                    value = False
                else:
                    continue
            elif parts[:1] != ['linux']:
                continue
            node = candidate
            for part in parts[:-1]:
                if not isinstance(node.get(part), dict):
                    node[part] = {}
                node = node[part]
            node[parts[-1]] = copy.deepcopy(value)
        self._validate_runtime_config(candidate)
        return body

    def _active_endpoint(self) -> KernelEndpoint | None:
        with self._component_lock:
            endpoint = self._endpoint
            if endpoint is None:
                return None
            kernel = self._components.get("kernel")
            process = kernel.process if kernel is not None else None
            if (
                process is None
                or process.poll() is not None
                or int(endpoint.pid) != int(kernel.pid)
            ):
                self._clear_endpoint()
                return None
            return endpoint

    @staticmethod
    def _terminate_process(process: subprocess.Popen | None) -> bool:
        if process is None or process.poll() is not None:
            return True
        control = getattr(process, "stdin", None)
        if control is not None:
            try:
                # 正常停机先让内核保存并释放数据锁，写端保持到子进程退出。
                control.write(b"shutdown\n")
                control.flush()
                process.wait(timeout=5)
                return True
            except (OSError, ValueError, subprocess.TimeoutExpired):
                if process.poll() is not None:
                    return True
        try:
            process.terminate()
        except OSError:
            if process.poll() is not None:
                return True
        try:
            process.wait(timeout=5)
            return True
        except subprocess.TimeoutExpired:
            pass
        except OSError:
            return process.poll() is not None
        killer = getattr(process, "kill", None)
        if callable(killer):
            try:
                killer()
            except OSError:
                if process.poll() is not None:
                    return True
        try:
            process.wait(timeout=5)
        except (OSError, subprocess.TimeoutExpired):
            pass
        return process.poll() is not None

    @staticmethod
    def _close_handles(runtime: ComponentRuntime) -> None:
        for handle in (getattr(runtime.process, 'stdin', None), runtime.log_handle):
            if handle is not None and not handle.closed:
                try:
                    handle.close()
                except OSError:
                    pass
        runtime.log_handle = None

    def _bridge_kernel_available(self) -> bool:
        if self.environ.get("WHALE_DESKTOP_IPC") == "1":
            self._require_ipc_config()
            return self._active_endpoint() is not None
        if str(self.environ.get("WHALE_BOT_URL") or "").strip():
            return True
        kernel = self._components.get("kernel")
        target = self._http_kernel
        return (kernel is not None and kernel.process is not None
                and kernel.process.poll() is None and target is not None
                and target.pid == kernel.pid and target.port == self.config["ports"]["kernel"])

    def _start_component(self, name: str) -> ComponentRuntime:
        with self._component_lock, self._status_lock:
            existing = self._components.get(name)
            if existing and existing.process is not None and existing.process.poll() is None:
                return existing
            if existing is not None and existing.state not in {"stopped", "waiting-restart", "restart-exhausted"}:
                # start 可能抢在轮询之前看到退出，不能沿用旧桥接的许可与句柄。
                self._stop_component(name, reason=f"{name}_exited")
            if name == "kernel":
                self._check_kernel_config()
                if self._components.get("bridge") is not None:
                    self._stop_component("bridge", reason="kernel_restarted")
                self._clear_endpoint()
            spec = next((item for item in self._specs() if item.name == name), None)
            if spec is None:
                raise SupervisorError("component_unknown", f"unknown component: {name}")
            if name == "bridge" and not self._bridge_kernel_available():
                raise SupervisorError("kernel_unavailable", "bridge requires a verified kernel session")
            if name == "kernel":
                if self.environ.get("WHALE_DESKTOP_IPC") == "1":
                    self._endpoint = KernelEndpoint.create(self.environ)
                    spec.argv.append("--desktop-ipc")
            try:
                runtime = self._popen_component(spec)
            except Exception:
                if name == "kernel" and self._endpoint:
                    self._endpoint.cleanup()
                    self._endpoint = None
                raise
            if name == "kernel" and self._endpoint:
                self._endpoint = KernelEndpoint(self._endpoint.path, self._endpoint.key, runtime.pid)
            self._components[name] = runtime
            self._save_state()
            return runtime

    def _stop_component(self, name: str, *, reason: str = "requested") -> None:
        with self._component_lock, self._status_lock:
            runtime = self._components.get(name)
            if runtime is None:
                return
            if name in {"kernel", "bridge"} and runtime.state != "stopped":
                self.lease.mark_recovery(reason=reason)
            process = runtime.process
            if not self._terminate_process(process):
                runtime.reason = "stop_failed"
                raise SupervisorError(
                    "component_stop_failed",
                    f"{name} did not stop after terminate and kill",
                )
            runtime.state = "stopped"
            runtime.stopped_at = self.clock()
            runtime.reason = reason
            if process is not None:
                runtime.exit_code = process.poll()
            if name == "kernel":
                self._clear_endpoint()
            if name == "bridge":
                # 否则语音宿主在旧心跳过期之前仍会接受试发并等待已经退出的进程。
                try:
                    path = bridge_ready_file(self.environ)
                    marker = read_json(path, {})
                    if isinstance(marker, dict) and marker.get("pid") == runtime.pid:
                        path.unlink(missing_ok=True)
                except OSError:
                    pass
            self._close_handles(runtime)

    def _http_json(
        self,
        method: str,
        path: str,
        body: Mapping[str, Any] | None = None,
        *,
        timeout: float = 8,
    ) -> dict[str, Any]:
        if not path.startswith("/api/") or "\r" in path or "\n" in path:
            raise ControlError("config_path_invalid", "configuration path is not allowed", 400)
        data = None
        headers = {}
        if body is not None:
            data = json.dumps(body, ensure_ascii=False).encode("utf-8")
            headers["Content-Type"] = "application/json"
        if self.environ.get("WHALE_DESKTOP_IPC") == "1":
            endpoint = self._active_endpoint()
            if not endpoint:
                raise ControlError("kernel_unavailable", "kernel is not running", 503)
            try:
                status, payload = endpoint.request(method, path, data, headers, timeout)
                if not 200 <= status < 300:
                    raise ControlError("kernel_rejected", f"kernel returned HTTP {status}", 502)
                result = json.loads(payload)
                if not isinstance(result, dict):
                    raise ValueError()
                return result
            except OSError as exc:
                # 发出后的错误无法证明写入失败，不能再调用离线保存。
                raise ControlError("kernel_disconnected", "kernel connection interrupted", 503) from exc
            except ValueError as exc:
                raise ControlError("kernel_response_invalid", "invalid kernel response", 502) from exc
        # 只有确认本进程未管理活内核，才可交给带数据锁的离线保存逻辑。
        # 不能把任意 HTTP 错误当作“内核未启动”，尤其不能重放已发出的写入。
        with self._component_lock:
            kernel = self._components.get("kernel")
            if kernel is None or kernel.process is None or kernel.process.poll() is not None:
                raise ControlError("kernel_unavailable", "kernel is not running", 503)
            current = self._http_kernel
        try:
            target = LocalKernel.discover(
                data_home(self.environ), pid=kernel.pid, port=self.config["ports"]["kernel"],
                instance=current.instance if current is not None else None,
            )
            status, payload = target.request(method, path, data, headers, timeout, limit=4 * 1024 * 1024)
        except KernelIdentityError as exc:
            raise ControlError("kernel_identity_mismatch", "cannot verify local kernel", 409) from exc
        except OSError as exc:
            raise ControlError("kernel_disconnected", "kernel connection interrupted", 503) from exc
        if not 200 <= status < 300:
            raise ControlError("kernel_rejected", f"kernel returned HTTP {status}", 502)
        with self._component_lock:
            if self._components.get("kernel") is not kernel or kernel.process.poll() is not None:
                raise ControlError("kernel_disconnected", "kernel changed during request", 503)
            self._http_kernel = target
        if len(payload) > 4 * 1024 * 1024:
            raise ControlError("kernel_response_too_large", "kernel response is too large", 502)
        try:
            result = json.loads(payload.decode("utf-8"))
        except (UnicodeDecodeError, ValueError, TypeError) as exc:
            raise ControlError("kernel_response_invalid", "kernel returned invalid JSON", 502) from exc
        if not isinstance(result, dict):
            raise ControlError("kernel_response_invalid", "kernel returned an invalid object", 502)
        return result

    def _wait_kernel(self, timeout: float | None = None) -> bool:
        if timeout is None:
            # 首次托管启动时微信与 Node 争用 CPU。桌面与已启动服务的重启仍沿用短超时。
            cold_server = self.config["profile"] != "desktop" and "bridge" not in self._components
            timeout = 60 if cold_server else 20
        deadline = time.monotonic() + max(1.0, float(timeout))
        while time.monotonic() < deadline and not self.stop_event.is_set():
            kernel = self._components.get("kernel")
            if kernel is None or kernel.process is None or kernel.process.poll() is not None:
                return False
            try:
                result = self._http_json("GET", "/api/status", timeout=1.5)
                if (result.get("ok") is True and type(result.get("pid")) is int
                        and result["pid"] == kernel.pid and kernel.process.poll() is None
                        and self._components.get("kernel") is kernel):
                    return True
            except ControlError:
                pass
            self.sleep(0.2)
        return False

    def _prepare_config_save(self, payload: dict[str, Any]) -> tuple[str, dict[str, Any], bool]:
        path = str(payload.get("path") or "")
        body = payload.get("body")
        allowed = path in CONFIG_WRITE_PATHS or (
            self.config["profile"] == "desktop" and path in DESKTOP_WRITE_PATHS
        )
        if not allowed or not isinstance(body, dict):
            raise ControlError("config_path_invalid", "write path or body is not allowed", 400)
        runtime_change = path == '/api/config' and affects_runtime_config(body)
        if runtime_change:
            body = self._prepare_runtime_save(body)
        return path, body, runtime_change

    def save_offline(self, payload: dict[str, Any]) -> dict[str, Any]:
        path, body, _ = self._prepare_config_save(payload)
        return self._local_configuration(path, body, track_source=True,
                                         expected_source=payload.get('expectedConfigSource'))

    def _local_configuration(self, path: str, body: dict[str, Any] | None = None,
                             *, track_source: bool = False, expected_source: str | None = None) -> dict[str, Any]:
        stickers = path == '/api/stickers/status' and body is None
        script = (self.root / 'launcher_flutter' / 'scripts' / 'local-stickers.cjs' if stickers
                  else self.root / 'src' / 'services' / 'launcherSnapshot.js')
        argv = [self._node_runtime(), str(script)]
        request = None
        accounts = path == '/api/wechat/accounts' and body is None
        if accounts:
            argv.append('--accounts')
        if body is not None:
            argv.append('--save')
            fields = {'path': path, 'body': body}
            if track_source:
                fields['expectedConfigSource'] = expected_source
            request = json.dumps(fields)
        result = subprocess.run(
            argv, cwd=str(self.root), env=self._base_env(), text=True, encoding='utf-8',
            input=request, capture_output=True, timeout=20,
        )
        try:
            payload = json.loads(result.stdout)
        except (ValueError, TypeError) as exc:
            raise ControlError('config_local_failed', 'local settings returned invalid data', 503) from exc
        value = payload if body is not None or stickers or accounts else payload.get(path)
        if result.returncode or not isinstance(value, dict) or value.get('ok') is not True:
            raise ControlError('config_local_failed', 'local settings operation failed', 409)
        return value

    def _configuration(self, method: str, path: str, body=None) -> dict[str, Any]:
        try:
            return self._http_json(method, path, body)
        except ControlError as exc:
            if exc.code != 'kernel_unavailable':
                raise
            return self._local_configuration(path, body)

    def _bridge_marker_state(self, bridge: ComponentRuntime) -> str | None:
        marker = read_json(bridge_ready_file(self.environ), {})
        if (self._components.get("bridge") is not bridge or bridge.process is None
                or bridge.process.poll() is not None or not isinstance(marker, dict)
                or marker.get("ready") is not True or type(marker.get("pid")) is not int
                or marker["pid"] != bridge.pid):
            return None
        return str(marker.get("state")
                   or ("running" if marker.get("bridgeReady") is True else "waiting-login"))

    def _wait_bridge(self, timeout: float = 25) -> str | None:
        bridge = self._components.get("bridge")
        deadline = time.monotonic() + max(1.0, float(timeout))
        while time.monotonic() < deadline and not self.stop_event.is_set():
            if (bridge is None or self._components.get("bridge") is not bridge
                    or bridge.process is None or bridge.process.poll() is not None):
                return None
            state = self._bridge_marker_state(bridge)
            if state:
                return state
            self.sleep(0.2)
        return None

    def _wait_port(self, port: int, timeout: float = 15) -> bool:
        import socket

        deadline = time.monotonic() + max(1.0, float(timeout))
        while time.monotonic() < deadline and not self.stop_event.is_set():
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as connection:
                connection.settimeout(0.5)
                try:
                    connection.connect(("127.0.0.1", int(port)))
                    return True
                except OSError:
                    pass
            self.sleep(0.2)
        return False

    def start_components(self) -> dict[str, Any]:
        self._require_ipc_config()
        if self.config["web"]["enabled"] and not self._pairing.get("token"):
            self._pairing_create()
        if self._session is None:
            self._session = self.session_factory(self.config, environ=self.environ)
            try:
                self._session.start()
                # In-process login probes share the same X11 and accessibility bus.
                for key in ("DISPLAY", "DBUS_SESSION_BUS_ADDRESS"):
                    if self._session.environment.get(key):
                        os.environ[key] = self._session.environment[key]
            except (SessionError, OSError) as exc:
                self._fatal = getattr(exc, "code", type(exc).__name__)
                raise SupervisorError("session_start_failed", str(exc)) from exc
        for name in self._component_names():
            self._start_component(name)
            ready = True
            if name == "kernel":
                ready = self._wait_kernel()
            elif name == "bridge":
                ready = self._wait_bridge()
            elif name == "web":
                ready = self._wait_port(self.config["ports"]["web"])
            elif name == "stream":
                ready = self._wait_port(self.config["ports"]["stream"], timeout=30)
            runtime = self._components[name]
            if ready:
                runtime.state = str(ready) if name == "bridge" else "running"
                runtime.stable_since = self.clock()
            else:
                runtime.state = "failed"
                runtime.reason = f"{name}_not_ready"
                self._stop_component(name, reason=runtime.reason)
                raise SupervisorError("component_not_ready", f"{name} did not reach readiness")
        self._save_state()
        return self.status()

    def _restart_budget_allows(self, runtime: ComponentRuntime) -> bool:
        policy = self.config["restart"]
        now = self.clock()
        cutoff = now - int(policy["windowSeconds"])
        runtime.restarts = [item for item in runtime.restarts if item >= cutoff]
        return len(runtime.restarts) < int(policy["maxAttempts"])

    def _schedule_restart(self, runtime: ComponentRuntime, reason: str) -> None:
        runtime.state = "waiting-restart"
        runtime.reason = reason
        if not runtime.spec.restartable or not self._restart_budget_allows(runtime):
            runtime.state = "restart-exhausted"
            if runtime.spec.required:
                self._fatal = f"{runtime.spec.name}_{reason}"
            return
        policy = self.config["restart"]
        attempt = len(runtime.restarts) + 1
        delay = min(
            int(policy["maxBackoffSeconds"]),
            int(policy["initialBackoffSeconds"]) * (2 ** (attempt - 1)),
        )
        runtime.restarts.append(self.clock())
        runtime.next_restart_at = self.clock() + delay

    def _recover_components(self) -> None:
        with self._component_lock, self._status_lock:
            for name, runtime in list(self._components.items()):
                process = runtime.process
                if process is None:
                    continue
                code = process.poll()
                if code is None:
                    if not runtime.stable_since:
                        runtime.stable_since = self.clock()
                    if runtime.stable_since and self.clock() - runtime.stable_since >= self.config['restart']['stableAfterSeconds']:
                        runtime.restarts = []
                    if name == "bridge":
                        runtime.state = self._bridge_marker_state(runtime) or runtime.state
                    elif runtime.state == "starting" and runtime.stable_since:
                        runtime.state = "running"
                    continue
                if runtime.state in {'stopped', 'waiting-restart', 'restart-exhausted'}:
                    continue
                runtime.exit_code = int(code)
                runtime.stopped_at = self.clock()
                if name in {"kernel", "bridge"}:
                    self.lease.mark_recovery(reason=f"{name}_exited")
                self._close_handles(runtime)
                if name not in {"session"}:
                    self._schedule_restart(runtime, "exited")
                if name == "kernel":
                    self._clear_endpoint()
                    self._stop_component("bridge", reason="kernel_restarted")
            now = self.clock()
            for name, runtime in list(self._components.items()):
                if runtime.state != "waiting-restart" or runtime.next_restart_at > now:
                    continue
                try:
                    if name == "bridge" and (
                        self._components.get("kernel") is None
                        or self._components["kernel"].process is None
                        or self._components["kernel"].process.poll() is not None
                    ):
                        continue
                    refreshed = self._start_component(name)
                    refreshed.restarts = list(runtime.restarts)
                    if name == 'kernel':
                        if not self._wait_kernel():
                            self._stop_component(name, reason='restart_not_ready')
                            self._schedule_restart(refreshed, 'not_ready')
                            continue
                        self._start_component('bridge')
                except Exception:
                    self._schedule_restart(runtime, "start_failed")

    def _pairing_create(self) -> dict[str, Any]:
        token = secrets.token_hex(24)
        expires = self.clock() + 7 * 24 * 60 * 60
        self._pairing = {"token": token, "expiresAt": expires}
        write_json(runtime_pairing_file(self.environ), self._pairing)
        self._save_state()
        return {
            "pairingKey": token,
            "expiresAt": expires,
            "warning": "store this key in a password manager; it is shown only on request",
        }

    def _service(self, action: str) -> dict[str, Any]:
        command = [
            "systemctl",
            "--user" if self.config["profile"] == "desktop" else "--system",
            action,
            "whale-girl.service",
        ]
        try:
            result = subprocess.run(
                command,
                check=False,
                capture_output=True,
                text=True,
                timeout=20,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            raise ControlError("service_manager_unavailable", type(exc).__name__, 503) from exc
        if result.returncode != 0:
            raise ControlError(
                "service_manager_rejected",
                (result.stderr or result.stdout or "systemctl rejected the request").strip()[:400],
                409,
            )
        return {"enabled": action == "enable", "action": action}

    def _check_desktop_confirmation(self, expected: dict, epoch: int) -> None:
        # 倒计时期间可能切换账号、重启进程或交给人工控制，旧确认不得应用于新会话。
        current = {'epoch': epoch}
        for name in ('kernel', 'bridge'):
            runtime = self._components.get(name)
            current[name + 'Pid'] = runtime.pid if runtime and runtime.process and runtime.process.poll() is None else 0
        if (self.config['profile'] != 'desktop' or not isinstance(expected, dict)
                or expected != current or any(type(v) is not int for v in expected.values())
                or not current['kernelPid'] or not current['bridgePid']):
            raise ControlError('control_changed', 'desktop session changed')
        if not sending_enabled(load_project_config(self.config_path), self.environ):
            raise ControlError('send_disabled', 'automatic sending is disabled')

    def _recovery_checks(self) -> dict[str, bool]:
        checks = dict.fromkeys(('account', 'target', 'focus', 'draft', 'queue', 'control'), False)
        checks['control'] = not bool(self.lease.snapshot()['owner'])
        from .ui_jobs import UiJobStore
        counts = _job_counts(UiJobStore(ui_jobs_file(self.environ)).snapshot())
        checks['queue'] = not any(counts.get(state, 0) for state in ('claimed', 'sending', 'uncertain'))
        outbox = read_json(data_home(self.environ) / 'wechat-linux-bridge-outbox.json', {})
        if any(item.get('status') in {'sending', 'uncertain'} for item in outbox.get('items', {}).values() if isinstance(item, dict)):
            checks['queue'] = False
        try:
            ui = probe_ui('recovery', self._session, self._base_env())
            bridge = self._components.get('bridge')
            marker = read_json(bridge_ready_file(self.environ), {})
            wanted = str((load_project_config(self.config_path).get('wechat') or {}).get('account') or '')
            from .daemon import _safe_label
            checks['account'] = bool(
                bridge and bridge.process and bridge.process.poll() is None
                and marker.get('pid') == bridge.pid and marker.get('database') is True
                and marker.get('account') and ui.get('loggedIn') is True
                and 0 <= self.clock() - float(marker.get('at') or 0) <= 30
                and (not wanted or marker.get('account') == _safe_label(wanted))
            )
            for key in ('target', 'draft', 'focus'):
                checks[key] = ui.get(key) is True
        except Exception:
            pass
        return checks

    def dispatch(self, action: str, payload: dict[str, Any]) -> dict[str, Any]:
        # 慢速 AT-SPI 探测仍与换号、启停和输入操作互斥，但不能拖住健康检查。
        # 修改组件时先拿组件锁再拿状态锁。排队的写操作不会占用状态锁。
        if action == "status":
            return self.status()
        if action == "control-status":
            with self._status_lock:
                maintenance = self._maintenance_control
                if maintenance is None:
                    return self.lease.snapshot()
                # 微信画面用此结果核对控制权。维护期间可以直接拒绝，不能用旧持有人放行。
                current = self.lease.snapshot() if maintenance["owner"] else maintenance
                return {**current, "autoAllowed": False}
        if action == "diagnostics":
            return self.diagnostics()
        if action == "logs":
            name = str(payload.get("component") or "supervisor")
            lines = int(payload.get("lines") or 200)
            allowed = {"supervisor", "kernel", "bridge", "web", "stream"}
            if name not in allowed:
                raise ControlError("log_component_invalid", "unknown log component", 400)
            return {
                "component": name,
                "lines": _tail(self._component_log_path(name), lines),
                "bodyLogged": False,
            }
        with self._component_lock:
            if action in {"login-status", "login-qr", "update-notice"}:
                return self._dispatch(action, payload)
            with self._status_lock:
                return self._dispatch(action, payload)

    def _dispatch(self, action: str, payload: dict[str, Any]) -> dict[str, Any]:
        if action not in READ_ONLY_ACTIONS:
            if self.stop_event.is_set() and action != "stop":
                raise ControlError("runtime_stopping", "supervisor is shutting down")
            self.lease.expire()
        if action == "kernel-endpoint":
            # 仅供经认证的本地控制连接使用。普通 status 会落盘，不能携带会话信息。
            if self.environ.get("WHALE_DESKTOP_IPC") != "1":
                raise ControlError("ipc_not_enabled", "desktop IPC is disabled", 409)
            endpoint = self._active_endpoint()
            if endpoint:
                return {"path": endpoint.path, "key": endpoint.key, "pid": endpoint.pid}
            return {}
        if action == "start":
            return self.start_components()
        if action == "stop":
            threading.Thread(target=self.request_stop, daemon=True).start()
            return {"stopping": True}
        if action == "retire-desktop":
            # 重新核对实例和所有子进程，避免启动器检查后又有人启动内核或接管窗口。
            idle = (
                self.config["profile"] == "desktop"
                and self.config["wechat"]["mode"] == "attached"
                and self.environ.get("WHALE_LINUX_DETACHED") == "1"
                and payload.get("pid") == os.getpid()
                and not self._reload_pending
                and not self.config["web"]["enabled"]
                and "kernel" in self._components
                and all(c.state == "stopped" and c.reason == "kernel_stopped"
                        and (c.process is None or c.process.poll() is not None)
                        for c in self._components.values())
                and not self.lease.snapshot()["owner"]
            )
            if not idle:
                raise ControlError("runtime_busy", "the previous desktop runtime is not idle")
            self.request_stop()
            return {"stopping": True}
        if action == 'stop-kernel':
            with self._component_lock:
                self._stop_component('bridge', reason='kernel_stopped')
                self._stop_component('kernel', reason='kernel_stopped')
            return self.status()
        if action == "restart-kernel":
            self._check_kernel_config()
            self._stop_component("bridge", reason="kernel_restart")
            self._stop_component("kernel", reason="kernel_restart")
            self._start_component("kernel")
            if not self._wait_kernel():
                self._stop_component("kernel", reason="restart_not_ready")
                raise ControlError("kernel_not_ready", "kernel did not become ready", 503)
            return self.start_components()
        if action == "restart-bridge":
            if not self._bridge_kernel_available():
                raise ControlError("kernel_unavailable", "start the kernel before restarting the bridge", 409)
            self._stop_component("bridge", reason="bridge_restart")
            bridge = self._start_component("bridge")
            state = self._wait_bridge()
            if not state:
                self._stop_component("bridge", reason="restart_not_ready")
                raise ControlError("bridge_not_ready", "bridge did not become ready", 503)
            bridge.state = state
            bridge.stable_since = self.clock()
            return self.status()
        if action == "restart-wechat":
            if self._session is None:
                raise ControlError("session_not_running", "session is not running", 409)
            if self.config['wechat']['mode'] != 'managed':
                raise ControlError('attached_wechat_not_owned', 'restart the user-owned WeChat manually', 409)
            try:
                self._stop_component("bridge", reason="wechat_restart")
                result = self._session.restart_wechat()
                self.lease.mark_recovery(reason="wechat_restart_requires_login_check")
                self._start_component("bridge")
                return {
                    **result,
                    "bridgeState": self._components["bridge"].state,
                    "requiresResumeCheck": True,
                }
            except SessionError as exc:
                raise ControlError(exc.code, str(exc), 409) from exc
        if action == "restart-runtime":
            if payload.get("confirm") is not True:
                raise ControlError(
                    "runtime_restart_confirmation_required",
                    "restart-runtime requires confirm=true",
                    400,
                )
            if self._reload_pending:
                raise ControlError("runtime_restart_pending", "runtime restart is already pending", 409)
            self._reload_pending = True
            self._reload_error = ""

            def schedule_reload():
                self.sleep(0.35)
                self._reload_runtime_from_disk()

            worker = threading.Thread(
                target=schedule_reload,
                name="whale-linux-reload",
                daemon=True,
            )
            worker.start()
            return {"scheduled": True, "oldProfile": self.config["profile"]}
        if action == "config-read":
            path = str(payload.get("path") or "")
            desktop = self.config["profile"] == "desktop"
            if path not in CONFIG_READ_PATHS and not (desktop and path in {"/api/moments/auto-comment", "/api/wechat/accounts"}):
                raise ControlError("config_path_invalid", "read path is not allowed", 400)
            if desktop and path == "/api/stickers/status":
                # 桌面页在线访问已关闭的表情包功能会收到 404。显式的本地读取只浏览图库，
                # 不向同一个在线端点重试，也不开放管理或发送操作。
                return self._local_configuration(path)
            return self._configuration('GET', path)
        if action == "config-save":
            path, body, runtime_change = self._prepare_config_save(payload)
            result = self._configuration('POST', path, body)
            if result.get('ok') is not True:
                raise ControlError('config_save_failed', 'kernel rejected configuration', 409)
            if runtime_change:
                self._configuration_dirty = True
                result = {
                    **result,
                    "linuxRestartRequired": True,
                }
            return result
        if action == "pairing-create":
            result = self._pairing_create()
            if "web" in self._components:
                self._stop_component("web", reason="pairing_rotated")
                self._start_component("web")
            return result
        if action == "pairing-revoke":
            self._pairing = {}
            try:
                runtime_pairing_file(self.environ).unlink()
            except OSError:
                pass
            if "web" in self._components:
                self._stop_component("web", reason="pairing_revoked")
            self._save_state()
            return {"revoked": True}
        if action == "service-enable":
            return self._service("enable")
        if action == "service-disable":
            return self._service("disable")
        if action == "login-status":
            snapshot = login_status(self._session, self._base_env()).as_dict()
            snapshot['automaticSend'] = bool(snapshot['automaticSend'] and self.lease.auto_allowed())
            return snapshot
        if action == "update-notice":
            try:
                self._notice_status = probe_ui('update-notice', self._session, self._base_env())
            except ControlError as exc:
                self._notice_status = {"status": exc.code, "dismissed": False}
            self._last_notice_check = self.clock()
            return dict(self._notice_status)
        if action == "login-action":
            if payload.get('confirm') is not True:
                raise ControlError('login_confirmation_required', 'login-action requires confirm=true', 400)
            if self.config['wechat']['mode'] != 'managed':
                raise ControlError('attached_wechat_not_owned', 'login controls require managed WeChat')
            owner = str(payload.get('owner') or 'login-console')
            with self.lease._locked():
                previous = self.lease.snapshot()
                self.lease.claim(owner)
                try:
                    return login_action(self._session, str(payload.get('operation') or ''), self._base_env())
                except Exception as exc:
                    raise ControlError(str(getattr(exc, 'code', type(exc).__name__)), str(exc)) from exc
                finally:
                    if not previous['owner']:
                        self.lease.release(owner, reason='login_action')
        if action == "login-qr":
            try:
                return capture_login_qr(self._session, self._base_env())
            except Exception as exc:
                raise ControlError(
                    str(getattr(exc, "code", type(exc).__name__)),
                    str(exc),
                    409,
                ) from exc
        if action == "backup-create":
            return BackupManager(
                data_root=data_home(self.environ),
                config_root=self.config_path.parent,
            ).create(include_secrets=False, same_machine=payload.get('sameMachine') is True)
        if action == "backup-inspect":
            archive = Path(str(payload.get("path") or "")).expanduser().resolve()
            root = data_home(self.environ).resolve()
            try:
                archive.relative_to(root)
            except ValueError as exc:
                raise ControlError("backup_path_invalid", "backup must be inside WHALE_DATA_HOME", 400) from exc
            return BackupManager(
                data_root=data_home(self.environ),
                config_root=self.config_path.parent,
            ).inspect(archive)
        if action == "backup-restore":
            if payload.get("confirm") is not True:
                raise ControlError("backup_confirmation_required", "restore requires confirm=true", 400)
            archive = Path(str(payload.get("path") or "")).expanduser().resolve()
            root = data_home(self.environ).resolve()
            try:
                archive.relative_to(root)
            except ValueError as exc:
                raise ControlError("backup_path_invalid", "backup must be inside WHALE_DATA_HOME", 400) from exc
            old_ports = dict(self.config["ports"])
            manager = BackupManager(data_root=data_home(self.environ), config_root=self.config_path.parent)
            inspection = manager.preflight(archive)
            next_full = None
            import tarfile
            with tarfile.open(archive) as packed:
                if any(entry['path'] == 'config/config.json' for entry in inspection['manifest']['entries']):
                    next_full = json.loads(packed.extractfile('payload/config/config.json').read())
                    restored_linux = self._validate_runtime_config(next_full)
                    if restored_linux != self.config:
                        raise ControlError('restore_profile_conflict', 'restore runtime settings separately before restoring business data', 409)
            self.lease.mark_recovery(reason='restore_requires_resume_check')
            self._stop_component("bridge", reason="restore")
            self._stop_component("kernel", reason="restore")
            try:
                result = manager.restore(
                    archive, target_root=data_home(self.environ),
                    target_config_root=self.config_path.parent, confirm=True,
                )
            except Exception:
                self._start_component('kernel')
                if self._wait_kernel():
                    self._start_component('bridge')
                raise
            self.full_config = load_project_config(self.config_path)
            self.config = validate_linux_config(
                self.full_config.get("linux")
                if isinstance(self.full_config.get("linux"), dict)
                else {},
                environ=self.environ,
            )
            self.lease.mark_recovery(reason="restore_requires_resume_check")
            self._start_component("kernel")
            if not self._wait_kernel():
                raise ControlError("kernel_not_ready", "restored kernel did not become ready", 503)
            self._start_component("bridge")
            if not self._wait_bridge():
                raise ControlError("bridge_not_ready", "restored bridge did not become ready", 503)
            if old_ports != self.config["ports"] and "web" in self._components:
                def restart_web():
                    self._stop_component("web", reason="restore_ports_changed")
                    self._start_component("web")

                threading.Timer(1.0, restart_web).start()
                result["webRestartScheduled"] = True
            return result
        if action == "migration-preflight":
            archive = Path(str(payload.get("path") or "")).expanduser().resolve()
            root = data_home(self.environ).resolve()
            try:
                archive.relative_to(root)
            except ValueError as exc:
                raise ControlError("backup_path_invalid", "backup must be inside WHALE_DATA_HOME", 400) from exc
            return MigrationManager(BackupManager(
                data_root=data_home(self.environ),
                config_root=self.config_path.parent,
            )).preflight(
                archive,
                source=str(payload.get("source") or ""),
                target=str(payload.get("target") or ""),
            )
        if action == "control-claim":
            return self.lease.claim(
                str(payload.get("owner") or ""),
                ttl_seconds=int(payload.get("ttlSeconds") or 90),
            )
        if action == "control-release":
            return self.lease.release(str(payload.get("owner") or ""))
        if action == "control-recover":
            epoch = self.lease.snapshot()['epoch']
            if 'expected' in payload:
                self._check_desktop_confirmation(payload['expected'], epoch)
            checks = self._recovery_checks()
            if not all(checks.values()):
                missing = [key for key, passed in checks.items() if not passed]
                raise ControlError('control_recovery_incomplete', 'recovery checks failed: ' + ', '.join(missing))
            # 探测期间子进程仍可能退出，不能等下一轮轮询才暂停。
            for name in ("kernel", "bridge"):
                runtime = self._components.get(name)
                if not runtime or not runtime.process or runtime.process.poll() is not None:
                    self.lease.mark_recovery(reason=f"{name}_unavailable")
                    raise ControlError('control_changed', 'kernel or bridge unavailable during recovery')
            with self._component_lock:
                if 'expected' in payload:
                    self._check_desktop_confirmation(payload['expected'], epoch)
                return self.lease.recover(checks, expected_epoch=epoch)
        raise ControlError("control_action_invalid", "unknown control action", 400)

    def status(self) -> dict[str, Any]:
        with self._status_lock:
            return self._read_status()

    def _read_status(self) -> dict[str, Any]:
        components = {}
        now = self.clock()
        for name, runtime in self._components.items():
            process = runtime.process
            running = bool(process is not None and process.poll() is None)
            components[name] = {
                "state": runtime.state,
                "running": running,
                "pid": runtime.pid if running else 0,
                "uptimeSeconds": int(max(0, now - runtime.started_at)) if running else 0,
                "exitCode": runtime.exit_code,
                "reason": runtime.reason,
                "restartCount": len(runtime.restarts),
                "required": runtime.spec.required,
                "log": runtime.spec.log_path.name,
            }
        session = self._session.status().as_dict() if self._session is not None else {
            "backend": self.config["session"],
            "state": "stopped",
        }
        control = (dict(self._maintenance_control) if self._maintenance_control is not None
                   else self.lease.snapshot())
        if self.config["profile"] == "desktop":
            try:
                control["sendEnabled"] = sending_enabled(load_project_config(self.config_path), self.environ)
            except (OSError, ProfileError, ValueError, TypeError):
                control["sendEnabled"] = False
        overall = "stopped"
        if self._fatal:
            overall = "failed"
        elif components:
            overall = "degraded"
            ready = all(
                name in components and components[name]["running"]
                and components[name]["state"] in (BRIDGE_START_STATES if name == "bridge" else {"running"})
                for name in self._component_names()
            )
            if ready and session.get("state") == "running" and session.get("wechat") not in {"exited", "missing", "ambiguous"}:
                overall = "running"
        return {
            "version": STATE_VERSION,
            "ok": overall == "running",
            "overall": overall,
            "pid": os.getpid(),
            "startedAt": self._started_at,
            "profile": self.config["profile"],
            "sessionMode": self.config["session"],
            "wechatMode": self.config["wechat"]["mode"],
            "browserDesktop": self.config["browserDesktop"],
            "webEnabled": self.config["web"]["enabled"],
            "ports": dict(self.config["ports"]),
            "session": session,
            "components": components,
            "control": control,
            "capabilities": capability_report(),
            "uiJobs": _job_counts(read_json(ui_jobs_file(self.environ), {})),
            "fatal": self._fatal,
            "restartRequired": self._configuration_dirty,
            "restartPending": self._reload_pending,
            "restartError": self._reload_error,
            "updateNotice": {**self._notice_status, "checkedAt": self._last_notice_check},
            "rememberedLogin": self._remembered_login.result,
            "bodyLogged": False,
        }

    def _reload_runtime_from_disk(self) -> None:
        with self._component_lock, self._status_lock:
            previous_full = copy.deepcopy(self.full_config)
            previous_linux = copy.deepcopy(self.config)
            stopped = False
            try:
                full = load_project_config(self.config_path)
                updated = self._validate_runtime_config(full)
                next_socket, next_token = control_paths(updated, environ=self.environ)
                if next_socket != self.control_socket or next_token != self.control_token:
                    raise ControlError(
                        "runtime_restart_required",
                        "control socket/token paths changed; restart the service externally",
                        409,
                    )
                self.lease.mark_recovery(reason='runtime_profile_switch')
                stopped = True
                self._stop_component("stream", reason="runtime_profile_switch")
                self._stop_component("web", reason="runtime_profile_switch")
                self._stop_component("bridge", reason="runtime_profile_switch")
                self._stop_component("kernel", reason="runtime_profile_switch")
                if self._session is not None:
                    self._session.stop()
                self._session = None
                self._components = {}
                self._fatal = ""
                self.full_config = full
                self.config = updated
                self.start_components()
                self._configuration_dirty = False
            except Exception as exc:
                self._reload_error = str(getattr(exc, "code", type(exc).__name__))
                if stopped:
                    for name in ('stream', 'web', 'bridge', 'kernel'):
                        self._stop_component(name, reason='runtime_rollback')
                    if self._session is not None:
                        self._session.stop()
                    self._session = None
                    self._components = {}
                    self.config = previous_linux
                    try:
                        # 桌面可直接向内核保存设置，服务启动快照不包含这些更新。
                        # 仅撤销启动参数。等子进程全部停止后再取最新业务配置。
                        rollback = load_project_config(self.config_path)
                        for key in ("linux", "server"):
                            if key in previous_full:
                                rollback[key] = previous_full[key]
                            else:
                                rollback.pop(key, None)
                        write_json(self.config_path, rollback)
                        self.full_config = rollback
                        self._fatal = ''
                        self.start_components()
                        self._configuration_dirty = False
                    except Exception:
                        self._fatal = 'runtime_rollback_failed'
            finally:
                self._reload_pending = False
                self._save_state()

    def diagnostics(self) -> dict[str, Any]:
        # 自检不操作微信。只在取快照时持锁，避免排在登录探测后，或让日志读取挡住健康检查。
        with self._status_lock:
            config = self.config
            env = self._base_env()
            result = self._read_status()
        probe = probe_environment(config, environ=env)
        result.update({
            "environment": probe.as_dict(),
            "logs": {
                name: _tail(self._component_log_path(name), 80)
                for name in ("supervisor", "kernel", "bridge", "web", "stream")
            },
            "bodyLogged": False,
        })
        return result

    def _check_login_window(self) -> None:
        with self._component_lock:
            # 自动登录和弹窗处理会持有跨进程写锁。仅状态展示复用接管信息，
            # 不缓存组件存活状态，也不把正在占用的窗口报告为可自动发送。
            with self._status_lock:
                self._maintenance_control = {**self.lease.snapshot(), "autoAllowed": False}
            try:
                self._remembered_login.tick(self._session, self._base_env(), self.lease)
                with self.lease.login_maintenance():
                    self._notice_status = probe_ui('dismiss-notice', self._session, self._base_env())
            finally:
                with self._status_lock:
                    self._maintenance_control = None

    def request_stop(self) -> None:
        self.stop_event.set()

    def run(self) -> int:
        if not sys.platform.startswith("linux"):
            raise SupervisorError("platform_unsupported", "the runtime supervisor requires Linux")
        self._lock = RuntimeLock(runtime_lock_file(environ=self.environ)).acquire()
        try:
            self._started_at = self.clock()
            self._control = self.control_server_factory(
                self.dispatch,
                socket_path=self.control_socket,
                token_path=self.control_token,
            )
            self._control.start()
            self.lease.mark_recovery(reason='runtime_started_requires_resume_check')
            self.start_components()
            while not self.stop_event.wait(1.0):
                self._recover_components()
                if self.clock() - self._last_notice_check >= 15:
                    try:
                        self._check_login_window()
                        self._last_notice_check = self.clock()
                    except ControlError as exc:
                        self._notice_status = {"status": "paused" if exc.code == 'manual_control_active' else "probe_failed",
                                               "reason": exc.code, "dismissed": False}
                        self._last_notice_check = self.clock()
                    except Exception:
                        self._notice_status = {"status": "probe_failed", "dismissed": False}
                        self._last_notice_check = self.clock()
                self._save_state()
                if self._fatal:
                    break
            return 0 if not self._fatal else 1
        finally:
            self.stop_event.set()
            for name in ("stream", "web", "bridge", "kernel"):
                try:
                    self._stop_component(name, reason="shutdown")
                except Exception:
                    # 单个组件无法回收时仍须关闭控制端并释放 runtime 锁。
                    pass
            if self._session is not None:
                try:
                    self._session.stop()
                except Exception:
                    pass
            if self._control is not None:
                self._control.stop()
            self._save_state()
            if self._lock is not None:
                self._lock.release()
                self._lock = None


def _job_counts(snapshot: Mapping[str, Any]) -> dict[str, int]:
    counts: dict[str, int] = {}
    jobs = snapshot.get('jobs', {})
    if isinstance(jobs, dict):
        jobs = jobs.values()
    elif not isinstance(jobs, list):
        return counts
    for job in jobs:
        if not isinstance(job, dict):
            continue
        status = str(job.get("status") or "unknown")
        counts[status] = counts.get(status, 0) + 1
    return counts


def load_supervisor(root: Path, *, environ: Mapping[str, str] | None = None) -> Supervisor:
    env = dict(os.environ if environ is None else environ)
    config_path = (
        Path(env["WHALE_CONFIG_HOME"]) / "config.json"
        if env.get("WHALE_CONFIG_HOME")
        else config_file(env)
    )
    full = load_project_config(config_path)
    return Supervisor(root, environ=env, full_config=full, config_path=config_path)


def run_supervisor(root: Path, *, environ: Mapping[str, str] | None = None) -> int:
    supervisor = load_supervisor(root, environ=environ)

    def _stop(_signum=None, _frame=None):
        supervisor.request_stop()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    return supervisor.run()


def request_runtime(
    action: str,
    payload: Mapping[str, Any] | None = None,
    *,
    socket_path: Path | None = None,
    token_path: Path | None = None,
    timeout: float = 10,
) -> dict[str, Any]:
    return ControlClient(
        socket_path=socket_path,
        token_path=token_path,
        timeout=timeout,
    ).request(action, payload)


if __name__ == "__main__":
    raise SystemExit(run_supervisor(Path(os.environ.get("WHALE_ROOT") or Path(__file__).resolve().parents[1])))
