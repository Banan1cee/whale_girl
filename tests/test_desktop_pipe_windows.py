from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "bridge"
if str(BRIDGE) not in sys.path:
    sys.path.insert(0, str(BRIDGE))

import desktop_pipe as dp


def _node_executable():
    bundled = ROOT / "runtime" / ("node.exe" if os.name == "nt" else "node")
    if bundled.exists():
        return str(bundled)
    return shutil.which("node")


NODE = _node_executable()

SCRIPTED_SERVER = r"""
const http = require('node:http');
const pipe = process.env.WHALE_TEST_PIPE;
const body = Buffer.alloc(16384);
for (let i = 0; i < body.length; i++) body[i] = i % 256;
const counts = { bytes: 0, stream: 0, slow: 0, drop: 0, echo: 0, stats: 0 };
const sendJson = (res, value) => {
  const data = JSON.stringify(value);
  res.writeHead(200, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(data),
  });
  res.end(data);
};
http.createServer((req, res) => {
  const pathname = new URL(req.url, 'http://localhost').pathname;
  if (pathname === '/stats') {
    counts.stats++;
    return sendJson(res, { counts });
  }
  if (pathname === '/bytes') {
    counts.bytes++;
    res.writeHead(200, {
      'Content-Type': 'application/octet-stream',
      'Content-Length': body.length,
    });
    return res.end(body);
  }
  if (pathname === '/stream') {
    counts.stream++;
    res.writeHead(200, {
      'Content-Type': 'application/octet-stream',
      'Content-Length': body.length,
    });
    res.write(body.subarray(0, 4096));
    return setTimeout(() => res.end(body.subarray(4096)), 150);
  }
  if (pathname === '/slow') {
    counts.slow++;
    return setTimeout(() => sendJson(res, { ok: true }), 1500);
  }
  if (pathname === '/drop') {
    counts.drop++;
    req.resume();
    return req.on('end', () => req.socket.destroy());
  }
  if (pathname === '/echo') {
    counts.echo++;
    const chunks = [];
    req.on('data', chunk => chunks.push(chunk));
    return req.on('end', () => sendJson(res, {
      method: req.method,
      url: req.url,
      headers: req.headers,
      body: Buffer.concat(chunks).toString('utf8'),
    }));
  }
  res.writeHead(404, { 'Content-Type': 'application/json' });
  res.end('{"ok":false}');
}).listen(pipe);
"""


def _expected_binary():
    size = 16384
    return bytes(range(256)) * (size // 256)


def _drain(stream, bucket):
    def read():
        try:
            while True:
                line = stream.readline()
                if not line:
                    break
                bucket.append(line.decode("utf-8", "replace"))
        finally:
            try:
                stream.close()
            except Exception:
                pass

    thread = threading.Thread(target=read, daemon=True)
    thread.start()
    return thread


@unittest.skipUnless(os.name == "nt" and NODE, "requires Windows and Node.js")
class WindowsDesktopPipeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="whale-desktop-pipe-test-")
        self.addCleanup(self.tmp.cleanup)
        self.pipe = r"\\.\pipe\whale-" + secrets.token_hex(16)
        self.key = secrets.token_hex(32)
        self.processes = []
        self.streams = []

    def tearDown(self):
        for proc, stdout, stderr, out_thread, err_thread in self.processes:
            if proc.poll() is None:
                try:
                    if proc.stdin:
                        proc.stdin.close()
                except Exception:
                    pass
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=3)
            for thread in (out_thread, err_thread):
                if thread is not None:
                    thread.join(timeout=2)
            for stream in (stdout, stderr):
                try:
                    stream.close()
                except Exception:
                    pass

    def spawn(self, args, extra_env=None):
        env = os.environ.copy()
        for name in (*dp.DESKTOP_ENV_NAMES, "WHALE_BOT_URL", "WHALE_DESKTOP_HTTP",
                     "WHALE_DATA_HOME", "WHALE_CONFIG_HOME", "PORT", "HOST"):
            env.pop(name, None)
        env.update(extra_env or {})
        proc = subprocess.Popen(
            args,
            cwd=str(ROOT),
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        stdout, stderr = [], []
        out_thread = _drain(proc.stdout, stdout)
        err_thread = _drain(proc.stderr, stderr)
        self.processes.append((proc, proc.stdout, proc.stderr, out_thread, err_thread))
        return proc, stdout, stderr

    def wait_ready(self, client, proc, stdout, stderr, path="/stats"):
        deadline = time.monotonic() + 20
        last_error = None
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                raise AssertionError(
                    "child exited early: %s\n%s\n%s"
                    % (proc.returncode, "".join(stdout), "".join(stderr))
                )
            try:
                response = client.get("http://localhost" + path, timeout=2)
                if response.status_code == 200:
                    return response
            except dp.DesktopPipeError as exc:
                last_error = exc
            time.sleep(0.05)
        raise AssertionError("pipe did not become ready: %r" % (last_error,))

    def test_real_pipe_binary_stream_cancel_pid_and_no_replay(self):
        proc, stdout, stderr = self.spawn(
            [NODE, "-e", SCRIPTED_SERVER],
            {"WHALE_TEST_PIPE": self.pipe},
        )
        client = dp.DesktopPipeClient(
            dp.DesktopPipeEndpoint(self.pipe, self.key, proc.pid)
        )
        self.wait_ready(client, proc, stdout, stderr)

        echoed = client.post(
            "http://127.0.0.1:8787/echo?x=1",
            params={"q": "a b"},
            json={"hello": "world"},
            headers={"x-bot-token": "fixture-token", "x-whale-bridge": "1"},
            timeout=5,
        )
        self.assertEqual(echoed.status_code, 200)
        payload = echoed.json()
        self.assertEqual(payload["method"], "POST")
        self.assertEqual(payload["url"], "/echo?x=1&q=a+b")
        self.assertEqual(payload["headers"]["host"], "localhost")
        self.assertEqual(payload["headers"]["connection"], "close")
        self.assertEqual(payload["headers"]["x-whale-desktop-key"], self.key)
        self.assertEqual(payload["headers"]["x-bot-token"], "fixture-token")
        self.assertEqual(payload["headers"]["x-whale-bridge"], "1")
        self.assertEqual(json.loads(payload["body"]), {"hello": "world"})

        expected = _expected_binary()
        binary = client.get("http://localhost/bytes", timeout=5)
        self.assertEqual(binary.content, expected)
        self.assertEqual(
            binary.headers.get("CONTENT-TYPE"), "application/octet-stream"
        )

        chunks = []
        first_chunk_at = None
        with client.get("http://localhost/stream", stream=True, timeout=5) as streamed:
            for chunk in streamed.iter_content(4096):
                if first_chunk_at is None:
                    first_chunk_at = time.monotonic()
                chunks.append(chunk)
        finished_at = time.monotonic()
        self.assertEqual(b"".join(chunks), expected)
        self.assertIsNotNone(first_chunk_at)
        self.assertGreaterEqual(finished_at - first_chunk_at, 0.08)

        started = time.monotonic()
        with self.assertRaises(dp.DesktopPipeTimeoutError):
            client.get("http://localhost/slow", timeout=0.2)
        self.assertLess(time.monotonic() - started, 1.2)
        self.assertEqual(client.get("http://localhost/stats", timeout=5).json()["counts"]["slow"], 1)

        with self.assertRaises(dp.DesktopPipeDisconnectedError):
            client.get("http://localhost/drop", timeout=3)
        self.assertEqual(client.get("http://localhost/stats", timeout=5).json()["counts"]["drop"], 1)

        before = client.get("http://localhost/stats", timeout=5).json()["counts"]["stats"]
        wrong_pid = dp.DesktopPipeClient(
            dp.DesktopPipeEndpoint(self.pipe, self.key, proc.pid + 1)
        )
        with self.assertRaises(dp.DesktopPipeIdentityError):
            wrong_pid.get("http://localhost/stats", timeout=2)
        after = client.get("http://localhost/stats", timeout=5).json()["counts"]["stats"]
        self.assertEqual(after, before + 1)

        missing_pipe = r"\\.\pipe\whale-" + ("0" * 32)
        missing = dp.DesktopPipeClient(
            dp.DesktopPipeEndpoint(missing_pipe, self.key, os.getpid())
        )
        with patch("socket.create_connection", side_effect=AssertionError("TCP fallback")):
            with self.assertRaises(dp.DesktopPipeConnectionError):
                missing.get("http://127.0.0.1:8787/healthz", timeout=1)

        with ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(
                lambda _: client.get("http://localhost/bytes", timeout=5).content,
                range(8),
            ))
        self.assertTrue(all(item == expected for item in results))
        self.assertNotIn(self.pipe, "".join(stdout) + "".join(stderr))
        self.assertNotIn(self.key, "".join(stdout) + "".join(stderr))

    def test_real_kernel_pipe_auth_csrf_pid_and_privacy(self):
        base = Path(self.tmp.name)
        data_dir = base / "data"
        config_dir = base / "config"
        data_dir.mkdir()
        config_dir.mkdir()
        (data_dir / "server-port.txt").write_text("43123", encoding="utf-8")
        (config_dir / "config.json").write_text(json.dumps({
            "server": {"port": 0, "openBrowser": False, "allowRemote": False},
            "deepseek": {"mock": True},
            "env": {"autoDetect": False},
            "features": {"memorySnapshot": False, "mediaCleanup": False, "envContext": False},
            "gateway": {
                "wechat": {
                    "enabled": True,
                    "inboundToken": "change-me-wechat",
                    "outboundUrl": "",
                },
            },
            "diary": {"enabled": False},
            "log": {"level": "info", "trace": False, "traceRaw": False},
        }), encoding="utf-8")

        args = [NODE, str(ROOT / "server.js"), "--desktop-pipe"]
        self.assertNotIn(self.pipe, " ".join(args))
        self.assertNotIn(self.key, " ".join(args))
        proc, stdout, stderr = self.spawn(args, {
            "WHALE_DESKTOP_PIPE": self.pipe,
            "WHALE_DESKTOP_KEY": self.key,
            "WHALE_DATA_HOME": str(data_dir),
            "WHALE_CONFIG_HOME": str(config_dir),
            "WHALE_CONTROL_STDIN": "1",
            "WHALE_LOG_FILE": "",
        })
        client = dp.DesktopPipeClient(
            dp.DesktopPipeEndpoint(self.pipe, self.key, proc.pid)
        )
        health = self.wait_ready(client, proc, stdout, stderr, "/healthz")
        self.assertEqual(health.json()["pid"], proc.pid)
        self.assertFalse((data_dir / "server-port.txt").exists())

        wrong_key = dp.DesktopPipeClient(
            dp.DesktopPipeEndpoint(self.pipe, "0" * 64, proc.pid)
        )
        self.assertEqual(wrong_key.get("http://localhost/healthz", timeout=3).status_code, 403)

        wrong_pid = dp.DesktopPipeClient(
            dp.DesktopPipeEndpoint(self.pipe, self.key, proc.pid + 1)
        )
        with self.assertRaises(dp.DesktopPipeIdentityError):
            wrong_pid.get("http://localhost/healthz", timeout=2)

        heartbeat = "http://localhost/api/bridge/heartbeat"
        body = {"platform": "wechat", "uia": True}
        self.assertEqual(client.post(heartbeat, json=body, timeout=5).status_code, 403)
        self.assertEqual(client.post(
            heartbeat,
            json=body,
            headers={"x-bot-token": "wrong-token"},
            timeout=5,
        ).status_code, 403)
        self.assertEqual(client.post(
            heartbeat,
            json=body,
            headers={
                "x-bot-token": "change-me-wechat",
                "Origin": "http://evil.example",
            },
            timeout=5,
        ).status_code, 403)
        accepted = client.post(
            heartbeat,
            json=body,
            headers={
                "x-bot-token": "change-me-wechat",
                "x-whale-bridge": "1",
                "Origin": "http://localhost",
            },
            timeout=5,
        )
        self.assertEqual(accepted.status_code, 200)
        self.assertTrue(accepted.json().get("ok"))
        status = client.get("http://localhost/api/status", timeout=5)
        self.assertEqual(status.status_code, 200)

        proc.stdin.close()
        self.assertEqual(proc.wait(timeout=10), 0)
        output = "".join(stdout) + "".join(stderr)
        self.assertNotIn(self.pipe, output)
        self.assertNotIn(self.key, output)
        for file in base.rglob("*"):
            if file.is_file():
                data = file.read_bytes()
                self.assertNotIn(self.pipe.encode("utf-8"), data)
                self.assertNotIn(self.key.encode("utf-8"), data)


if __name__ == "__main__":
    unittest.main()
