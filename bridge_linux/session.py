"""Host-X11 and isolated Xvfb session backends for the Linux supervisor."""

from __future__ import annotations

import os
import shutil
import subprocess
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Mapping

from .app_control import start_managed_wechat
from .contracts import ProfileError, validate_linux_config
from .paths import runtime_home
from .state_store import secure_dir


class SessionError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


@dataclass
class SessionStatus:
    backend: str
    state: str
    display: str = ""
    display_backend: str = ""
    wechat: str = "not-started"
    wechat_owner: str = ""
    accessibility: str = "unknown"
    reason: str = ""
    components: dict[str, str] = field(default_factory=dict)

    def as_dict(self) -> dict[str, Any]:
        return {
            "backend": self.backend,
            "state": self.state,
            "display": self.display,
            "displayBackend": self.display_backend,
            "wechat": self.wechat,
            "wechatOwner": self.wechat_owner,
            "accessibility": self.accessibility,
            "reason": self.reason,
            "components": dict(self.components),
        }


@dataclass
class EnvironmentProbe:
    ok: bool
    checks: dict[str, dict[str, Any]]

    def as_dict(self) -> dict[str, Any]:
        return {"ok": self.ok, "checks": self.checks}


def _which(command: str) -> str:
    return str(shutil.which(command) or "")


def _proc_comm(pid: int) -> str:
    try:
        return (Path("/proc") / str(int(pid)) / "comm").read_text("utf-8").strip().lower()
    except (OSError, ValueError):
        return ""


def wechat_pids() -> list[int]:
    proc = Path("/proc")
    if not proc.is_dir():
        return []
    found = []
    try:
        entries = list(proc.iterdir())
    except OSError:
        return []
    for entry in entries:
        if entry.name.isdigit() and _proc_comm(int(entry.name)) in {"wechat", "weixin"}:
            found.append(int(entry.name))
    return sorted(found)


def probe_environment(
    config: Mapping[str, Any] | None = None,
    *,
    environ: Mapping[str, str] | None = None,
) -> EnvironmentProbe:
    env = os.environ if environ is None else environ
    profile = validate_linux_config(config, environ=env)
    checks: dict[str, dict[str, Any]] = {
        "executable": {
            "ok": Path(profile["wechat"]["executable"]).exists(),
            "value": profile["wechat"]["executable"],
            "required": profile["wechat"]["mode"] == "managed",
        },
        "display": {
            "ok": bool(env.get("DISPLAY") or env.get("WAYLAND_DISPLAY")),
            "value": str(env.get("DISPLAY") or env.get("WAYLAND_DISPLAY") or ""),
            "required": profile["session"] == "host-x11",
        },
        "dbus": {
            "ok": bool(env.get("DBUS_SESSION_BUS_ADDRESS")),
            "required": profile["session"] == "host-x11",
        },
        "xvfb": {
            "ok": bool(_which("Xvfb")),
            "required": profile["session"] == "xvfb",
        },
        "windowManager": {
            "ok": bool(_which(profile["sessionOptions"]["windowManager"])),
            "value": profile["sessionOptions"]["windowManager"],
            "required": profile["session"] == "xvfb",
        },
        "dbusDaemon": {
            "ok": bool(_which("dbus-daemon")),
            "required": profile["session"] == "xvfb",
        },
        "atspi": {
            "ok": bool(shutil.which("at-spi-bus-launcher") or _which("dbus-daemon")),
            "required": True,
        },
    }
    required_ok = all(
        item["ok"] or not item.get("required", False)
        for item in checks.values()
    )
    return EnvironmentProbe(ok=required_ok, checks=checks)


def _command_path(name: str, label: str) -> str:
    value = _which(name)
    if not value:
        raise SessionError("dependency_missing", f"{label} is not installed")
    return value


def _terminate(process: subprocess.Popen | None, timeout: float = 3.0) -> None:
    if process is None or process.poll() is not None:
        return
    try:
        process.terminate()
        process.wait(timeout=max(0.1, float(timeout)))
    except (OSError, subprocess.TimeoutExpired):
        try:
            process.terminate()
        except OSError:
            pass


def display_number(value: str) -> int:
    text = str(value or "").strip()
    if not text.startswith(":") or not text[1:].split(".", 1)[0].isdigit():
        return 0
    number = int(text[1:].split(".", 1)[0])
    return number if 1 <= number <= 999 else 0


def allocate_display(*, start: int = 99, end: int = 199) -> int:
    for number in range(start, end + 1):
        lock = Path(f"/tmp/.X{number}-lock")
        socket_path = Path(f"/tmp/.X11-unix/X{number}")
        if not lock.exists() and not socket_path.exists():
            return number
    raise SessionError("display_unavailable", "no free Xvfb display number")


class BaseSession:
    backend = "base"

    def __init__(self, config: Mapping[str, Any], *, environ: Mapping[str, str] | None = None):
        self.config = validate_linux_config(config, environ=environ)
        self.environ = dict(os.environ if environ is None else environ)
        self._status = SessionStatus(backend=self.backend, state="stopped")

    @property
    def display(self) -> str:
        return self._status.display

    @property
    def environment(self) -> dict[str, str]:
        result = dict(self.environ)
        if self.display:
            result["DISPLAY"] = self.display
        return result

    @property
    def managed_wechat(self) -> bool:
        return self.config["wechat"]["mode"] == "managed"

    def status(self) -> SessionStatus:
        process = getattr(self, "_wechat", None)
        if self.managed_wechat and process is not None:
            exited = process.poll() is not None
            self._status.wechat = "exited" if exited else "running"
            self._status.reason = "wechat_exited" if exited else ""
        return self._status

    def restart_wechat(self) -> dict[str, Any]:
        raise SessionError("wechat_restart_unsupported", "this session does not own WeChat")

    def start(self) -> SessionStatus:
        raise NotImplementedError

    def stop(self) -> None:
        raise NotImplementedError


class HostX11Session(BaseSession):
    backend = "host-x11"

    def __init__(self, config: Mapping[str, Any], *, environ: Mapping[str, str] | None = None):
        super().__init__(config, environ=environ)
        self._wechat: subprocess.Popen | None = None
        self._wechat_pid = 0

    def start(self) -> SessionStatus:
        display = str(self.environ.get("DISPLAY") or "").strip()
        if not display:
            raise SessionError("display_missing", "DISPLAY is required for host-x11")
        if not self.environ.get("DBUS_SESSION_BUS_ADDRESS"):
            raise SessionError("dbus_missing", "DBUS_SESSION_BUS_ADDRESS is required for host-x11")
        self._status.display = display
        self._status.display_backend = "host-x11"
        self._status.state = "running"
        self._status.components = {"display": "running", "dbus": "running"}
        pids = wechat_pids()
        if self.managed_wechat:
            self._start_managed()
        elif len(pids) == 1:
            self._wechat_pid = pids[0]
            self._status.wechat = "attached"
            self._status.wechat_owner = "user"
        elif not pids:
            self._status.wechat = "missing"
            self._status.wechat_owner = "user"
        else:
            self._status.wechat = "ambiguous"
            self._status.wechat_owner = "user"
            self._status.reason = "multiple_wechat_processes"
        self._status.accessibility = self._accessibility_state()
        return self._status

    def _start_managed(self) -> None:
        executable = str(self.config["wechat"]["executable"])
        try:
            self._wechat = start_managed_wechat(executable, self.environment)
            self._wechat_pid = int(self._wechat.pid)
        except (OSError, RuntimeError) as exc:
            raise SessionError("wechat_start_failed", str(exc)) from exc
        self._status.wechat = "running"
        self._status.wechat_owner = "supervisor"

    def _accessibility_state(self) -> str:
        if not _which("python3"):
            return "python_missing"
        return "probe-required"

    def restart_wechat(self) -> dict[str, Any]:
        if not self.managed_wechat:
            raise SessionError(
                "attached_wechat_not_owned",
                "the supervisor never restarts a WeChat process owned by the user",
            )
        _terminate(self._wechat)
        self._wechat = None
        self._wechat_pid = 0
        self._start_managed()
        return self._status.as_dict()

    def stop(self) -> None:
        if self.managed_wechat:
            _terminate(self._wechat)
        self._wechat = None
        self._wechat_pid = 0
        self._status.state = "stopped"


class XvfbSession(BaseSession):
    backend = "xvfb"

    def __init__(self, config: Mapping[str, Any], *, environ: Mapping[str, str] | None = None):
        super().__init__(config, environ=environ)
        self._display_number = 0
        self._xvfb: subprocess.Popen | None = None
        self._dbus: subprocess.Popen | None = None
        self._wm: subprocess.Popen | None = None
        self._wechat: subprocess.Popen | None = None
        self._dbus_address = ""
        self._dbus_pid = 0
        self._audio: subprocess.Popen | None = None

    def _start_audio(self) -> None:
        command = _command_path("pulseaudio", "PulseAudio")
        audio_dir = secure_dir(runtime_home(self.environ) / "pulse")
        socket = audio_dir / "native"
        self.environ["PULSE_SERVER"] = f"unix:{socket}"
        # Own a private server; never change the desktop user's audio server.
        self._audio = subprocess.Popen(
            [command, "-n", "--daemonize=no", "--use-pid-file=no",
             "--exit-idle-time=-1", "--log-target=stderr",
             f"--load=module-native-protocol-unix socket={socket}",
             "--load=module-null-sink sink_name=output",
             '--load=module-remap-source master=output.monitor source_name=whale_microphone'],
            env={**self.environment, "XDG_RUNTIME_DIR": str(audio_dir)},
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if self._audio.poll() is not None:
                raise SessionError("audio_exited", "private PulseAudio exited during startup")
            if socket.exists():
                return
            time.sleep(0.05)
        raise SessionError("audio_not_ready", "private PulseAudio socket did not appear")

    def status(self) -> SessionStatus:
        status = super().status()
        if self._audio is not None:
            running = self._audio.poll() is None
            status.components["audio"] = "running" if running else "exited"
            if not running and status.state == "running":
                status.state = "degraded"
                status.reason = "audio_exited"
        return status

    def _start_dbus(self) -> str:
        command = _command_path("dbus-daemon", "dbus-daemon")
        try:
            result = subprocess.run(
                [command, "--session", "--fork", "--print-address=1", "--print-pid=1"],
                check=False,
                capture_output=True,
                text=True,
                timeout=5,
                env=self.environment,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            raise SessionError("dbus_start_failed", type(exc).__name__) from exc
        lines = [line.strip() for line in result.stdout.splitlines() if line.strip()]
        address = next((line for line in lines if line.startswith("unix:")), "")
        pid = next((int(line) for line in lines if line.isdigit()), 0)
        if result.returncode != 0 or not address or not pid:
            raise SessionError("dbus_start_failed", "private D-Bus session did not start")
        self._dbus_address = address
        self._dbus_pid = pid
        # dbus-daemon --fork is not a child Popen. Keep a lightweight probe
        # handle so cleanup can stop only the PID returned by D-Bus.
        self._dbus = subprocess.Popen(
            ["/bin/sh", "-c", f"while kill -0 {pid} 2>/dev/null; do sleep 60; done"],
            env={**self.environment, "DBUS_SESSION_BUS_ADDRESS": address},
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return address

    def _start_xvfb(self) -> None:
        command = _command_path("Xvfb", "Xvfb")
        requested = display_number(self.config["sessionOptions"].get("display", ""))
        self._display_number = requested or allocate_display()
        display = f":{self._display_number}"
        screen = str(self.config["sessionOptions"].get("screen") or "1440x900x24")
        self._xvfb = subprocess.Popen(
            [
                command,
                display,
                "-screen",
                "0",
                screen,
                "-nolisten",
                "tcp",
                "-noreset",
            ],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        self._status.display = display
        deadline = time.monotonic() + 5
        socket_path = Path(f"/tmp/.X11-unix/X{self._display_number}")
        while time.monotonic() < deadline:
            if self._xvfb.poll() is not None:
                raise SessionError("xvfb_exited", "Xvfb exited during startup")
            if socket_path.exists():
                return
            time.sleep(0.05)
        raise SessionError("xvfb_not_ready", "Xvfb display socket did not appear")

    def _start_window_manager(self) -> None:
        name = str(self.config["sessionOptions"]["windowManager"])
        command = _command_path(name, name)
        self._wm = subprocess.Popen(
            [command],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env=self.environment,
            start_new_session=True,
        )

    def start(self) -> SessionStatus:
        if not self.managed_wechat:
            raise SessionError("profile_conflict", "Xvfb requires managed WeChat")
        self._status.state = "starting"
        self._start_xvfb()
        address = self._start_dbus()
        self.environ["DBUS_SESSION_BUS_ADDRESS"] = address
        self._start_window_manager()
        self._start_audio()
        self._status.state = "running"
        self._status.display_backend = "xvfb"
        self._status.components = {
            "xvfb": "running",
            "dbus": "running",
            "windowManager": "running",
            "audio": "running",
        }
        self._wechat = start_managed_wechat(
            str(self.config["wechat"]["executable"]),
            self.environment,
        )
        time.sleep(0.2)
        self._status.wechat = "running"
        self._status.wechat_owner = "supervisor"
        self._status.accessibility = "probe-required"
        return self._status

    def stop(self) -> None:
        _terminate(self._wechat)
        _terminate(self._audio)
        _terminate(self._wm)
        _terminate(self._xvfb)
        if self._dbus is not None:
            _terminate(self._dbus)
        if self._dbus_pid:
            try:
                subprocess.run(
                    ["kill", "-TERM", str(self._dbus_pid)],
                    check=False,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=3,
                )
            except (OSError, subprocess.SubprocessError):
                pass
        self._wechat = None
        self._audio = None
        self._wm = None
        self._xvfb = None
        self._dbus = None
        self._dbus_pid = 0
        self._status.state = "stopped"

    def restart_wechat(self) -> dict[str, Any]:
        _terminate(self._wechat)
        self._wechat = start_managed_wechat(
            str(self.config["wechat"]["executable"]),
            self.environment,
        )
        self._status.wechat = "running"
        self._status.wechat_owner = "supervisor"
        return self._status.as_dict()


def create_session(
    config: Mapping[str, Any],
    *,
    environ: Mapping[str, str] | None = None,
) -> BaseSession:
    normalized = validate_linux_config(config, environ=environ)
    if normalized["session"] == "host-x11":
        return HostX11Session(normalized, environ=environ)
    if normalized["session"] == "xvfb":
        return XvfbSession(normalized, environ=environ)
    raise ProfileError("session_invalid", "unsupported Linux session")
