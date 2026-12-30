"""Exercise the actual Node listener on Linux without opening TCP or WeChat."""

import errno
import json
import os
import secrets
from pathlib import Path
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

from bridge_linux.kernel_ipc import KernelEndpoint


def _runtime_tempdir():
    # Windows CI 的 TEMP 可能是 8.3 短路径。先展开系统临时根目录，保留测试
    # 创建的符号链接，继续由生产代码核验套接字目录本身。
    return tempfile.TemporaryDirectory(dir=Path(tempfile.gettempdir()).resolve())


class KernelSocketTests(unittest.TestCase):
    def test_multibyte_socket_path_rejected_before_node_and_without_leftovers(self):
        with _runtime_tempdir() as tmp:
            runtime = Path(tmp) / ('鲸' * 28)
            runtime.mkdir(mode=0o700)
            with self.assertRaises(OSError) as raised:
                KernelEndpoint.create({'XDG_RUNTIME_DIR': str(runtime)})
            self.assertEqual(raised.exception.errno, errno.ENAMETOOLONG)
            self.assertFalse(any(runtime.rglob('k-*')))

    def test_private_directory_without_xdg_uses_data_runtime_and_unique_names(self):
        with _runtime_tempdir() as tmp:
            env = {'WHALE_DATA_HOME': tmp}
            a = KernelEndpoint.create(env)
            try:
                b = KernelEndpoint.create(env)
                try:
                    self.assertEqual(Path(a.path).parent.parent, Path(tmp) / 'runtime')
                    self.assertNotEqual(Path(a.path).parent, Path(b.path).parent)
                    self.assertNotEqual(a.key, b.key)
                    if hasattr(os, 'getuid'):
                        for directory in (Path(a.path).parent.parent, Path(a.path).parent):
                            self.assertEqual(directory.stat().st_uid, os.getuid())
                            self.assertEqual(stat.S_IMODE(directory.stat().st_mode), 0o700)
                finally:
                    b.cleanup()
            finally:
                a.cleanup()
            self.assertFalse(Path(a.path).parent.exists())
            self.assertFalse(Path(b.path).parent.exists())

    @unittest.skipUnless(sys.platform == 'linux', 'requires Unix ownership and permissions')
    def test_rejects_public_foreign_and_linked_runtime_before_creating_socket(self):
        with _runtime_tempdir() as tmp:
            env = {'XDG_RUNTIME_DIR': tmp}
            base = Path(tmp) / 'whale-girl'
            base.mkdir(mode=0o700)
            base.chmod(0o755)
            with self.assertRaises(PermissionError):
                KernelEndpoint.create(env)
            self.assertEqual(stat.S_IMODE(base.stat().st_mode), 0o755)
            base.chmod(0o700)
            with mock.patch('os.getuid', return_value=os.getuid() + 1):
                with self.assertRaises(PermissionError):
                    KernelEndpoint.create(env)
            self.assertEqual(list(base.iterdir()), [])
            base.rmdir()
            target = Path(tmp) / 'other'
            target.mkdir(mode=0o700)
            base.symlink_to(target, target_is_directory=True)
            with self.assertRaises(PermissionError):
                KernelEndpoint.create(env)
            self.assertEqual(list(target.iterdir()), [])

    @unittest.skipUnless(sys.platform == 'linux', 'requires AF_UNIX')
    def test_public_socket_is_rejected_even_under_private_directory(self):
        with _runtime_tempdir() as tmp:
            session = KernelEndpoint.create({'XDG_RUNTIME_DIR': tmp})
            try:
                with socket.socket(socket.AF_UNIX) as listener:
                    listener.bind(session.path)
                    listener.listen()
                    os.chmod(session.path, 0o666)
                    peer = KernelEndpoint(session.path, session.key, os.getpid())
                    with self.assertRaises(PermissionError):
                        peer.request('GET', '/healthz', None, {}, 0.3)
            finally:
                session.cleanup()

    def test_user_unit_provisions_shared_runtime_before_sandbox(self):
        unit = (Path(__file__).resolve().parents[1] / 'linux' / 'systemd' /
                'whale-girl-user.service.in').read_text('utf-8').splitlines()
        self.assertIn('RuntimeDirectory=whale-girl', unit)
        self.assertIn('RuntimeDirectoryMode=0700', unit)
        self.assertIn('Environment=XDG_RUNTIME_DIR=%t', unit)
        self.assertIn('PrivateTmp=no', unit)
        writable = next(line.partition('=')[2].split() for line in unit if line.startswith('ReadWritePaths='))
        self.assertIn('%t/whale-girl', writable)
        self.assertNotIn('/tmp', writable)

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

    @unittest.skipUnless(os.name == 'nt' and shutil.which('node'), 'requires Windows named pipes')
    def test_real_node_releases_data_lock_on_supervisor_death_and_normal_stop(self):
        import psutil
        bridge = str(Path(__file__).resolve().parents[1] / 'bridge')
        sys.path.insert(0, bridge)
        self.addCleanup(sys.path.remove, bridge)
        from desktop_pipe import DesktopPipeClient, DesktopPipeConnectionError, DesktopPipeEndpoint

        # Windows 上只替换 Unix 地址，启动参数、管道所有权和数据锁均走生产代码。
        root = Path(__file__).resolve().parents[1]
        owner_code = r"""
import os, sys
from pathlib import Path
from unittest.mock import patch
from bridge_linux.kernel_ipc import KernelEndpoint
from bridge_linux.supervisor import load_supervisor
endpoint = KernelEndpoint(os.environ.pop('FIXTURE_PIPE'), os.environ.pop('FIXTURE_KEY'))
supervisor = load_supervisor(Path.cwd())
with patch.object(KernelEndpoint, 'create', return_value=endpoint):
    kernel = supervisor._start_component('kernel')
print(os.getpid(), kernel.pid, flush=True)
if sys.stdin.readline().strip() == 'crash':
    os._exit(23)
supervisor._stop_component('kernel')
print(kernel.exit_code, flush=True)
"""
        with _runtime_tempdir() as tmp:
            lock = Path(tmp) / '.data.lock'
            Path(tmp, 'config.json').write_text(json.dumps({
                'linux': {'profile': 'desktop'}, 'watchConfig': False,
                'deepseek': {'mock': True}, 'env': {'autoDetect': False},
            }), encoding='utf-8')
            for action in ('crash', 'stop'):
                with self.subTest(action=action):
                    pipe = r'\\.\pipe\whale-' + secrets.token_hex(16)
                    key = secrets.token_hex(32)
                    env = {k: os.environ[k] for k in ('SYSTEMROOT', 'TEMP', 'TMP', 'PATH') if k in os.environ}
                    env.update(HOME=tmp, USERPROFILE=tmp, WHALE_CONFIG_HOME=tmp, WHALE_DATA_HOME=tmp, XDG_RUNTIME_DIR=tmp,
                               WHALE_DESKTOP_IPC='1', FIXTURE_PIPE=pipe, FIXTURE_KEY=key)
                    with subprocess.Popen([sys.executable, '-B', '-c', owner_code], cwd=root,
                                          env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                          text=True) as owner:
                        child = None
                        try:
                            # Windows 虚拟环境可能先启动转发进程，再由实际解释器托管 Node。
                            supervisor_pid, pid = map(int, owner.stdout.readline().split())
                            if supervisor_pid != owner.pid:
                                self.assertEqual(psutil.Process(supervisor_pid).ppid(), owner.pid)
                            candidate = psutil.Process(pid)
                            self.assertEqual(candidate.ppid(), supervisor_pid)
                            self.assertTrue(Path(candidate.exe()).samefile(shutil.which('node')))
                            child = candidate
                            client = DesktopPipeClient(DesktopPipeEndpoint(pipe, key, pid))
                            deadline = time.monotonic() + 12
                            while True:
                                try:
                                    health = client.get('http://localhost/healthz', timeout=1)
                                    break
                                except DesktopPipeConnectionError:
                                    if time.monotonic() >= deadline or not child.is_running():
                                        raise
                                    time.sleep(0.05)
                            self.assertEqual(health.json()['pid'], pid)
                            self.assertEqual(json.loads(lock.read_text('utf-8'))['pid'], pid)
                            out, _ = owner.communicate(action + '\n', timeout=15)
                            self.assertEqual(owner.returncode, 23 if action == 'crash' else 0)
                            if action == 'stop':
                                self.assertEqual(out.strip(), '0')
                            child.wait(timeout=5)
                            self.assertFalse(lock.exists())
                        finally:
                            if owner.poll() is None:
                                owner.communicate('', timeout=15)
                            if child is not None and child.is_running():
                                child.kill()
                                child.wait(timeout=5)

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("node"), "Linux and Node required")
    def test_supervised_socket_heartbeat_and_peer_identity(self):
        from bridge_linux.supervisor import load_supervisor

        root = Path(__file__).resolve().parents[1]
        with _runtime_tempdir() as tmp:
            Path(tmp, "config.json").write_text(json.dumps({
                "linux": {"profile": "desktop"}, "watchConfig": False,
                "deepseek": {"mock": True}, "env": {"autoDetect": False},
            }), encoding="utf-8")
            env = {"PATH": os.environ["PATH"], "HOME": tmp, "XDG_RUNTIME_DIR": tmp,
                   "WHALE_DATA_HOME": tmp, "WHALE_CONFIG_HOME": tmp, "WHALE_DESKTOP_IPC": "1"}
            supervisor = load_supervisor(root, environ=env)
            try:
                kernel = supervisor._start_component("kernel")
                # bind 后套接字已经可见，Node 此时可能还没设好 0600 权限。
                # 复用 Supervisor 的只读就绪探测，心跳本身只发送一次。
                self.assertTrue(supervisor._wait_kernel(timeout=15), "kernel did not become ready")
                endpoint = supervisor._active_endpoint()
                self.assertIsNotNone(endpoint)
                self.assertEqual(endpoint.pid, kernel.pid)
                self.assertFalse(Path(tmp, "server-port.txt").exists())
                headers = {"Content-Type": "application/json", "X-Bot-Token": "change-me-wechat"}
                status, raw = endpoint.request("POST", "/api/bridge/heartbeat", b"{}", headers, 5)
                self.assertEqual(status, 200)
                self.assertTrue(json.loads(raw)["ok"])
                wrong = KernelEndpoint(endpoint.path, endpoint.key, kernel.pid + 1)
                with self.assertRaises(PermissionError):
                    wrong.request("GET", "/healthz", None, {}, 5)
                kernel.process.stdin.close()
                self.assertEqual(kernel.process.wait(timeout=10), 0)
            finally:
                supervisor._stop_component("kernel")
            self.assertFalse(Path(endpoint.path).exists())
            self.assertFalse(Path(tmp, ".data.lock").exists())


if __name__ == "__main__":
    unittest.main()
