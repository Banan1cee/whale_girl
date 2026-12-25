"""Local HTTP framing for the optional Linux desktop kernel transport."""

from __future__ import annotations

import http.client
import os
import socket
import struct
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
import secrets


@dataclass(frozen=True)
class KernelEndpoint:
    path: str
    key: str = field(repr=False)
    pid: int = 0

    @classmethod
    def create(cls):
        # 每个内核独占新目录，崩溃留下的旧地址不会被重新使用。
        directory = Path(tempfile.mkdtemp(prefix="whale-", dir="/tmp")).resolve()
        return cls(str(directory / "kernel.sock"), secrets.token_hex(32))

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
