# -*- coding: utf-8 -*-
"""桥接单实例锁：真实进程互斥、强杀接管、残留观察句柄与显式失败。"""
import ast
import errno
import importlib.util
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import time
from types import ModuleType
import unittest
from unittest import mock
import uuid

ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "bridge"
if str(BRIDGE) not in sys.path:
    sys.path.insert(0, str(BRIDGE))

import instance_lock  # noqa: E402


def _unique_lock_name():
    return "Local\\WhaleGirl.WeChatBridgeTest-%d-%s" % (os.getpid(), uuid.uuid4().hex)


def _emit(payload):
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def _helper_hold(name, path):
    lock = instance_lock.InstanceLock(name=name, path=path)
    try:
        acquired = lock.acquire()
    except instance_lock.InstanceLockError as exc:
        _emit({
            "op": "hold", "acquired": False, "abandoned": False,
            "error": str(exc), "operation": exc.operation, "code": exc.code,
        })
        return 2
    _emit({
        "op": "hold", "acquired": acquired, "abandoned": lock.abandoned,
        "error": None,
    })
    if not acquired:
        return 0
    try:
        sys.stdin.readline()
    finally:
        lock.release()
    _emit({"op": "released"})
    return 0


def _helper_probe(name, path):
    lock = instance_lock.InstanceLock(name=name, path=path)
    try:
        acquired = lock.acquire()
    except instance_lock.InstanceLockError as exc:
        _emit({
            "op": "probe", "acquired": False, "abandoned": False,
            "error": str(exc), "operation": exc.operation, "code": exc.code,
        })
        return 2
    _emit({
        "op": "probe", "acquired": acquired, "abandoned": lock.abandoned,
        "error": None,
    })
    if acquired:
        lock.release()
    return 0


def _helper_observe(name, path):
    """只保留一个不拥有所有权的观察句柄，验证它不会挡住真正接管。"""
    if os.name == "nt":
        import ctypes
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CreateMutexW.argtypes = [wintypes.LPVOID, wintypes.BOOL, wintypes.LPCWSTR]
        kernel32.CreateMutexW.restype = wintypes.HANDLE
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        kernel32.CloseHandle.restype = wintypes.BOOL
        handle = kernel32.CreateMutexW(None, False, name)
        if not handle:
            _emit({"op": "observe", "ready": False, "error": int(ctypes.get_last_error())})
            return 2
        _emit({"op": "observe", "ready": True})
        try:
            sys.stdin.readline()
        finally:
            kernel32.CloseHandle(handle)
        return 0

    fd = os.open(path or instance_lock._default_lock_path(name),
                 os.O_CREAT | os.O_RDWR, 0o600)
    _emit({"op": "observe", "ready": True})
    try:
        sys.stdin.readline()
    finally:
        os.close(fd)
    return 0


def _helper_main(argv):
    if not argv:
        return 2
    mode = argv[0]
    name = instance_lock.WINDOWS_MUTEX_NAME
    path = None
    index = 1
    while index < len(argv):
        if argv[index] == "--name" and index + 1 < len(argv):
            name = argv[index + 1]
            index += 2
        elif argv[index] == "--path" and index + 1 < len(argv):
            path = argv[index + 1]
            index += 2
        else:
            _emit({"error": "bad helper args: %r" % (argv,)})
            return 2
    if mode == "hold":
        return _helper_hold(name, path)
    if mode == "probe":
        return _helper_probe(name, path)
    if mode == "observe":
        return _helper_observe(name, path)
    _emit({"error": "unknown helper mode: %s" % mode})
    return 2


def _start_helper(mode, name, path=None, cwd=None):
    command = [sys.executable, "-B", str(Path(__file__).resolve()), "--_helper", mode,
               "--name", name]
    if path is not None:
        command.extend(["--path", str(path)])
    env = os.environ.copy()
    env["PYTHONIOENCODING"] = "utf-8"
    env["PYTHONUTF8"] = "1"
    return subprocess.Popen(
        command,
        cwd=str(cwd or ROOT),
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        bufsize=1,
    )


def _read_event(process, timeout=10.0):
    lines = queue.Queue(maxsize=1)

    def read_line():
        try:
            lines.put(process.stdout.readline())
        except Exception as exc:  # noqa: BLE001
            lines.put(exc)

    reader = threading.Thread(target=read_line, daemon=True)
    reader.start()
    try:
        line = lines.get(timeout=timeout)
    except queue.Empty:
        _stop_helper(process, force=True)
        raise AssertionError("helper 未在 %.1fs 内报告锁状态" % timeout)
    if isinstance(line, Exception):
        raise line
    if not line:
        stderr = process.stderr.read() if process.stderr else ""
        raise AssertionError("helper 未输出状态就退出（rc=%r）：%s"
                             % (process.poll(), stderr))
    try:
        return json.loads(line)
    except ValueError as exc:
        raise AssertionError("helper 输出了非 JSON：%r" % (line,)) from exc


def _stop_helper(process, force=False):
    if process is None:
        return
    if process.poll() is None:
        if not force and process.stdin is not None and not process.stdin.closed:
            try:
                process.stdin.write("\n")
                process.stdin.flush()
                process.stdin.close()
            except OSError:
                pass
        try:
            process.wait(timeout=3 if not force else 0.5)
        except subprocess.TimeoutExpired:
            process.kill()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                pass
    for stream in (process.stdin, process.stdout, process.stderr):
        if stream is not None and not stream.closed:
            try:
                stream.close()
            except OSError:
                pass


def _load_app_stub():
    engine = ModuleType("engine")
    engine.boot = mock.Mock()
    engine.log = mock.Mock()
    engine.log_error = mock.Mock()
    engine.log_warn = mock.Mock()
    engine.log_debug = mock.Mock()
    engine.sys = sys
    engine.os = os
    engine.time = time
    engine.threading = threading
    engine.ROOT = tempfile.gettempdir()
    engine.LOCAL_HTTP = None
    engine.REMINDER_RUNNER = None
    engine.CURRENT_CONFIG = {}

    modules = {"engine": engine}
    for module_name, class_name in (
        ("account_mixin", "AccountMixin"),
        ("window_mixin", "WindowMixin"),
        ("sender_mixin", "SenderMixin"),
        ("sticker_mixin", "StickerMixin"),
        ("voice_mixin", "VoiceMixin"),
        ("receiver_mixin", "ReceiverMixin"),
        ("loop_mixin", "LoopMixin"),
    ):
        module = ModuleType(module_name)
        setattr(module, class_name, type(class_name, (), {}))
        modules[module_name] = module

    bridge_log = ModuleType("bridge_log")
    bridge_log.dump_hang_trace = mock.Mock()
    modules["bridge_log"] = bridge_log
    parent_watch = ModuleType("parent_watch")
    parent_watch.start_watchdog = mock.Mock()
    modules["parent_watch"] = parent_watch

    with mock.patch.dict(sys.modules, modules):
        spec = importlib.util.spec_from_file_location("_bridge_app_under_test",
                                                      BRIDGE / "app.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    return module, engine


class InstanceLockTests(unittest.TestCase):
    def _spawn(self, mode, name, path=None, cwd=None):
        process = _start_helper(mode, name, path=path, cwd=cwd)
        self.addCleanup(_stop_helper, process)
        return process

    def test_legacy_port_is_removed_and_lock_uses_no_sockets(self):
        self.assertTrue(instance_lock.WINDOWS_MUTEX_NAME.startswith("Local\\"))
        for relative in (
            "bridge/app.py",
            "bridge/engine.py",
            "bridge/tools/uia_selftest.py",
            "bridge/instance_lock.py",
        ):
            source = (ROOT / relative).read_text(encoding="utf-8")
            self.assertNotIn("47821", source, relative)
            self.assertNotIn("BRIDGE_LOCK_PORT", source, relative)
            self.assertNotIn("import socket", source, relative)

    def test_concurrent_processes_in_different_directories_share_one_lock(self):
        name = _unique_lock_name()
        with tempfile.TemporaryDirectory() as tmp:
            cwd_a = Path(tmp) / "a"
            cwd_b = Path(tmp) / "b"
            cwd_a.mkdir()
            cwd_b.mkdir()

            holder = self._spawn("hold", name, cwd=cwd_a)
            held = _read_event(holder)
            self.assertTrue(held["acquired"], held)
            self.assertIsNone(held["error"])

            busy = self._spawn("probe", name, cwd=cwd_b)
            blocked = _read_event(busy)
            self.assertEqual(busy.wait(timeout=10), 0)
            self.assertFalse(blocked["acquired"], blocked)
            self.assertIsNone(blocked["error"], blocked)

            holder.stdin.write("\n")
            holder.stdin.flush()
            released = _read_event(holder)
            self.assertEqual(released["op"], "released")
            self.assertEqual(holder.wait(timeout=10), 0)

            second = self._spawn("probe", name, cwd=cwd_b)
            acquired = _read_event(second)
            self.assertEqual(second.wait(timeout=10), 0)
            self.assertTrue(acquired["acquired"], acquired)
            self.assertIsNone(acquired["error"], acquired)

    def test_force_killed_owner_releases_lock(self):
        name = _unique_lock_name()
        holder = self._spawn("hold", name)
        held = _read_event(holder)
        self.assertTrue(held["acquired"], held)
        holder.kill()
        self.assertNotEqual(holder.wait(timeout=10), 0)

        probe = self._spawn("probe", name)
        acquired = _read_event(probe)
        self.assertEqual(probe.wait(timeout=10), 0)
        self.assertTrue(acquired["acquired"], acquired)
        self.assertIsNone(acquired["error"], acquired)

    def test_residual_observer_handle_does_not_block_ownership(self):
        name = _unique_lock_name()
        observer = self._spawn("observe", name)
        observed = _read_event(observer)
        self.assertTrue(observed["ready"], observed)

        probe = self._spawn("probe", name)
        acquired = _read_event(probe)
        self.assertEqual(probe.wait(timeout=10), 0)
        self.assertTrue(acquired["acquired"], acquired)
        self.assertIsNone(acquired["error"], acquired)

        observer.stdin.write("\n")
        observer.stdin.flush()
        self.assertEqual(observer.wait(timeout=10), 0)

    @unittest.skipUnless(os.name == "nt", "Windows WAIT_ABANDONED 语义")
    def test_abandoned_mutex_is_taken_over_after_owner_is_killed(self):
        name = _unique_lock_name()
        holder = self._spawn("hold", name)
        held = _read_event(holder)
        self.assertTrue(held["acquired"], held)

        observer = self._spawn("observe", name)
        observed = _read_event(observer)
        self.assertTrue(observed["ready"], observed)

        holder.kill()
        self.assertNotEqual(holder.wait(timeout=10), 0)

        probe = self._spawn("probe", name)
        acquired = _read_event(probe)
        self.assertEqual(probe.wait(timeout=10), 0)
        self.assertTrue(acquired["acquired"], acquired)
        self.assertTrue(acquired["abandoned"], "WAIT_ABANDONED 应被视为成功接管：%r" % acquired)
        self.assertIsNone(acquired["error"], acquired)

        observer.stdin.write("\n")
        observer.stdin.flush()
        self.assertEqual(observer.wait(timeout=10), 0)

    def test_windows_access_denied_is_explicit_failure(self):
        class FakeKernel32:
            def __init__(self):
                self.wait_called = False
                self.close_called = False

            def CreateMutexW(self, *_args):
                return None

            def WaitForSingleObject(self, *_args):
                self.wait_called = True
                return instance_lock.WAIT_OBJECT_0

            def CloseHandle(self, *_args):
                self.close_called = True
                return 1

        fake = FakeKernel32()
        lock = instance_lock.InstanceLock(name=_unique_lock_name())
        with mock.patch.object(instance_lock, "_is_windows", return_value=True), \
                mock.patch.object(instance_lock, "_load_kernel32", return_value=fake), \
                mock.patch.object(instance_lock, "_get_last_error", return_value=5):
            with self.assertRaises(instance_lock.InstanceLockError) as raised:
                lock.acquire()
        error = raised.exception
        self.assertEqual(error.operation, "CreateMutexW")
        self.assertEqual(error.code, 5)
        self.assertIn("权限不足", str(error))
        self.assertFalse(fake.wait_called)
        self.assertFalse(lock.acquired)

    def test_windows_mutex_does_not_initialize_from_temp_directory(self):
        with mock.patch.object(instance_lock, "_is_windows", return_value=True), \
                mock.patch.object(instance_lock, "_default_lock_path",
                                  side_effect=AssertionError("Windows 不应依赖临时目录")):
            lock = instance_lock.InstanceLock()
        self.assertEqual(lock.name, instance_lock.WINDOWS_MUTEX_NAME)
        self.assertIsNone(lock.path)

    def test_windows_wait_failure_is_explicit_and_closes_handle(self):
        class FakeKernel32:
            def __init__(self):
                self.close_called = False

            def CreateMutexW(self, *_args):
                return 123

            def WaitForSingleObject(self, *_args):
                return instance_lock.WAIT_FAILED

            def CloseHandle(self, *_args):
                self.close_called = True
                return 1

        fake = FakeKernel32()
        lock = instance_lock.InstanceLock(name=_unique_lock_name())
        with mock.patch.object(instance_lock, "_is_windows", return_value=True), \
                mock.patch.object(instance_lock, "_load_kernel32", return_value=fake), \
                mock.patch.object(instance_lock, "_get_last_error", return_value=6):
            with self.assertRaises(instance_lock.InstanceLockError) as raised:
                lock.acquire()
        self.assertEqual(raised.exception.operation, "WaitForSingleObject")
        self.assertEqual(raised.exception.code, 6)
        self.assertTrue(fake.close_called)
        self.assertFalse(lock.acquired)

    def test_windows_timeout_is_busy_and_closes_handle(self):
        class FakeKernel32:
            def __init__(self):
                self.close_called = False

            def CreateMutexW(self, *_args):
                return 456

            def WaitForSingleObject(self, *_args):
                return instance_lock.WAIT_TIMEOUT

            def CloseHandle(self, *_args):
                self.close_called = True
                return 1

        fake = FakeKernel32()
        lock = instance_lock.InstanceLock(name=_unique_lock_name())
        with mock.patch.object(instance_lock, "_is_windows", return_value=True), \
                mock.patch.object(instance_lock, "_load_kernel32", return_value=fake):
            self.assertFalse(lock.acquire())
        self.assertTrue(fake.close_called)
        self.assertFalse(lock.acquired)

    @unittest.skipIf(os.name == "nt", "POSIX flock 权限错误")
    def test_flock_permission_error_is_explicit(self):
        lock = instance_lock.InstanceLock(
            name=_unique_lock_name(),
            path=os.path.join(tempfile.gettempdir(), "whale-girl-unused.lock"),
        )
        with mock.patch.object(instance_lock.os, "open",
                               side_effect=PermissionError(errno.EACCES, "Permission denied")):
            with self.assertRaises(instance_lock.InstanceLockError) as raised:
                lock.acquire()
        self.assertEqual(raised.exception.operation, "open")
        self.assertEqual(raised.exception.code, errno.EACCES)
        self.assertIn("Permission denied", str(raised.exception))

    def test_cli_modes_keep_exemption_from_instance_lock(self):
        app, engine = _load_app_stub()
        for argv, method_name, code in (
            (["bridge", "--list-accounts"], "list_accounts_cli", 7),
            (["bridge", "--bg-probe"], "_bg_cli", 8),
            (["bridge", "--bg-send", "test"], "_bg_cli", 9),
        ):
            method = mock.Mock(return_value=code)
            setattr(engine, method_name, method)
            with mock.patch.object(sys, "argv", argv), \
                    mock.patch.object(app, "InstanceLock",
                                      side_effect=AssertionError("CLI 模式不应获取桥接锁")):
                self.assertEqual(app.BridgeRuntime().start(), code)
            method.assert_called_once_with()

    def test_busy_lock_exits_cleanly_without_starting_watchdog(self):
        app, engine = _load_app_stub()
        lock = mock.Mock()
        lock.acquire.return_value = False
        with mock.patch.object(sys, "argv", ["bridge"]), \
                mock.patch.object(app, "InstanceLock", return_value=lock):
            self.assertEqual(app.BridgeRuntime().start(), 0)
        lock.acquire.assert_called_once_with()
        app.start_watchdog.assert_not_called()
        logged = " ".join(str(arg) for call in engine.log.call_args_list for arg in call.args)
        self.assertIn("已经有一个桥接在跑了", logged)

    def test_lock_failure_fails_closed_with_explicit_reason(self):
        app, engine = _load_app_stub()
        lock = mock.Mock()
        lock.acquire.side_effect = instance_lock.InstanceLockError(
            "获取桥接单实例锁失败", operation="CreateMutexW", code=5,
        )
        with mock.patch.object(sys, "argv", ["bridge"]), \
                mock.patch.object(app, "InstanceLock", return_value=lock):
            self.assertEqual(app.BridgeRuntime().start(), 1)
        app.start_watchdog.assert_not_called()
        logged = " ".join(
            str(arg) for call in engine.log_error.call_args_list for arg in call.args
        )
        self.assertIn("CreateMutexW", logged)
        self.assertIn("5", logged)

    def test_instance_lock_decorator_releases_on_return_and_exception(self):
        app, _engine = _load_app_stub()
        for failure in (None, RuntimeError("fixture failure")):
            lock = mock.Mock()
            lock.acquire.return_value = True
            lock.abandoned = False
            lock.describe.return_value = "test-lock"

            def body(_self):
                if failure is not None:
                    raise failure
                return 17

            wrapped = app._bridge_instance_locked(body)
            with mock.patch.object(sys, "argv", ["bridge"]), \
                    mock.patch.object(app, "InstanceLock", return_value=lock):
                if failure is None:
                    self.assertEqual(wrapped(object()), 17)
                else:
                    with self.assertRaises(RuntimeError):
                        wrapped(object())
            lock.acquire.assert_called_once_with()
            lock.release.assert_called_once_with()

    def test_ready_url_coordination_and_engine_wrapper(self):
        app_tree = ast.parse((BRIDGE / "app.py").read_text(encoding="utf-8"))
        start = next(
            node for node in ast.walk(app_tree)
            if isinstance(node, ast.FunctionDef) and node.name == "start"
        )
        statements = start.body
        wait_index = next(
            index for index, node in enumerate(statements)
            if isinstance(node, ast.Assign)
            and len(node.targets) == 1
            and isinstance(node.targets[0], ast.Name)
            and node.targets[0].id == "ready_url"
            and isinstance(node.value, ast.Call)
            and isinstance(node.value.func, ast.Attribute)
            and node.value.func.attr == "wait_for_server"
        )
        wait_call = statements[wait_index].value
        self.assertEqual(ast.unparse(wait_call.args[0]), "self.bot_url")
        keywords = {keyword.arg: ast.unparse(keyword.value)
                    for keyword in wait_call.keywords}
        self.assertEqual(keywords, {
            "timeout": "30", "cfg": "self.cfg", "token": "self.token",
        })
        failed = statements[wait_index + 1]
        self.assertIsInstance(failed, ast.If)
        self.assertEqual(ast.unparse(failed.test), "not ready_url")
        self.assertIn("return 2", [ast.unparse(stmt) for stmt in failed.body])
        self.assertEqual(ast.unparse(statements[wait_index + 2]),
                         "self.bot_url = ready_url")
        self.assertEqual(ast.unparse(statements[wait_index + 3]),
                         "self.sticker_base = self.bot_url.rsplit('/webhook', 1)[0]")

        engine_tree = ast.parse((BRIDGE / "engine.py").read_text(encoding="utf-8"))
        wrapper = next(
            node for node in engine_tree.body
            if isinstance(node, ast.FunctionDef) and node.name == "wait_for_server"
        )
        self.assertIsNotNone(wrapper.args.kwarg)
        self.assertEqual(wrapper.args.kwarg.arg, "kwargs")
        wrapper_call = next(node for node in ast.walk(wrapper) if isinstance(node, ast.Call))
        self.assertEqual(ast.unparse(wrapper_call), "_wait_for_server(url, timeout, **kwargs)")

    def test_uia_selftest_holds_same_lock_for_the_entire_run(self):
        source = (BRIDGE / "tools" / "uia_selftest.py").read_text(encoding="utf-8")
        main = next(node for node in ast.parse(source).body
                    if isinstance(node, ast.FunctionDef) and node.name == "main")
        # 只运行实际入口，避免导入 UIA 或接触桌面。
        lock = mock.Mock(abandoned=False)
        run = mock.Mock(return_value=17)
        ns = dict(InstanceLock=lambda: lock, InstanceLockError=instance_lock.InstanceLockError,
                  log=mock.Mock(), _run_selftest=run)
        exec(compile(ast.Module(body=[main], type_ignores=[]), "uia_selftest.py", "exec"), ns)
        lock.acquire.return_value = False
        self.assertEqual(ns["main"](), 2)
        run.assert_not_called()
        lock.release.assert_not_called()
        lock.acquire.return_value = True
        def exercise():
            lock.release.assert_not_called()
            return 17
        run.side_effect = exercise
        self.assertEqual(ns["main"](), 17)
        lock.release.assert_called_once()
        lock.reset_mock()
        run.side_effect = RuntimeError("fixture")
        with self.assertRaises(RuntimeError):
            ns["main"]()
        lock.release.assert_called_once()


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--_helper":
        raise SystemExit(_helper_main(sys.argv[2:]))
    unittest.main()
