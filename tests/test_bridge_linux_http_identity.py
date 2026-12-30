"""Local HTTP must never use another installation's Node process."""
import json
import os
import shutil
import socket
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from bridge_linux import daemon
from bridge_linux.kernel_http import LocalKernel
from bridge_linux.runtime_control import ControlError
from bridge_linux.supervisor import Supervisor, SupervisorError


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which("node"), "Node required")
class HttpOwnershipTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="whale-http-owner-")
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            self.port = probe.getsockname()[1]
        self.a = self.service("a")
        self.b = self.service("b")
        self.first = self.a._start_component("kernel")
        self.assertTrue(self.a._wait_kernel(12))
        self.assertEqual(self.a._http_json("GET", "/api/status")["pid"], self.first.pid)

    def service(self, name):
        home = self.root / name
        home.mkdir()
        cfg = {"linux": {"profile": "desktop", "ports": {"kernel": self.port}},
               "server": {"host": "127.0.0.1", "allowRemote": False},
               "deepseek": {"mock": True}, "env": {"autoDetect": False},
               "reminder": {"enabled": False, "maxPerDay": 7}, "watchConfig": False}
        config = home / "config.json"
        config.write_text(json.dumps(cfg), encoding="utf-8")
        env = {k: v for k, v in os.environ.items() if k.upper() in (
            "PATH", "SYSTEMROOT", "WINDIR", "TEMP", "TMP", "COMSPEC", "PATHEXT")}
        env.update(HOME=str(home), USERPROFILE=str(home), WHALE_CONFIG_HOME=str(home),
                   WHALE_DATA_HOME=str(home), XDG_RUNTIME_DIR=str(home / "run"))

        def start(argv, **kw):
            if "server.js" not in argv:
                self.fail("bridge must not start on a different kernel")
            return subprocess.Popen(argv, **kw)

        session = Mock(environment={})
        session.status.return_value.as_dict.return_value = {}
        runtime = Supervisor(ROOT, environ=env, config_path=config, full_config=cfg,
                             session_factory=lambda *a, **kw: session, popen=start)
        self.addCleanup(runtime._stop_component, "kernel")
        return runtime

    @staticmethod
    def disk(runtime):
        return json.loads(runtime.config_path.read_text(encoding="utf-8"))["reminder"]["maxPerDay"]

    @staticmethod
    def save(runtime, value):
        return runtime.dispatch("config-save", {"path": "/api/config",
                                "body": {"patch": {"reminder.maxPerDay": value}}})

    def test_same_port_never_reports_ready_or_starts_bridge(self):
        with patch("bridge_linux.session.wechat_pids", return_value=[]):
            with self.assertRaises(SupervisorError) as failed:
                self.b.start_components()
        self.assertEqual(failed.exception.code, "component_not_ready")
        second = self.b._components["kernel"]
        self.assertNotEqual(second.process.poll(), None)
        self.assertNotIn("bridge", self.b._components)
        self.assertFalse(self.b._wait_kernel(1))
        self.assertIn("EADDRINUSE", second.spec.log_path.read_text(encoding="utf-8"))

    def test_stopped_kernel_does_not_route_configuration_or_bridge_to_other_root(self):
        self.assertTrue(self.save(self.b, 8)["ok"])
        self.assertEqual((self.disk(self.a), self.disk(self.b)), (7, 8))
        with patch.dict(os.environ, self.b._base_env(), clear=True):
            with self.assertRaises(RuntimeError):
                daemon._get("/api/status")
            with self.assertRaises(RuntimeError):
                daemon._post("/api/config", {"patch": {"reminder.maxPerDay": 9}})
        self.assertEqual(self.disk(self.a), 7)
        with patch.dict(os.environ, self.a._base_env(), clear=True):
            self.assertEqual(daemon._get("/api/status")["pid"], self.first.pid)
        self.a._stop_component("kernel")
        self.b._start_component("kernel")
        self.assertTrue(self.b._wait_kernel(12))
        self.assertTrue(self.save(self.b, 10)["ok"])
        self.assertEqual((self.disk(self.a), self.disk(self.b)), (7, 10))

    def test_lost_http_response_after_write_never_replays_offline(self):
        request = LocalKernel.request

        def lose_response(*args, **kwargs):
            status, _ = request(*args, **kwargs)
            self.assertEqual(status, 200)
            raise OSError("lost response")

        with patch.object(LocalKernel, "request", autospec=True, side_effect=lose_response) as sent, \
                patch.object(self.a, "_local_configuration") as offline:
            with self.assertRaises(ControlError) as error:
                self.save(self.a, 12)
            self.assertEqual(error.exception.code, "kernel_disconnected")
            sent.assert_called_once()
            offline.assert_not_called()
        self.assertEqual((self.disk(self.a), self.disk(self.b)), (12, 7))

    def test_replaced_instance_marker_is_rejected_before_saving(self):
        file = self.a.config_path.parent / ".data.lock"
        raw = file.read_bytes()
        other = json.loads(raw)
        other["instanceId"] = "0" * 32
        with patch.object(self.a, "_local_configuration") as offline:
            try:
                file.write_text(json.dumps(other), encoding="utf-8")
                with self.assertRaises(ControlError):
                    self.save(self.a, 11)
            finally:
                file.write_bytes(raw)
            offline.assert_not_called()
        self.assertEqual(self.disk(self.a), 7)


if __name__ == "__main__":
    unittest.main()
