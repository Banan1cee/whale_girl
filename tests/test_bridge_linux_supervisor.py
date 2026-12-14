import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux.contracts import validate_linux_config
from bridge_linux.session import SessionStatus
from bridge_linux.state_store import write_json
from bridge_linux.supervisor import Supervisor


class FakeProcess:
    def __init__(self, pid):
        self.pid = pid
        self.returncode = None

    def poll(self):
        return self.returncode

    def terminate(self):
        self.returncode = 0

    def wait(self, timeout=None):
        self.returncode = 0
        return 0


class FakeSession:
    @property
    def environment(self):
        return {"DISPLAY": ":99", "DBUS_SESSION_BUS_ADDRESS": "unix:path=/private/test-bus"}

    def __init__(self, config, environ=None):
        self._status = SessionStatus(
            backend=config["session"],
            state="stopped",
            wechat="managed",
            wechat_owner="supervisor",
        )

    def start(self):
        self._status.state = "running"
        return self._status

    def status(self):
        return self._status

    def stop(self):
        self._status.state = "stopped"

    def restart_wechat(self):
        self._status.state = "running"
        return self._status.as_dict()


class LinuxSupervisorLifecycleTests(unittest.TestCase):
    def test_start_components_owns_session_kernel_and_bridge(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-supervisor-"))
        config = validate_linux_config(
            {"profile": "server-headless"},
            environ={"WHALE_DATA_HOME": str(root / "data")},
        )
        supervisor = Supervisor(
            root,
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "WHALE_CONFIG_HOME": str(root / "config"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
            full_config={"linux": config},
            session_factory=FakeSession,
            popen=lambda *_args, **_kwargs: FakeProcess(4321),
        )
        supervisor._wait_kernel = lambda: True
        supervisor._wait_bridge = lambda: "running"
        supervisor._wait_port = lambda *_args, **_kwargs: True
        supervisor.start_components()
        self.assertTrue(
            supervisor._components["kernel"].spec.log_path.is_relative_to(root / "data")
        )
        self.assertEqual(supervisor.status()["overall"], "running")
        self.assertTrue(supervisor.status()["components"]["kernel"]["running"])
        self.assertTrue(supervisor.status()["components"]["bridge"]["running"])
        self.assertEqual(supervisor._components["bridge"].spec.env["DISPLAY"], ":99")
        self.assertEqual(
            supervisor._components["bridge"].spec.env["DBUS_SESSION_BUS_ADDRESS"],
            "unix:path=/private/test-bus",
        )
        for name in ("stream", "web", "bridge", "kernel"):
            supervisor._stop_component(name, reason="test")
        supervisor._session.stop()

    def test_reload_applies_saved_linux_config_only_when_control_path_is_stable(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-reload-"))
        config_path = root / "config" / "config.json"
        config = validate_linux_config(
            {"profile": "server-headless"},
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
        )
        write_json(config_path, {"linux": config})
        supervisor = Supervisor(
            root,
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "WHALE_CONFIG_HOME": str(root / "config"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
            full_config={"linux": config},
            config_path=config_path,
            session_factory=FakeSession,
            popen=lambda *_args, **_kwargs: FakeProcess(6789),
        )
        supervisor._wait_kernel = lambda: True
        supervisor._wait_bridge = lambda: "running"
        supervisor._wait_port = lambda *_args, **_kwargs: True
        supervisor.start_components()
        updated = validate_linux_config(
            {"profile": "server-headless", "restart": {"maxAttempts": 5}},
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
        )
        write_json(config_path, {"linux": updated})
        supervisor._reload_runtime_from_disk()
        self.assertEqual(supervisor.config["restart"]["maxAttempts"], 5)
        self.assertEqual(supervisor.status()["restartError"], "")
        self.assertFalse(supervisor.status()["restartRequired"])
        for name in ("stream", "web", "bridge", "kernel"):
            supervisor._stop_component(name, reason="test")
        if supervisor._session:
            supervisor._session.stop()

    def test_linux_config_save_marks_restart_required_and_runtime_restart_is_scheduled(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-dirty-"))
        supervisor = Supervisor(
            root,
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "WHALE_CONFIG_HOME": str(root / "config"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
            full_config={"linux": {"profile": "server-headless"}},
            session_factory=FakeSession,
            sleep=lambda _seconds: None,
        )
        supervisor._http_json = lambda *_args, **_kwargs: {"ok": True, "saved": True}
        saved = supervisor.dispatch("config-save", {
            "path": "/api/config",
            "body": {"patch": {"linux.profile": "server-browser"}},
        })
        self.assertTrue(saved["linuxRestartRequired"])
        self.assertTrue(supervisor.status()["restartRequired"])
        called = threading.Event()

        def reload():
            supervisor._reload_pending = False
            called.set()

        supervisor._reload_runtime_from_disk = reload
        scheduled = supervisor.dispatch("restart-runtime", {"confirm": True})
        self.assertTrue(scheduled["scheduled"])
        self.assertTrue(called.wait(2))


if __name__ == "__main__":
    unittest.main()
