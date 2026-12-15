#!/usr/bin/env python3
"""Windows named-pipe HTTP probe client and targeted transport checks."""

from __future__ import annotations

import http.client
import io
import json
import ctypes
import math
import os
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from ctypes import wintypes


ERROR_BROKEN_PIPE = 109
ERROR_SEM_TIMEOUT = 121
ERROR_PIPE_BUSY = 231
ERROR_NO_DATA = 232
ERROR_PIPE_NOT_CONNECTED = 233
ERROR_MORE_DATA = 234
ERROR_OPERATION_ABORTED = 995
ERROR_IO_PENDING = 997

GENERIC_READ = 0x80000000
GENERIC_WRITE = 0x40000000
OPEN_EXISTING = 3
FILE_FLAG_OVERLAPPED = 0x40000000

WAIT_OBJECT_0 = 0x00000000
WAIT_TIMEOUT = 0x00000102
INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value

DISCONNECT_ERRORS = {
    ERROR_BROKEN_PIPE,
    ERROR_NO_DATA,
    ERROR_PIPE_NOT_CONNECTED,
    ERROR_OPERATION_ABORTED,
}

DEFAULT_TIMEOUT = 30.0
DEFAULT_BUSY_WAIT_MS = 250
DEFAULT_MAX_BUSY_RETRIES = 64
WRITE_CHUNK_SIZE = 64 * 1024
READ_CHUNK_SIZE = 64 * 1024

PROBE_BYTES_LENGTH = 16 * 1024
EXPECTED_PROBE_BYTES = b"B" * PROBE_BYTES_LENGTH
ECHO_BYTES_LENGTH = 2 * 1024 * 1024
CONCURRENCY_LEVELS = (4, 8, 16, 32)
CONCURRENCY_ROUNDS = 10


class PipeHttpError(RuntimeError):
    """Base error for named-pipe transport and HTTP response failures."""


class ProbeConfigError(PipeHttpError):
    """Invalid client configuration or request arguments."""


class PipeConnectionError(PipeHttpError):
    """Windows named-pipe connection or I/O error."""


class PipeBusyError(PipeConnectionError):
    """The named pipe stayed busy after the bounded pre-write retries."""


class PipeTimeoutError(PipeHttpError):
    """The request exceeded its deadline."""


class PipeDisconnectedError(PipeHttpError):
    """The peer closed the pipe before a complete response was received."""


class _OVERLAPPED(ctypes.Structure):
    _fields_ = [
        ("Internal", ctypes.c_size_t),
        ("InternalHigh", ctypes.c_size_t),
        ("Offset", wintypes.DWORD),
        ("OffsetHigh", wintypes.DWORD),
        ("hEvent", wintypes.HANDLE),
    ]


_KERNEL32 = None


def _get_kernel32():
    global _KERNEL32
    if os.name != "nt":
        raise PipeConnectionError("Windows named pipes require Windows")
    if _KERNEL32 is not None:
        return _KERNEL32

    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateFileW.argtypes = [
        ctypes.c_wchar_p,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_void_p,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.HANDLE,
    ]
    k32.CreateFileW.restype = wintypes.HANDLE
    k32.WaitNamedPipeW.argtypes = [ctypes.c_wchar_p, wintypes.DWORD]
    k32.WaitNamedPipeW.restype = wintypes.BOOL
    k32.CloseHandle.argtypes = [wintypes.HANDLE]
    k32.CloseHandle.restype = wintypes.BOOL
    k32.CreateEventW.argtypes = [
        ctypes.c_void_p,
        wintypes.BOOL,
        wintypes.BOOL,
        ctypes.c_wchar_p,
    ]
    k32.CreateEventW.restype = wintypes.HANDLE
    k32.ResetEvent.argtypes = [wintypes.HANDLE]
    k32.ResetEvent.restype = wintypes.BOOL
    k32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    k32.WaitForSingleObject.restype = wintypes.DWORD
    k32.WriteFile.argtypes = [
        wintypes.HANDLE,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
        ctypes.POINTER(_OVERLAPPED),
    ]
    k32.WriteFile.restype = wintypes.BOOL
    k32.ReadFile.argtypes = [
        wintypes.HANDLE,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
        ctypes.POINTER(_OVERLAPPED),
    ]
    k32.ReadFile.restype = wintypes.BOOL
    k32.GetOverlappedResult.argtypes = [
        wintypes.HANDLE,
        ctypes.POINTER(_OVERLAPPED),
        ctypes.POINTER(wintypes.DWORD),
        wintypes.BOOL,
    ]
    k32.GetOverlappedResult.restype = wintypes.BOOL
    k32.CancelIoEx.argtypes = [wintypes.HANDLE, ctypes.POINTER(_OVERLAPPED)]
    k32.CancelIoEx.restype = wintypes.BOOL
    _KERNEL32 = k32
    return k32


def _windows_error(code: int) -> str:
    try:
        detail = ctypes.FormatError(code).strip()
    except Exception:
        detail = "unknown error"
    return f"Windows error {code}: {detail}"


def _ensure_not_expired(deadline: float, context: str) -> None:
    if time.monotonic() >= deadline:
        raise PipeTimeoutError(f"{context}: timed out")


def _timeout_ms_until(deadline: float, context: str) -> int:
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise PipeTimeoutError(f"{context}: timed out")
    return max(1, min(int(math.ceil(remaining * 1000.0)), 0x7FFFFFFF))


def _read_probe_token() -> bytes:
    value = os.environ.get("WHALE_PROBE_TOKEN")
    if value is None or value == "":
        raise ProbeConfigError("WHALE_PROBE_TOKEN environment variable is required")
    if any(ord(ch) < 0x21 or ord(ch) > 0x7E for ch in value):
        raise ProbeConfigError("WHALE_PROBE_TOKEN must contain visible ASCII characters only")
    return value.encode("ascii")


class _PipeConnection:
    def __init__(self, handle: int, pipe_path: str, k32) -> None:
        self.handle = handle
        self.pipe_path = pipe_path
        self._k32 = k32
        self._event = None
        event = k32.CreateEventW(None, True, False, None)
        if not event:
            error = ctypes.get_last_error()
            k32.CloseHandle(handle)
            self.handle = None
            raise PipeConnectionError(
                f"CreateEventW failed for {pipe_path}: {_windows_error(error)}"
            )
        self._event = event

    def close(self) -> None:
        if self._event:
            event = self._event
            self._event = None
            self._k32.CloseHandle(event)
        if self.handle:
            handle = self.handle
            self.handle = None
            self._k32.CloseHandle(handle)

    def _start_overlapped(self) -> _OVERLAPPED:
        if not self._k32.ResetEvent(self._event):
            error = ctypes.get_last_error()
            raise PipeConnectionError(f"ResetEvent failed: {_windows_error(error)}")
        overlapped = _OVERLAPPED()
        overlapped.hEvent = self._event
        return overlapped

    def _cancel_pending(self, overlapped: _OVERLAPPED) -> None:
        self._k32.CancelIoEx(self.handle, ctypes.byref(overlapped))
        transferred = wintypes.DWORD(0)
        self._k32.GetOverlappedResult(
            self.handle,
            ctypes.byref(overlapped),
            ctypes.byref(transferred),
            True,
        )

    def _wait_overlapped(
        self,
        overlapped: _OVERLAPPED,
        deadline: float,
        context: str,
    ) -> tuple[bool, int, int]:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            self._cancel_pending(overlapped)
            raise PipeTimeoutError(f"{context}: timed out")
        wait_ms = max(1, min(int(math.ceil(remaining * 1000.0)), 0x7FFFFFFF))
        wait_result = self._k32.WaitForSingleObject(self._event, wait_ms)
        if wait_result == WAIT_TIMEOUT:
            self._cancel_pending(overlapped)
            raise PipeTimeoutError(f"{context}: timed out")
        if wait_result != WAIT_OBJECT_0:
            error = ctypes.get_last_error()
            self._cancel_pending(overlapped)
            raise PipeConnectionError(
                f"{context}: WaitForSingleObject failed ({_windows_error(error)})"
            )

        transferred = wintypes.DWORD(0)
        ok = self._k32.GetOverlappedResult(
            self.handle,
            ctypes.byref(overlapped),
            ctypes.byref(transferred),
            False,
        )
        if ok:
            return True, transferred.value, 0
        error = ctypes.get_last_error()
        return False, transferred.value, error

    def write_all(self, data: bytes, deadline: float, context: str) -> None:
        if not data:
            return

        buffer = ctypes.create_string_buffer(data, len(data))
        base = ctypes.addressof(buffer)
        offset = 0
        total = len(data)
        while offset < total:
            _ensure_not_expired(deadline, context)
            chunk_len = min(WRITE_CHUNK_SIZE, total - offset)
            overlapped = self._start_overlapped()
            written = wintypes.DWORD(0)
            ok = self._k32.WriteFile(
                self.handle,
                ctypes.c_void_p(base + offset),
                chunk_len,
                ctypes.byref(written),
                ctypes.byref(overlapped),
            )
            if ok:
                count = written.value
            else:
                error = ctypes.get_last_error()
                if error != ERROR_IO_PENDING:
                    if error in DISCONNECT_ERRORS:
                        raise PipeDisconnectedError(
                            f"{context}: connection closed while writing request "
                            f"({_windows_error(error)})"
                        )
                    raise PipeConnectionError(
                        f"{context}: WriteFile failed ({_windows_error(error)})"
                    )
                ok, count, error = self._wait_overlapped(overlapped, deadline, context)
                if not ok:
                    if error in DISCONNECT_ERRORS:
                        raise PipeDisconnectedError(
                            f"{context}: connection closed while writing request "
                            f"({_windows_error(error)})"
                        )
                    raise PipeConnectionError(
                        f"{context}: overlapped write failed ({_windows_error(error)})"
                    )
            if count <= 0:
                raise PipeDisconnectedError(
                    f"{context}: connection closed while writing request"
                )
            offset += count

    def read_chunk(self, deadline: float, context: str, size: int) -> bytes:
        _ensure_not_expired(deadline, context)
        size = min(size, READ_CHUNK_SIZE)
        buffer = ctypes.create_string_buffer(size)
        overlapped = self._start_overlapped()
        transferred = wintypes.DWORD(0)
        ok = self._k32.ReadFile(
            self.handle,
            ctypes.c_void_p(ctypes.addressof(buffer)),
            size,
            ctypes.byref(transferred),
            ctypes.byref(overlapped),
        )
        if ok:
            return buffer.raw[: transferred.value]

        error = ctypes.get_last_error()
        if error != ERROR_IO_PENDING:
            if error in DISCONNECT_ERRORS:
                return b""
            raise PipeConnectionError(
                f"{context}: ReadFile failed ({_windows_error(error)})"
            )

        ok, count, error = self._wait_overlapped(overlapped, deadline, context)
        if ok:
            return buffer.raw[:count]
        if error in DISCONNECT_ERRORS:
            return b""
        if error == ERROR_MORE_DATA:
            return buffer.raw[:count]
        raise PipeConnectionError(
            f"{context}: overlapped read failed ({_windows_error(error)})"
        )


def _open_pipe(
    k32,
    pipe_path: str,
    deadline: float,
    busy_wait_ms: int,
    max_busy_retries: int,
) -> int:
    retries = 0
    while True:
        _ensure_not_expired(deadline, f"connect to {pipe_path}")
        handle = k32.CreateFileW(
            pipe_path,
            GENERIC_READ | GENERIC_WRITE,
            0,
            None,
            OPEN_EXISTING,
            FILE_FLAG_OVERLAPPED,
            None,
        )
        if handle not in (None, 0, INVALID_HANDLE_VALUE):
            return handle

        error = ctypes.get_last_error()
        if error != ERROR_PIPE_BUSY:
            raise PipeConnectionError(
                f"CreateFileW failed for {pipe_path}: {_windows_error(error)}"
            )
        if retries >= max_busy_retries:
            raise PipeBusyError(
                f"named pipe remained busy after {retries} retries: {pipe_path}"
            )

        remaining_ms = _timeout_ms_until(deadline, f"wait for busy pipe {pipe_path}")
        wait_ms = max(1, min(busy_wait_ms, remaining_ms))
        retries += 1
        if not k32.WaitNamedPipeW(pipe_path, wait_ms):
            wait_error = ctypes.get_last_error()
            if wait_error in (ERROR_SEM_TIMEOUT, ERROR_PIPE_BUSY):
                if retries >= max_busy_retries:
                    raise PipeBusyError(
                        f"named pipe remained busy after {retries} retries: {pipe_path}"
                    )
                continue
            raise PipeConnectionError(
                f"WaitNamedPipeW failed for {pipe_path}: {_windows_error(wait_error)}"
            )


class PipeReader(io.RawIOBase):
    """复用标准库 HTTP 解析，所有分段共享同一个绝对截止时间。"""

    def __init__(self, pipe, deadline):
        super().__init__()
        self.pipe = pipe
        self.deadline = deadline

    def readable(self):
        return True

    def readinto(self, target):
        data = self.pipe.read_chunk(self.deadline, "read", len(target))
        target[:len(data)] = data
        return len(data)

    def makefile(self, mode):
        return io.BufferedReader(self, READ_CHUNK_SIZE)


class NamedPipeHttpClient:
    def __init__(self, path):
        if not path.startswith(r"\\.\pipe\whale-probe-"):
            raise ProbeConfigError("Expected a local probe pipe")
        self.path = path
        self.token = _read_probe_token()
        self.kernel = _get_kernel32()

    def request(self, path, body=None, timeout=DEFAULT_TIMEOUT):
        method = "GET" if body is None else "POST"
        payload = body or b""
        kind = "application/json" if payload == b"{}" else "application/octet-stream"
        message = (
            f"{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
            f"Content-Type: {kind}\r\nContent-Length: {len(payload)}\r\n"
            "x-whale-bridge: 1\r\nx-bot-token: "
        ).encode("ascii") + self.token + b"\r\n\r\n" + payload
        deadline = time.monotonic() + timeout
        handle = _open_pipe(self.kernel, self.path, deadline,
                            DEFAULT_BUSY_WAIT_MS, DEFAULT_MAX_BUSY_RETRIES)
        pipe = _PipeConnection(handle, self.path, self.kernel)
        try:
            # 一旦开始写入，部分写入只能在原连接续写，禁止重放整次请求。
            pipe.write_all(message, deadline, path)
            with http.client.HTTPResponse(PipeReader(pipe, deadline), method=method) as response:
                response.begin()
                if response.status != 200:
                    raise AssertionError(f"{path}: HTTP {response.status}")
                return response.read()
        finally:
            pipe.close()


def check_busy(client):
    # 单实例夹具保持第一个连接，第二个连接必须在发送任何字节前有界退出。
    api = client.kernel
    create = api.CreateNamedPipeW
    create.argtypes = [wintypes.LPCWSTR] + [wintypes.DWORD] * 6 + [ctypes.c_void_p]
    create.restype = wintypes.HANDLE
    name = client.path + "-busy"
    server = create(name, 3, 0, 1, 4096, 4096, 0, None)
    if server == INVALID_HANDLE_VALUE:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        first = _open_pipe(api, name, time.monotonic() + 2, 10, 1)
        try:
            try:
                extra = _open_pipe(api, name, time.monotonic() + 2, 25, 2)
            except PipeBusyError:
                print("PASS bounded busy retries before write")
            else:
                api.CloseHandle(extra)
                raise AssertionError("busy pipe unexpectedly opened")
        finally:
            api.CloseHandle(first)
    finally:
        api.CloseHandle(server)


def check_restart(client):
    try:
        client.request("/probe/interrupt", timeout=5)
    except (http.client.RemoteDisconnected, PipeDisconnectedError):
        pass
    else:
        raise AssertionError("server termination was not observed")
    # 通过独立控制通道更新目标，之前失败的请求不重放。
    endpoint = json.loads(sys.stdin.readline())
    if client.path == endpoint["pipe"]:
        raise AssertionError("pipe name did not change")
    os.environ["WHALE_PROBE_TOKEN"] = endpoint["token"]
    fresh = NamedPipeHttpClient(endpoint["pipe"])
    if not json.loads(fresh.request("/api/bridge/heartbeat", b"{}")).get("ok"):
        raise AssertionError("new heartbeat was rejected")
    print("PASS new heartbeat after service restart")


def run(client):
    check_busy(client)
    def worker(barrier):
        barrier.wait(timeout=10)
        if client.request("/probe/bytes") != EXPECTED_PROBE_BYTES:
            raise AssertionError("binary response changed")

    for count in CONCURRENCY_LEVELS:
        with ThreadPoolExecutor(max_workers=count) as pool:
            for _ in range(CONCURRENCY_ROUNDS):
                barrier = threading.Barrier(count)
                list(pool.map(worker, [barrier] * count))
        print(f"PASS concurrency={count}, requests={count * CONCURRENCY_ROUNDS}")

    payload = bytes(range(256)) * (ECHO_BYTES_LENGTH // 256)
    if client.request("/probe/echo", payload) != payload:
        raise AssertionError("binary echo changed")
    print("PASS 2 MiB binary echo")

    with ThreadPoolExecutor(max_workers=2) as pool:
        slow = pool.submit(client.request, "/probe/slow")
        # 等服务端确实收到慢请求再发心跳，避免只测到两个请求的启动顺序。
        deadline = time.monotonic() + 3
        while not json.loads(client.request("/probe/stats"))["slow"]:
            if time.monotonic() > deadline:
                raise AssertionError("slow request not received")
            time.sleep(0.005)
        beat = json.loads(client.request("/api/bridge/heartbeat", b"{}"))
        if not beat.get("ok") or slow.done():
            raise AssertionError("heartbeat blocked behind slow request")
        slow.result()
    print("PASS heartbeat during slow request")

    try:
        client.request("/probe/slow", timeout=0.1)
    except PipeTimeoutError:
        print("PASS bounded timeout")
    else:
        raise AssertionError("timeout missing")

    try:
        client.request("/probe/drop", b"{}")
    except (http.client.RemoteDisconnected, PipeDisconnectedError):
        print("PASS connection loss after write")
    else:
        raise AssertionError("missing disconnect")


if __name__ == "__main__":
    client = NamedPipeHttpClient(sys.argv[1])
    if '--restart' in sys.argv:
        check_restart(client)
    else:
        run(client)
