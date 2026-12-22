import ast
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "bridge"
if str(BRIDGE) not in sys.path:
    sys.path.insert(0, str(BRIDGE))

import config as bridge_config
import desktop_pipe as dp
import http_client


PIPE = r"\\.\pipe\whale-" + ("0123456789abcdef" * 2)
KEY = "abcdef0123456789" * 4
PID = 4242


def endpoint(pipe=PIPE, key=KEY, pid=PID):
    return dp.DesktopPipeEndpoint(pipe=pipe, key=key, pid=pid)


def valid_environment():
    return dp.DesktopEnvironment(present=True, endpoint=endpoint())


def http_response(status=200, reason="OK", headers=None, body=b""):
    headers = dict(headers or {})
    lower = {name.lower() for name in headers}
    if "content-length" not in lower and "transfer-encoding" not in lower:
        headers["Content-Length"] = str(len(body))
    headers.setdefault("Connection", "close")
    lines = ["HTTP/1.1 %d %s" % (status, reason)]
    lines.extend("%s: %s" % item for item in headers.items())
    return ("\r\n".join(lines) + "\r\n\r\n").encode("latin-1") + body


def parse_request(raw):
    head, body = bytes(raw).split(b"\r\n\r\n", 1)
    lines = head.decode("latin-1").split("\r\n")
    method, target, version = lines[0].split(" ", 2)
    headers = {}
    for line in lines[1:]:
        name, value = line.split(":", 1)
        headers[name.strip().lower()] = value.strip()
    return method, target, version, headers, body


class FakeConnection:
    def __init__(self, response=b"", *, raise_on_read=None):
        self.data = bytearray(response)
        self.raise_on_read = raise_on_read
        self.written = bytearray()
        self.write_deadline = None
        self.read_deadlines = []
        self.closed = False

    def write_all(self, data, deadline):
        self.written.extend(data)
        self.write_deadline = deadline

    def read_chunk(self, deadline, size=dp.READ_CHUNK_SIZE):
        self.read_deadlines.append(deadline)
        if self.raise_on_read is not None:
            raise self.raise_on_read
        if not self.data:
            return b""
        piece = bytes(self.data[:size])
        del self.data[:size]
        return piece

    def close(self):
        self.closed = True


class QueueConnection(FakeConnection):
    def __init__(self, initial=b""):
        super().__init__()
        self.chunks = queue.Queue()
        self.leftover = b""
        if initial:
            self.chunks.put(bytes(initial))

    def feed(self, data):
        self.chunks.put(bytes(data))

    def read_chunk(self, deadline, size=dp.READ_CHUNK_SIZE):
        self.read_deadlines.append(deadline)
        if self.leftover:
            piece, self.leftover = self.leftover[:size], self.leftover[size:]
            return piece
        if self.closed:
            return b""
        data = self.chunks.get(timeout=2)
        if data is None:
            self.closed = True
            return b""
        self.leftover = data
        return self.read_chunk(deadline, size)

    def close(self):
        super().close()
        while True:
            try:
                self.chunks.get_nowait()
            except queue.Empty:
                break
        self.chunks.put(None)


class EnvironmentTests(unittest.TestCase):
    def test_capture_pops_all_credentials_before_other_environment(self):
        env = {
            "WHALE_DESKTOP_PIPE": PIPE,
            "WHALE_DESKTOP_KEY": KEY,
            "WHALE_DESKTOP_PID": str(PID),
            "KEEP_ME": "1",
        }
        parsed = dp.capture_desktop_environment(env)
        self.assertTrue(parsed.valid)
        self.assertEqual(parsed.endpoint.pipe, PIPE)
        self.assertEqual(parsed.endpoint.key, KEY)
        self.assertEqual(parsed.endpoint.pid, PID)
        self.assertEqual(env, {"KEEP_ME": "1"})

    def test_partial_or_invalid_environment_is_removed_and_fails_closed(self):
        cases = (
            {"WHALE_DESKTOP_KEY": KEY},
            {"WHALE_DESKTOP_PIPE": PIPE, "WHALE_DESKTOP_KEY": KEY},
            {"WHALE_DESKTOP_PIPE": r"\\.\pipe\whale-" + "A" * 32,
             "WHALE_DESKTOP_KEY": KEY, "WHALE_DESKTOP_PID": str(PID)},
            {"WHALE_DESKTOP_PIPE": PIPE,
             "WHALE_DESKTOP_KEY": "A" * 64, "WHALE_DESKTOP_PID": str(PID)},
            {"WHALE_DESKTOP_PIPE": PIPE,
             "WHALE_DESKTOP_KEY": "a" * 63, "WHALE_DESKTOP_PID": str(PID)},
            {"WHALE_DESKTOP_PIPE": PIPE,
             "WHALE_DESKTOP_KEY": KEY, "WHALE_DESKTOP_PID": "0"},
        )
        for case in cases:
            with self.subTest(keys=sorted(case)):
                env = dict(case)
                parsed = dp.capture_desktop_environment(env)
                self.assertTrue(parsed.present)
                self.assertFalse(parsed.valid)
                self.assertEqual(env, {})
                self.assertNotIn(KEY, parsed.error or "")
                self.assertNotIn(PIPE, parsed.error or "")
                self.assertNotIn(str(PID), parsed.error or "")

    def test_read_does_not_mutate_and_repr_hides_credentials(self):
        env = {
            "WHALE_DESKTOP_PIPE": PIPE,
            "WHALE_DESKTOP_KEY": KEY,
            "WHALE_DESKTOP_PID": str(PID),
        }
        parsed = dp.read_desktop_environment(env)
        self.assertTrue(parsed.valid)
        self.assertEqual(set(env), set(dp.DESKTOP_ENV_NAMES))
        rendered = repr(parsed.endpoint) + str(parsed.endpoint) + repr(parsed)
        self.assertNotIn(KEY, rendered)
        self.assertNotIn(PIPE, rendered)
        self.assertNotIn(str(PID), rendered)

    def test_real_os_environ_credentials_are_not_inherited_by_child(self):
        script = r"""
import os
import subprocess
import sys

sys.path.insert(0, sys.argv[1])
import desktop_pipe

parsed = desktop_pipe.capture_desktop_environment()
assert parsed.valid
assert all(name not in os.environ for name in desktop_pipe.DESKTOP_ENV_NAMES)
child = subprocess.run(
    [sys.executable, "-B", "-c",
     "import os; print(','.join(k for k in "
     "('WHALE_DESKTOP_PIPE','WHALE_DESKTOP_KEY','WHALE_DESKTOP_PID') "
     "if k in os.environ))"],
    capture_output=True,
    text=True,
    check=True,
)
assert child.stdout.strip() == ""
"""
        env = os.environ.copy()
        env.update({
            "WHALE_DESKTOP_PIPE": PIPE,
            "WHALE_DESKTOP_KEY": KEY,
            "WHALE_DESKTOP_PID": str(PID),
        })
        result = subprocess.run(
            [sys.executable, "-B", "-c", script, str(BRIDGE)],
            cwd=str(ROOT),
            env=env,
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_engine_consumes_credentials_before_subprocess_capable_imports(self):
        tree = ast.parse((BRIDGE / "engine.py").read_text(encoding="utf-8"))
        capture_line = next(
            node.lineno
            for node in tree.body
            if isinstance(node, ast.Assign)
            and any(
                isinstance(target, ast.Name) and target.id == "DESKTOP_ENVIRONMENT"
                for target in node.targets
            )
        )
        imported = {
            node.module
            for node in tree.body
            if isinstance(node, ast.ImportFrom) and node.lineno < capture_line
        }
        self.assertNotIn("reminder_watch", imported)
        self.assertNotIn("voice_reply", imported)
        self.assertNotIn("app", imported)
        self.assertFalse(any(name and name.startswith("wechatauto") for name in imported))

    def test_transport_mode_matrix_has_no_implicit_http_when_pipe_is_invalid_or_present(self):
        env = valid_environment()
        self.assertEqual(dp.resolve_transport_mode(env, {}, platform="nt"), "desktop_pipe")
        self.assertEqual(dp.resolve_transport_mode(env, {}, platform="posix"), "http")
        self.assertEqual(
            dp.resolve_transport_mode(env, {"WHALE_BOT_URL": "http://localhost:9/webhook/wechat"}, "nt"),
            "http",
        )
        invalid = dp.DesktopEnvironment(present=True, error="desktop pipe key is invalid")
        self.assertEqual(dp.resolve_transport_mode(invalid, {}, platform="nt"), "invalid")
        self.assertEqual(dp.resolve_transport_mode(dp.DesktopEnvironment(), {}, platform="nt"), "http")


class ThreadLocalHTTPTests(unittest.TestCase):
    def test_pipe_mode_uses_pipe_and_never_creates_requests_session(self):
        pipe = Mock()
        pipe.get.return_value = "pipe-response"
        requests = Mock()
        requests.Session.side_effect = AssertionError("requests.Session must not be used in pipe mode")
        with patch.object(http_client, "DesktopPipeClient", return_value=pipe):
            with patch.dict(sys.modules, {"requests": requests}):
                client = http_client.ThreadLocalHTTP(
                    desktop_environment=valid_environment(), platform="nt"
                )
                self.assertEqual(client.transport_mode, "desktop_pipe")
                self.assertEqual(
                    client.get("http://localhost/healthz", timeout=3, allow_redirects=False),
                    "pipe-response",
                )
                pipe.get.assert_called_once_with(
                    "http://localhost/healthz", timeout=3, allow_redirects=False
                )
                client.close()
        requests.Session.assert_not_called()

    def test_invalid_pipe_configuration_fails_closed_without_tcp_fallback(self):
        requests = Mock()
        requests.Session.side_effect = AssertionError("TCP fallback is forbidden")
        environment = dp.DesktopEnvironment(present=True, error="desktop pipe key is invalid")
        with patch.dict(sys.modules, {"requests": requests}):
            client = http_client.ThreadLocalHTTP(
                desktop_environment=environment, platform="nt"
            )
            self.assertEqual(client.transport_mode, "invalid")
            with self.assertRaises(dp.DesktopPipeConfigError):
                client.get("http://localhost/healthz", timeout=3)
        requests.Session.assert_not_called()

    def test_explicit_http_uses_requests_session(self):
        session = Mock()
        requests = Mock()
        requests.Session.return_value = session
        with patch.dict(os.environ, {"WHALE_BOT_URL": "http://localhost:9999/webhook/wechat"}):
            with patch.dict(sys.modules, {"requests": requests}):
                client = http_client.ThreadLocalHTTP(
                    desktop_environment=valid_environment(), platform="nt"
                )
                self.assertEqual(client.transport_mode, "http")
                client.get("http://localhost:9999/healthz", timeout=3)
                client.post("http://localhost:9999/webhook/wechat", json={"ok": True})
                client.close()
        requests.Session.assert_called_once()
        self.assertFalse(session.trust_env)
        session.get.assert_called_once()
        session.post.assert_called_once()
        session.close.assert_called_once()

    def test_non_windows_import_does_not_load_windll(self):
        script = r"""
import ctypes
import sys

def blocked(*args, **kwargs):
    raise AssertionError("WinDLL was loaded")

ctypes.WinDLL = blocked
sys.path.insert(0, sys.argv[1])
import desktop_pipe
import http_client

endpoint = desktop_pipe.DesktopPipeEndpoint(
    r"\\.\pipe\whale-" + "0" * 32,
    "a" * 64,
    42,
)
environment = desktop_pipe.DesktopEnvironment(present=True, endpoint=endpoint)
assert desktop_pipe.resolve_transport_mode(environment, {}, platform="posix") == "http"
client = http_client.ThreadLocalHTTP(desktop_environment=environment, platform="posix")
assert client.transport_mode == "http"
assert "desktop_pipe_windows" not in sys.modules
"""
        result = subprocess.run(
            [sys.executable, "-B", "-c", script, str(BRIDGE)],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


class ConfigIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="whale-bridge-config-")
        self.addCleanup(self.tmp.cleanup)
        environment = patch.dict(os.environ)
        environment.start()
        self.addCleanup(environment.stop)
        for name in ("WHALE_BOT_URL", *dp.DESKTOP_ENV_NAMES):
            os.environ.pop(name, None)
        self.http = Mock()
        for target in (
            patch.object(bridge_config, "ROOT", self.tmp.name),
            patch.object(bridge_config, "DESKTOP_ENVIRONMENT", valid_environment()),
            patch.object(bridge_config, "LOCAL_HTTP", self.http),
            patch.object(bridge_config, "log", Mock()),
            patch.object(bridge_config, "log_error", Mock()),
        ):
            target.start()
            self.addCleanup(target.stop)

    def test_pipe_mode_uses_logical_url_and_checks_delivered_pid_and_token(self):
        self.http.get.side_effect = [
            Mock(status_code=200, json=lambda: {
                "ok": True, "up": True, "service": "whale-girl", "pid": PID,
            }),
            Mock(status_code=200),
        ]
        with patch.object(bridge_config, "resolve_transport_mode", return_value="desktop_pipe"):
            self.assertEqual(
                bridge_config.build_bot_url({}),
                "http://localhost/webhook/wechat",
            )
            ready = bridge_config.wait_for_server(
                "http://localhost/webhook/wechat",
                timeout=5,
                cfg={},
                token="fixture-token",
            )
        self.assertEqual(ready, "http://localhost/webhook/wechat")
        health, auth = self.http.get.call_args_list
        self.assertEqual(health.args[0], "http://localhost/healthz")
        self.assertFalse(health.kwargs["allow_redirects"])
        self.assertEqual(auth.args[0], "http://localhost/webhook/wechat")
        self.assertEqual(auth.kwargs["headers"]["x-bot-token"], "fixture-token")
        self.assertFalse(auth.kwargs["allow_redirects"])
        self.assertFalse(bridge_config.log_error.called)

    def test_pipe_mode_rejects_wrong_health_pid_without_sending_token(self):
        self.http.get.return_value = Mock(status_code=200, json=lambda: {
            "ok": True, "up": True, "service": "whale-girl", "pid": PID + 1,
        })
        clock = {"now": 100.0}

        def sleep(seconds):
            clock["now"] += seconds + 10

        with patch.object(bridge_config, "resolve_transport_mode", return_value="desktop_pipe"):
            with patch("time.monotonic", side_effect=lambda: clock["now"]), \
                    patch("time.sleep", side_effect=sleep):
                ready = bridge_config.wait_for_server(
                    "http://localhost/webhook/wechat",
                    timeout=5,
                    cfg={},
                    token="fixture-token",
                )
        self.assertFalse(ready)
        self.assertEqual(self.http.get.call_count, 1)
        self.assertTrue(bridge_config.log_error.called)

    def test_invalid_pipe_mode_fails_closed_without_http_calls(self):
        with patch.object(bridge_config, "resolve_transport_mode", return_value="invalid"):
            ready = bridge_config.wait_for_server(
                "http://localhost/webhook/wechat",
                timeout=5,
                cfg={},
                token="fixture-token",
            )
        self.assertFalse(ready)
        self.http.get.assert_not_called()
        self.assertIn("拒绝回落到 TCP", str(bridge_config.log_error.call_args))

    def test_explicit_whale_bot_url_is_preserved(self):
        explicit = "http://localhost:9999/webhook/wechat"
        os.environ["WHALE_BOT_URL"] = explicit
        self.http.get.return_value = Mock(status_code=200, json=lambda: {
            "ok": True, "up": True, "service": "whale-girl", "pid": 77,
        })
        self.assertEqual(bridge_config.build_bot_url({}), explicit)
        self.assertEqual(
            bridge_config.wait_for_server(explicit, timeout=5, cfg={}, token="fixture"),
            explicit,
        )
        self.assertEqual(self.http.get.call_count, 1)


class DesktopPipeClientTests(unittest.TestCase):
    def client_with(self, connection, calls=None):
        def factory(ep, deadline):
            if calls is not None:
                calls.append((ep, deadline))
            return connection
        return dp.DesktopPipeClient(endpoint(), connection_factory=factory)

    def test_get_prepares_params_headers_host_key_and_binary_response(self):
        response_body = bytes(range(256))
        conn = FakeConnection(http_response(
            headers={"Content-Type": "application/octet-stream"},
            body=response_body,
        ))
        calls = []
        client = self.client_with(conn, calls)
        response = client.get(
            "http://127.0.0.1:8787/api/demo",
            params={"q": ["a b", "c&d"]},
            headers={
                "x-bot-token": "fixture-token",
                "Host": "evil.invalid",
                "X-Whale-Desktop-Key": "bad-key",
            },
            timeout=5,
            allow_redirects=False,
        )
        method, target, version, headers, body = parse_request(conn.written)
        self.assertEqual((method, target, version), ("GET", "/api/demo?q=a+b&q=c%26d", "HTTP/1.1"))
        self.assertEqual(headers["host"], "localhost")
        self.assertEqual(headers["connection"], "close")
        self.assertEqual(headers["x-whale-desktop-key"], KEY)
        self.assertEqual(headers["x-bot-token"], "fixture-token")
        self.assertEqual(headers["content-length"], "0")
        self.assertNotIn("evil.invalid", str(headers))
        self.assertNotIn("bad-key", str(headers))
        self.assertEqual(body, b"")
        self.assertEqual(response.status_code, 200)
        self.assertTrue(response.ok)
        self.assertEqual(response.content, response_body)
        self.assertEqual(response.headers.get("CONTENT-TYPE"), "application/octet-stream")
        self.assertTrue(conn.closed)
        self.assertEqual(len(calls), 1)

    def test_post_json_uses_requests_preparation_and_response_api(self):
        response_body = b'{"ok": true}'
        conn = FakeConnection(http_response(
            headers={"Content-Type": "application/json; charset=utf-8"},
            body=response_body,
        ))
        client = self.client_with(conn)
        response = client.post(
            "http://localhost/api/bridge/heartbeat",
            json={"platform": "wechat", "uia": True},
            headers={"x-bot-token": "fixture-token", "x-whale-bridge": "1"},
            timeout=8,
            allow_redirects=False,
        )
        method, target, _, headers, body = parse_request(conn.written)
        self.assertEqual((method, target), ("POST", "/api/bridge/heartbeat"))
        self.assertEqual(headers["content-type"], "application/json")
        self.assertEqual(headers["content-length"], str(len(body)))
        self.assertEqual(json.loads(body.decode("utf-8")), {"platform": "wechat", "uia": True})
        self.assertEqual(headers["host"], "localhost")
        self.assertEqual(headers["connection"], "close")
        self.assertEqual(headers["x-whale-desktop-key"], KEY)
        self.assertEqual(headers["x-bot-token"], "fixture-token")
        self.assertEqual(headers["x-whale-bridge"], "1")
        self.assertEqual(response.json(), {"ok": True})
        self.assertIn("ok", response.text)
        response.raise_for_status()
        self.assertTrue(conn.closed)

    def test_post_binary_request_and_binary_response_are_byte_exact(self):
        request_body = bytes(range(256))
        response_body = request_body[::-1]
        conn = FakeConnection(http_response(
            headers={"Content-Type": "application/octet-stream"},
            body=response_body,
        ))
        client = self.client_with(conn)
        response = client.post(
            "http://localhost/binary",
            data=request_body,
            headers={"Content-Type": "application/octet-stream"},
            timeout=5,
        )
        _, _, _, headers, body = parse_request(conn.written)
        self.assertEqual(headers["content-type"], "application/octet-stream")
        self.assertEqual(headers["content-length"], str(len(request_body)))
        self.assertEqual(body, request_body)
        self.assertEqual(response.content, response_body)

    def test_streaming_response_is_incremental_and_releases_pipe(self):
        body = b"01234567"
        header = b"HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n"
        conn = QueueConnection(header + body[:4])
        client = self.client_with(conn)
        response = client.get("http://localhost/stream", stream=True, timeout=5)
        iterator = response.iter_content(4)
        self.assertEqual(next(iterator), b"0123")
        self.assertFalse(conn.closed)
        conn.feed(body[4:])
        self.assertEqual(list(iterator), [b"4567"])
        self.assertTrue(conn.closed)

    def test_stream_context_manager_closes_unconsumed_pipe(self):
        header = b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n"
        conn = QueueConnection(header)
        client = self.client_with(conn)
        with client.get("http://localhost/stream", stream=True, timeout=5) as response:
            self.assertEqual(response.status_code, 200)
            self.assertFalse(conn.closed)
        self.assertTrue(conn.closed)

    def test_stream_response_supports_response_json_and_uncapped_iteration(self):
        body = b'{"ok":true}'
        conn = FakeConnection(http_response(
            headers={"Content-Type": "application/json"},
            body=body,
        ))
        client = self.client_with(conn)
        response = client.get("http://localhost/json", stream=True, timeout=5)
        self.assertEqual(response.json(), {"ok": True})
        self.assertTrue(conn.closed)

        conn = FakeConnection(http_response(body=b"abcdef"))
        client = self.client_with(conn)
        response = client.get("http://localhost/raw", stream=True, timeout=5)
        self.assertEqual(b"".join(response.iter_content(None)), b"abcdef")
        self.assertTrue(conn.closed)

    def test_tuple_timeout_with_none_read_keeps_reads_unbounded(self):
        conn = FakeConnection(http_response(body=b"ok"))
        client = self.client_with(conn)
        response = client.get(
            "http://localhost/webhook/wechat",
            timeout=(10, None),
        )
        self.assertEqual(response.content, b"ok")
        self.assertIsNotNone(conn.write_deadline)
        self.assertLess(conn.write_deadline - time.monotonic(), 11.0)
        self.assertTrue(any(deadline is None for deadline in conn.read_deadlines))

    def test_retry_only_when_pipe_was_not_opened(self):
        from inbox import definitely_not_submitted
        for exc, retry in (
            (dp.DesktopPipeConnectionError('not ready', winerror=2), True),
            (dp.DesktopPipeTimeoutError('busy'), True),
            (dp.DesktopPipeIdentityError('mismatch'), False),
            (dp.DesktopPipeConnectionError('denied', winerror=5), False),
        ):
            def unavailable(*args):
                raise exc
            client = dp.DesktopPipeClient(endpoint(), connection_factory=unavailable)
            with self.assertRaises(dp.DesktopPipeError) as caught:
                client.post('http://localhost/webhook/wechat', json={})
            self.assertEqual(definitely_not_submitted(caught.exception), retry)
        self.assertFalse(definitely_not_submitted(dp.DesktopPipeTimeoutError('write timeout')))
        self.assertFalse(definitely_not_submitted(dp.DesktopPipeConnectionError('read', winerror=2)))

    def test_timeout_and_disconnect_never_reopen_or_replay(self):
        cases = (
            (FakeConnection(raise_on_read=dp.DesktopPipeTimeoutError("synthetic timeout")),
             dp.DesktopPipeTimeoutError),
            (FakeConnection(b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc"),
             dp.DesktopPipeDisconnectedError),
        )
        for conn, expected in cases:
            with self.subTest(expected=expected.__name__):
                calls = []
                client = self.client_with(conn, calls)
                with self.assertRaises(expected):
                    client.get("http://localhost/webhook/wechat", timeout=3)
                self.assertEqual(len(calls), 1)
                self.assertGreater(len(conn.written), 0)
                self.assertTrue(conn.closed)

    def test_external_https_and_userinfo_urls_are_rejected_without_opening_pipe(self):
        calls = []
        conn = FakeConnection()
        client = self.client_with(conn, calls)
        for url in (
            "https://example.com/healthz",
            "http://example.com/healthz",
            "http://user:fixture-password@localhost/healthz",
        ):
            with self.subTest(url=url):
                with self.assertRaises(dp.DesktopPipeConfigError) as raised:
                    client.get(url, timeout=3)
                self.assertNotIn("fixture-password", str(raised.exception))
        self.assertEqual(calls, [])

    def test_header_injection_is_rejected_without_echoing_credentials(self):
        calls = []
        conn = FakeConnection()
        client = self.client_with(conn, calls)
        with self.assertRaises(dp.DesktopPipeConfigError) as raised:
            client.get(
                "http://localhost/healthz",
                headers={"x-bot-token": "value\r\nX-Whale-Desktop-Key: " + KEY},
                timeout=3,
            )
        text = str(raised.exception)
        self.assertNotIn(KEY, text)
        self.assertNotIn(PIPE, text)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
