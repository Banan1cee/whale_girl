"""Exercise the actual Node listener on Linux without opening TCP or WeChat."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

from bridge_linux.kernel_ipc import KernelEndpoint


class KernelSocketTests(unittest.TestCase):
    def test_credentials_are_consumed_once(self):
        session = KernelEndpoint("/tmp/example/kernel.sock", "a" * 64, 123)
        env = session.environment()
        self.assertEqual(KernelEndpoint.consume(env), session)
        self.assertEqual(env, {})
        self.assertNotIn(session.key, repr(session))
        with self.assertRaises(ValueError):
            KernelEndpoint.consume({"WHALE_DESKTOP_PID": "1"})

    def test_bridge_ipc_transport_failure_never_falls_back_to_tcp(self):
        from bridge_linux import daemon

        endpoint = KernelEndpoint("/tmp/example/kernel.sock", "a" * 64, 123)
        with mock.patch.object(daemon, "_endpoint", endpoint), \
             mock.patch.object(KernelEndpoint, "request", side_effect=OSError("gone")), \
             mock.patch.object(daemon.urllib.request, "build_opener",
                               side_effect=AssertionError("TCP fallback")) as tcp:
            with self.assertRaises(RuntimeError):
                daemon._post(
                    "/webhook/wechat",
                    {"text": "fixture"},
                    base_url="http://127.0.0.1:8787",
                )
        tcp.assert_not_called()

    def test_bridge_ipc_mode_requires_endpoint_instead_of_using_tcp(self):
        from bridge_linux import daemon

        with mock.patch.dict(os.environ, {"WHALE_DESKTOP_IPC": "1"}, clear=False), \
             mock.patch.object(daemon, "_endpoint", None), \
             mock.patch.object(daemon.urllib.request, "build_opener",
                               side_effect=AssertionError("TCP fallback")) as tcp:
            with self.assertRaises(RuntimeError):
                daemon._get("/api/reminders/due")
        tcp.assert_not_called()

    def test_bridge_run_refuses_ipc_without_session_before_http_setup(self):
        from bridge_linux import daemon

        endpoint = KernelEndpoint("/tmp/example/kernel.sock", "a" * 64, 123)
        with mock.patch.dict(os.environ, {"WHALE_DESKTOP_IPC": "1"}, clear=True), \
             mock.patch.object(daemon, "_endpoint", endpoint), \
             mock.patch.object(
                 daemon,
                 "check_client_version",
                 side_effect=AssertionError("HTTP/client setup must not run"),
             ) as gate:
            with self.assertRaises(RuntimeError):
                daemon.run()
        gate.assert_not_called()

    def test_explicit_http_url_remains_supported_when_ipc_is_disabled(self):
        from bridge_linux import daemon

        class Response:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def read(self):
                return b'{"ok": true}'

        opener = mock.Mock()
        opener.open.return_value = Response()
        with mock.patch.dict(os.environ, {"WHALE_BOT_URL": "http://127.0.0.1:9999"}, clear=True), \
             mock.patch.object(daemon, "_endpoint", None), \
             mock.patch.object(
                 daemon,
                 "kernel_base_url",
                 return_value="http://127.0.0.1:9999",
             ), \
             mock.patch.object(
                 daemon.urllib.request,
                 "build_opener",
                 return_value=opener,
             ) as build:
            result = daemon._post("/api/bridge/heartbeat", {"fixture": True})
        self.assertEqual(result, {"ok": True})
        build.assert_called_once()
        self.assertEqual(
            opener.open.call_args.args[0].full_url,
            "http://127.0.0.1:9999/api/bridge/heartbeat",
        )

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("node"), "Linux and Node required")
    def test_supervised_socket_heartbeat_and_peer_identity(self):
        root = Path(__file__).resolve().parents[1]
        session = KernelEndpoint.create()
        self.addCleanup(session.cleanup)
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "config.json").write_text(json.dumps({"watchConfig": False,
                "deepseek": {"mock": True}}), encoding="utf-8")
            env = {**os.environ, **session.environment(), "WHALE_CONTROL_STDIN": "1",
                   "WHALE_DATA_HOME": tmp, "WHALE_CONFIG_HOME": tmp}
            with subprocess.Popen(["node", "server.js", "--desktop-ipc"], cwd=root, env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.DEVNULL) as child:
                try:
                    endpoint = KernelEndpoint(session.path, session.key, child.pid)
                    until = time.monotonic() + 15
                    while not Path(session.path).is_socket() and time.monotonic() < until:
                        self.assertIsNone(child.poll())
                        time.sleep(0.05)
                    self.assertFalse(Path(tmp, "server-port.txt").exists())
                    headers = {"Content-Type": "application/json", "X-Bot-Token": "change-me-wechat"}
                    status, raw = endpoint.request("POST", "/api/bridge/heartbeat", b"{}", headers, 5)
                    self.assertEqual(status, 200)
                    self.assertTrue(json.loads(raw)["ok"])
                    wrong = KernelEndpoint(session.path, session.key, child.pid + 1)
                    with self.assertRaises(PermissionError):
                        wrong.request("GET", "/healthz", None, {}, 5)
                    child.stdin.close()
                    self.assertEqual(child.wait(timeout=10), 0)
                finally:
                    if child.poll() is None:
                        child.kill()


if __name__ == "__main__":
    unittest.main()
