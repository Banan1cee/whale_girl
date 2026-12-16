# -*- coding: utf-8 -*-
"""桥接单实例锁：Windows Local 命名互斥量，非 Windows 用 flock。

Windows 上必须调用 WaitForSingleObject(handle, 0) 真正等待所有权。
只看 CreateMutexW 的 ERROR_ALREADY_EXISTS 会把残留观察句柄误判成已有桥接；
返回 WAIT_ABANDONED 时则直接接管上一次异常退出遗留的锁。
"""
from __future__ import annotations

import ctypes
import errno
import hashlib
import os
import tempfile


WINDOWS_MUTEX_NAME = r"Local\WhaleGirl.WeChatBridge"
WAIT_OBJECT_0 = 0x00000000
WAIT_ABANDONED = 0x00000080
WAIT_TIMEOUT = 0x00000102
WAIT_FAILED = 0xFFFFFFFF
ERROR_ACCESS_DENIED = 5


class InstanceLockError(RuntimeError):
    """锁 API 或权限失败；与“锁被另一个进程占用”明确区分。"""

    def __init__(self, message, *, operation=None, code=None):
        self.operation = operation
        self.code = code
        details = []
        if operation:
            details.append("operation=%s" % operation)
        if code is not None:
            details.append("code=%s" % code)
        suffix = (" [%s]" % ", ".join(details)) if details else ""
        super().__init__(str(message) + suffix)


def _is_windows():
    return os.name == "nt"


def _get_last_error():
    getter = getattr(ctypes, "get_last_error", None)
    if getter is None:
        return 0
    try:
        return int(getter())
    except Exception:
        return 0


def _format_windows_error(code):
    if code == ERROR_ACCESS_DENIED:
        return "权限不足（WinError 5）"
    if not code:
        return "未知 Windows 错误（WinError 0）"
    detail = ""
    try:
        detail = ctypes.FormatError(int(code)).strip()
    except Exception:
        detail = ""
    return ("WinError %d：%s" % (code, detail)) if detail else ("WinError %d" % code)


def _load_kernel32():
    try:
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CreateMutexW.argtypes = [wintypes.LPVOID, wintypes.BOOL, wintypes.LPCWSTR]
        kernel32.CreateMutexW.restype = wintypes.HANDLE
        kernel32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
        kernel32.WaitForSingleObject.restype = wintypes.DWORD
        kernel32.ReleaseMutex.argtypes = [wintypes.HANDLE]
        kernel32.ReleaseMutex.restype = wintypes.BOOL
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        kernel32.CloseHandle.restype = wintypes.BOOL
        return kernel32
    except Exception as exc:
        raise InstanceLockError("加载 Windows kernel32 失败：%s" % (exc,),
                                operation="WinDLL") from exc


def _default_lock_path(name):
    uid = getattr(os, "getuid", lambda: "user")()
    tag = hashlib.sha256(str(name).encode("utf-8")).hexdigest()[:16]
    return os.path.join(tempfile.gettempdir(), "whale-girl-bridge-%s-%s.lock" % (uid, tag))


class InstanceLock:
    def __init__(self, name=WINDOWS_MUTEX_NAME, path=None):
        self.name = str(name)
        if _is_windows():
            self.path = str(path) if path is not None else None
        else:
            self.path = str(path) if path is not None else _default_lock_path(self.name)
        self._handle = None
        self._api = None
        self._fd = None
        self._acquired = False
        self._abandoned = False

    @property
    def acquired(self):
        return self._acquired

    @property
    def abandoned(self):
        return self._abandoned

    @property
    def mechanism(self):
        return "Windows Local 命名互斥量" if _is_windows() else "flock 文件锁"

    def describe(self):
        target = self.name if _is_windows() else self.path
        return "%s：%s" % (self.mechanism, target)

    def acquire(self):
        if self._acquired:
            raise InstanceLockError("当前锁对象已经持有单实例锁", operation="acquire")
        self._abandoned = False
        if _is_windows():
            return self._acquire_windows()
        return self._acquire_flock()

    def _acquire_windows(self):
        kernel32 = _load_kernel32()
        try:
            handle = kernel32.CreateMutexW(None, False, self.name)
        except Exception as exc:
            raise InstanceLockError("创建 Windows 命名互斥量失败：%s" % (exc,),
                                    operation="CreateMutexW") from exc
        if not handle:
            code = _get_last_error()
            raise InstanceLockError(
                "获取桥接单实例锁失败（CreateMutexW）：%s" % _format_windows_error(code),
                operation="CreateMutexW",
                code=code,
            )
        try:
            result = kernel32.WaitForSingleObject(handle, 0)
        except Exception as exc:
            self._close_windows_handle(kernel32, handle)
            raise InstanceLockError("非阻塞等待命名互斥量失败：%s" % (exc,),
                                    operation="WaitForSingleObject") from exc
        if result in (WAIT_OBJECT_0, WAIT_ABANDONED):
            self._api = kernel32
            self._handle = handle
            self._acquired = True
            self._abandoned = (result == WAIT_ABANDONED)
            return True
        if result == WAIT_TIMEOUT:
            self._close_windows_handle(kernel32, handle)
            return False
        code = _get_last_error() if result == WAIT_FAILED else int(result)
        self._close_windows_handle(kernel32, handle)
        if result == WAIT_FAILED:
            raise InstanceLockError(
                "等待桥接单实例锁失败（WaitForSingleObject）：%s"
                % _format_windows_error(code),
                operation="WaitForSingleObject",
                code=code,
            )
        raise InstanceLockError(
            "WaitForSingleObject 返回意外状态：0x%X" % int(result),
            operation="WaitForSingleObject",
            code=int(result),
        )

    def _acquire_flock(self):
        try:
            import fcntl
        except Exception as exc:
            raise InstanceLockError("当前平台不支持 flock 文件锁：%s" % (exc,),
                                    operation="import fcntl") from exc
        try:
            fd = os.open(self.path, os.O_CREAT | os.O_RDWR, 0o600)
        except OSError as exc:
            code = getattr(exc, "errno", None)
            detail = getattr(exc, "strerror", None) or str(exc)
            raise InstanceLockError(
                "打开桥接锁文件失败（%s）：%s" % (self.path, detail),
                operation="open",
                code=code,
            ) from exc
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            code = getattr(exc, "errno", None)
            try:
                os.close(fd)
            except OSError:
                pass
            if code in (errno.EACCES, errno.EAGAIN,
                        getattr(errno, "EWOULDBLOCK", errno.EAGAIN)):
                return False
            detail = getattr(exc, "strerror", None) or str(exc)
            raise InstanceLockError(
                "获取桥接文件锁失败（%s）：%s" % (self.path, detail),
                operation="flock",
                code=code,
            ) from exc
        self._fd = fd
        self._acquired = True
        return True

    def release(self):
        if not self._acquired:
            return False
        if self._handle is not None:
            kernel32 = self._api or _load_kernel32()
            handle = self._handle
            self._api = None
            self._handle = None
            self._acquired = False
            self._abandoned = False
            try:
                released = kernel32.ReleaseMutex(handle)
            except Exception as exc:
                self._close_windows_handle(kernel32, handle)
                raise InstanceLockError("释放命名互斥量失败：%s" % (exc,),
                                        operation="ReleaseMutex") from exc
            release_code = None if released else _get_last_error()
            try:
                closed = kernel32.CloseHandle(handle)
            except Exception as exc:
                raise InstanceLockError("关闭命名互斥量句柄失败：%s" % (exc,),
                                        operation="CloseHandle") from exc
            if not released:
                raise InstanceLockError(
                    "释放命名互斥量失败：%s" % _format_windows_error(release_code),
                    operation="ReleaseMutex",
                    code=release_code,
                )
            if not closed:
                close_code = _get_last_error()
                raise InstanceLockError(
                    "关闭命名互斥量句柄失败：%s" % _format_windows_error(close_code),
                    operation="CloseHandle",
                    code=close_code,
                )
            return True

        fd = self._fd
        self._fd = None
        self._acquired = False
        self._abandoned = False
        error = None
        try:
            import fcntl

            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError as exc:
            error = InstanceLockError(
                "释放桥接文件锁失败：%s" % (getattr(exc, "strerror", None) or exc),
                operation="flock",
                code=getattr(exc, "errno", None),
            )
        try:
            os.close(fd)
        except OSError as exc:
            if error is None:
                error = InstanceLockError(
                    "关闭桥接锁文件失败：%s" % (getattr(exc, "strerror", None) or exc),
                    operation="close",
                    code=getattr(exc, "errno", None),
                )
        if error is not None:
            raise error
        return True

    @staticmethod
    def _close_windows_handle(kernel32, handle):
        try:
            kernel32.CloseHandle(handle)
        except Exception:
            pass
