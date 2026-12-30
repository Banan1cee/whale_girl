"""Local HTTP framing for the optional Linux desktop kernel transport."""

from __future__ import annotations

import errno
import http.client
import os
import secrets
import socket
import stat
import struct
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Mapping

from .paths import runtime_home


def _check_private(path: Path, *, directory: bool) -> None:
    info = path.lstat()
    kind, mode = (stat.S_ISDIR, 0o700) if directory else (stat.S_ISSOCK, 0o600)
    if not kind(info.st_mode) or path.resolve() != path:
        raise PermissionError("invalid local IPC path")
    if hasattr(os, 'getuid') and (info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != mode):
        raise PermissionError("local IPC requires a private path owned by the current user")


def ipc_directory(environ: Mapping[str, str]) -> Path:
    # systemd 只放行 %t/whale-girl；启动器与服务必须看到同一目录。
    base = runtime_home(environ)
    if not base.is_absolute() or base.resolve() != base:
        raise PermissionError("local IPC requires an absolute runtime path without symlinks")
    if environ.get('XDG_RUNTIME_DIR'):
        base.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        _check_private(base.parent, directory=True)
    base.mkdir(mode=0o700, parents=True, exist_ok=True)
    _check_private(base, directory=True)
    return base


@dataclass(frozen=True)
class KernelEndpoint:
    path: str
    key: str = field(repr=False)
    pid: int = 0

    @classmethod
    def create(cls, environ: Mapping[str, str] | None = None):
        base = ipc_directory(os.environ if environ is None else environ)
        directory = Path(tempfile.mkdtemp(prefix="k-", dir=base))
        try:
            _check_private(directory, directory=True)
            path = directory / "kernel.sock"
            # 与 Node localIpc.takeSession 的字节上限一致，禁止截断或换到公共目录。
            if len(os.fsencode(path)) > 103:
                raise OSError(errno.ENAMETOOLONG, "local IPC socket path exceeds 103 bytes")
            return cls(str(path), secrets.token_hex(32))
        except Exception:
            directory.rmdir()
            raise

    def cleanup(self):
        path = Path(self.path)
        try:
            if path.is_socket():
                path.unlink()
            path.parent.rmdir()
        except OSError:
            pass

    def environment(self):
        return {"WHALE_DESKTOP_PIPE": self.path, "WHALE_DESKTOP_KEY": self.key,
                "WHALE_DESKTOP_PID": str(self.pid)}

    @classmethod
    def consume(cls, env):
        path = env.pop("WHALE_DESKTOP_PIPE", None)
        key = env.pop("WHALE_DESKTOP_KEY", None)
        pid = env.pop("WHALE_DESKTOP_PID", None)
        if path is None and key is None and pid is None:
            return None
        if not path or not key or not pid or int(pid) <= 0:
            raise ValueError("incomplete kernel endpoint")
        return cls(path, key, int(pid))

    def request(self, method, path, data, headers, timeout, limit=4 * 1024 * 1024):
        # 不使用 HTTPConnection 的默认建连，避免断开后尝试 localhost TCP。
        address = Path(self.path)
        _check_private(address.parent, directory=True)
        _check_private(address, directory=False)
        connection = http.client.HTTPConnection("localhost", timeout=timeout)
        connection.auto_open = False
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
            stream.settimeout(timeout)
            stream.connect(self.path)
            peer = stream.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
            pid, uid, _ = struct.unpack("3i", peer)
            if pid != self.pid or uid != os.getuid():
                raise PermissionError("unexpected kernel identity")
            connection.sock = stream
            try:
                connection.request(method, path, data, {
                    **headers, "X-Whale-Desktop-Key": self.key, "Connection": "close",
                })
                with connection.getresponse() as response:
                    raw = response.read(limit + 1)
                    if len(raw) > limit:
                        raise ValueError("kernel response too large")
                    return response.status, raw
            except http.client.HTTPException as error:
                raise OSError("incomplete kernel response") from error
            finally:
                connection.close()
