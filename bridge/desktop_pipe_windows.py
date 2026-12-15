# -*- coding: utf-8 -*-
"""Win32 named-pipe backend for desktop_pipe.py.

Imported lazily on Windows only when a request is actually made. This keeps
non-Windows imports free of Win32 DLL loading while retaining OVERLAPPED
cancellation and the pre-write GetNamedPipeServerProcessId verification.
"""

from __future__ import annotations

import math
import os
import threading
import time

from desktop_pipe import (
    DesktopPipeConfigError,
    DesktopPipeConnectionError,
    DesktopPipeDisconnectedError,
    DesktopPipeIdentityError,
    DesktopPipeTimeoutError,
)


BUSY_WAIT_MS = 250
WRITE_CHUNK_SIZE = 64 * 1024
READ_CHUNK_SIZE = 64 * 1024

_ERROR_BROKEN_PIPE = 109
_ERROR_SEM_TIMEOUT = 121
_ERROR_PIPE_BUSY = 231
_ERROR_NO_DATA = 232
_ERROR_PIPE_NOT_CONNECTED = 233
_ERROR_MORE_DATA = 234
_ERROR_OPERATION_ABORTED = 995
_ERROR_IO_PENDING = 997

_GENERIC_READ = 0x80000000
_GENERIC_WRITE = 0x40000000
_OPEN_EXISTING = 3
_FILE_FLAG_OVERLAPPED = 0x40000000
_WAIT_OBJECT_0 = 0
_WAIT_TIMEOUT = 0x102
_INFINITE = 0xFFFFFFFF
_DISCONNECT_ERRORS = frozenset((
    _ERROR_BROKEN_PIPE,
    _ERROR_NO_DATA,
    _ERROR_PIPE_NOT_CONNECTED,
    _ERROR_OPERATION_ABORTED,
))

_WIN_LOCK = threading.Lock()
_WIN_API = None


class _WindowsAPI:
    """Lazy ctypes wrapper; constructing it is the only place WinDLL loads."""

    def __init__(self):
        import ctypes
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

        class OVERLAPPED(ctypes.Structure):
            _fields_ = [
                ("Internal", ctypes.c_size_t),
                ("InternalHigh", ctypes.c_size_t),
                ("Offset", wintypes.DWORD),
                ("OffsetHigh", wintypes.DWORD),
                ("hEvent", wintypes.HANDLE),
            ]

        def bind(name, result, *args):
            fn = getattr(kernel32, name)
            fn.restype = result
            fn.argtypes = list(args)
            return fn

        dword = wintypes.DWORD
        handle = wintypes.HANDLE
        self.ctypes = ctypes
        self.dword = dword
        self.OVERLAPPED = OVERLAPPED
        self.create_file = bind(
            "CreateFileW", handle, wintypes.LPCWSTR, dword, dword,
            ctypes.c_void_p, dword, dword, handle,
        )
        self.wait_named_pipe = bind("WaitNamedPipeW", wintypes.BOOL, wintypes.LPCWSTR, dword)
        self.close_handle = bind("CloseHandle", wintypes.BOOL, handle)
        self.create_event = bind(
            "CreateEventW", handle, ctypes.c_void_p, wintypes.BOOL, wintypes.BOOL, wintypes.LPCWSTR,
        )
        self.reset_event = bind("ResetEvent", wintypes.BOOL, handle)
        self.wait_object = bind("WaitForSingleObject", dword, handle, dword)
        self.write_file = bind(
            "WriteFile", wintypes.BOOL, handle, ctypes.c_void_p, dword,
            ctypes.POINTER(dword), ctypes.POINTER(OVERLAPPED),
        )
        self.read_file = bind(
            "ReadFile", wintypes.BOOL, handle, ctypes.c_void_p, dword,
            ctypes.POINTER(dword), ctypes.POINTER(OVERLAPPED),
        )
        self.get_overlapped = bind(
            "GetOverlappedResult", wintypes.BOOL, handle,
            ctypes.POINTER(OVERLAPPED), ctypes.POINTER(dword), wintypes.BOOL,
        )
        self.cancel_io = bind("CancelIoEx", wintypes.BOOL, handle, ctypes.POINTER(OVERLAPPED))
        if not hasattr(kernel32, "GetNamedPipeServerProcessId"):
            raise DesktopPipeConnectionError("desktop pipe server identity API unavailable")
        self.get_server_pid = bind(
            "GetNamedPipeServerProcessId", wintypes.BOOL, handle, ctypes.POINTER(dword),
        )
        self.invalid_handle = ctypes.c_void_p(-1).value


def _get_windows_api():
    global _WIN_API
    if os.name != "nt":
        raise DesktopPipeConfigError("desktop pipe transport requires Windows")
    if _WIN_API is None:
        with _WIN_LOCK:
            if _WIN_API is None:
                try:
                    _WIN_API = _WindowsAPI()
                except DesktopPipeConnectionError:
                    raise
                except Exception as exc:
                    raise DesktopPipeConnectionError("desktop pipe API unavailable") from exc
    return _WIN_API


def _wait_ms(deadline, context):
    if deadline is None:
        return _INFINITE
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise DesktopPipeTimeoutError("%s timed out" % context)
    return max(1, min(int(math.ceil(remaining * 1000.0)), 0x7FFFFFFF))


class _WindowsPipeConnection:
    """One overlapped connection. Once writing starts, it is never reopened."""

    def __init__(self, api, handle):
        self.api = api
        self.handle = handle
        self.event = api.create_event(None, True, False, None)
        if not self.event:
            error = api.ctypes.get_last_error()
            api.close_handle(handle)
            self.handle = None
            raise DesktopPipeConnectionError("desktop pipe event failed", winerror=error)

    def close(self):
        handle, event = self.handle, self.event
        self.handle = self.event = None
        if event:
            try:
                self.api.close_handle(event)
            except Exception:
                pass
        if handle:
            try:
                self.api.close_handle(handle)
            except Exception:
                pass

    def _start(self):
        if not self.api.reset_event(self.event):
            raise DesktopPipeConnectionError(
                "desktop pipe event reset failed", winerror=self.api.ctypes.get_last_error()
            )
        overlapped = self.api.OVERLAPPED()
        overlapped.hEvent = self.event
        return overlapped

    def _cancel(self, overlapped):
        try:
            self.api.cancel_io(self.handle, self.api.ctypes.byref(overlapped))
            done = self.api.dword(0)
            self.api.get_overlapped(
                self.handle, self.api.ctypes.byref(overlapped),
                self.api.ctypes.byref(done), True,
            )
        except Exception:
            pass

    def _wait(self, overlapped, deadline, context):
        waited = self.api.wait_object(self.event, _wait_ms(deadline, context))
        if waited == _WAIT_TIMEOUT:
            self._cancel(overlapped)
            raise DesktopPipeTimeoutError("%s timed out" % context)
        if waited != _WAIT_OBJECT_0:
            error = self.api.ctypes.get_last_error()
            self._cancel(overlapped)
            raise DesktopPipeConnectionError("%s wait failed" % context, winerror=error)
        done = self.api.dword(0)
        ok = self.api.get_overlapped(
            self.handle, self.api.ctypes.byref(overlapped),
            self.api.ctypes.byref(done), False,
        )
        return (True, done.value, 0) if ok else (False, done.value, self.api.ctypes.get_last_error())

    def write_all(self, data, deadline):
        if not data:
            return
        api = self.api
        buffer = api.ctypes.create_string_buffer(data, len(data))
        base = api.ctypes.addressof(buffer)
        offset = 0
        while offset < len(data):
            _wait_ms(deadline, "write desktop pipe request")
            length = min(WRITE_CHUNK_SIZE, len(data) - offset)
            overlapped = self._start()
            written = api.dword(0)
            ok = api.write_file(
                self.handle, api.ctypes.c_void_p(base + offset), length,
                api.ctypes.byref(written), api.ctypes.byref(overlapped),
            )
            if ok:
                count = written.value
            else:
                error = api.ctypes.get_last_error()
                if error != _ERROR_IO_PENDING:
                    if error in _DISCONNECT_ERRORS:
                        raise DesktopPipeDisconnectedError("desktop pipe closed during write", winerror=error)
                    raise DesktopPipeConnectionError("desktop pipe write failed", winerror=error)
                ok, count, error = self._wait(overlapped, deadline, "write desktop pipe request")
                if not ok:
                    if error in _DISCONNECT_ERRORS:
                        raise DesktopPipeDisconnectedError("desktop pipe closed during write", winerror=error)
                    raise DesktopPipeConnectionError("desktop pipe write failed", winerror=error)
            if count <= 0:
                raise DesktopPipeDisconnectedError("desktop pipe closed during write")
            offset += count

    def read_chunk(self, deadline, size=READ_CHUNK_SIZE):
        _wait_ms(deadline, "read desktop pipe response")
        api = self.api
        size = max(1, min(int(size), READ_CHUNK_SIZE))
        buffer = api.ctypes.create_string_buffer(size)
        overlapped = self._start()
        count = api.dword(0)
        ok = api.read_file(
            self.handle, api.ctypes.c_void_p(api.ctypes.addressof(buffer)), size,
            api.ctypes.byref(count), api.ctypes.byref(overlapped),
        )
        if ok:
            return buffer.raw[:count.value]
        error = api.ctypes.get_last_error()
        if error == _ERROR_IO_PENDING:
            ok, count, error = self._wait(overlapped, deadline, "read desktop pipe response")
            if ok:
                return buffer.raw[:count]
        if error in _DISCONNECT_ERRORS:
            return b""
        if error == _ERROR_MORE_DATA:
            remaining = count.value if hasattr(count, "value") else count
            return buffer.raw[:remaining]
        raise DesktopPipeConnectionError("desktop pipe read failed", winerror=error)


def open_verified_pipe(endpoint, connect_deadline):
    """Open the pipe and verify its server PID before returning a connection."""
    api = _get_windows_api()
    while True:
        _wait_ms(connect_deadline, "connect to desktop pipe")
        handle = api.create_file(
            endpoint.pipe, _GENERIC_READ | _GENERIC_WRITE, 0, None,
            _OPEN_EXISTING, _FILE_FLAG_OVERLAPPED, None,
        )
        if handle not in (None, 0, api.invalid_handle):
            pid = api.dword(0)
            if not api.get_server_pid(handle, api.ctypes.byref(pid)):
                error = api.ctypes.get_last_error()
                api.close_handle(handle)
                raise DesktopPipeConnectionError(
                    "desktop pipe server identity unavailable", winerror=error
                )
            if pid.value != endpoint.pid:
                api.close_handle(handle)
                raise DesktopPipeIdentityError("desktop pipe server process mismatch")
            return _WindowsPipeConnection(api, handle)

        error = api.ctypes.get_last_error()
        if error != _ERROR_PIPE_BUSY:
            raise DesktopPipeConnectionError("desktop pipe connect failed", winerror=error)
        if connect_deadline is None:
            wait_ms = BUSY_WAIT_MS
        else:
            remaining_ms = int(math.ceil((connect_deadline - time.monotonic()) * 1000.0))
            if remaining_ms <= 0:
                raise DesktopPipeTimeoutError("connect to desktop pipe timed out")
            wait_ms = max(1, min(BUSY_WAIT_MS, remaining_ms))
        if not api.wait_named_pipe(endpoint.pipe, wait_ms):
            wait_error = api.ctypes.get_last_error()
            if wait_error not in (_ERROR_SEM_TIMEOUT, _ERROR_PIPE_BUSY):
                raise DesktopPipeConnectionError("desktop pipe busy wait failed", winerror=wait_error)


__all__ = ["open_verified_pipe"]
