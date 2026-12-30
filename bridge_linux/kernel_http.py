"""HTTP compatibility for a local, data-directory-bound Node kernel."""
from __future__ import annotations

import http.client
import json
import re
import socket
from dataclasses import dataclass
from pathlib import Path


class KernelIdentityError(RuntimeError):
    """The running service cannot be associated with the selected data directory."""


@dataclass(frozen=True)
class LocalKernel:
    pid: int
    port: int
    instance: str

    @classmethod
    def discover(cls, home: Path, *, pid: int | None = None, port: int | None = None,
                 instance: str | None = None) -> "LocalKernel":
        try:
            owner = json.loads((home / ".data.lock").read_text("utf-8"))
            raw = (home / "server-port.txt").read_text("utf-8").strip()
            if not re.fullmatch(r"[0-9]{1,5}", raw):
                raise ValueError()
            actual = int(raw)
        except (ValueError, OSError) as exc:
            raise KernelIdentityError("本目录尚未发布有效的内核地址") from exc
        if (not isinstance(owner, dict) or type(owner.get("version")) is not int
                or owner["version"] != 1 or owner.get("purpose") != "server"
                or owner.get("transport") != "http"
                or not isinstance(owner.get("host"), str)
                or owner["host"].lower() != socket.gethostname().lower()
                or type(owner.get("pid")) is not int or not 0 < owner["pid"] <= 0x7fffffff
                or not isinstance(owner.get("instanceId"), str)
                or not re.fullmatch(r"[a-f0-9]{32}", owner["instanceId"])
                or not 0 < actual < 65536 or (port is not None and port != actual)
                or (pid is not None and pid != owner["pid"])
                or (instance is not None and instance != owner["instanceId"])):
            raise KernelIdentityError("数据目录、内核进程或连接记录不匹配")
        return cls(owner["pid"], actual, owner["instanceId"])

    def request(self, method: str, path: str, data: bytes | None, headers: dict,
                timeout: float, *, limit: int | None = None) -> tuple[int, bytes]:
        # 先用无业务数据的健康请求核对目录，再在同一条连接上提交。拒绝重连、
        # 重定向和代理，避免将 token 或写入正文发给刚接管端口的另一个服务。
        expected = {"X-Whale-Expected-Instance": self.instance}
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=min(timeout, 3))
        try:
            connection.request("GET", "/healthz", headers=expected)
            response = connection.getresponse()
            if response.status != 200 or response.getheader("X-Whale-Instance") != self.instance:
                raise KernelIdentityError("内核实例已变更")
            try:
                health = json.loads(response.read(16 * 1024))
            except ValueError as exc:
                raise KernelIdentityError("无效的内核身份响应") from exc
            if (not isinstance(health, dict) or health.get("ok") is not True
                    or health.get("up") is not True or health.get("service") != "whale-girl"
                    or type(health.get("pid")) is not int or health["pid"] != self.pid
                    or connection.sock is None):
                raise KernelIdentityError("内核身份与数据目录不匹配")
            connection.auto_open = False
            connection.sock.settimeout(timeout)
            connection.request(method, path, body=data, headers={**headers, **expected})
            response = connection.getresponse()
            if response.getheader("X-Whale-Instance") != self.instance:
                raise KernelIdentityError("内核响应与当前会话不匹配")
            return response.status, response.read(limit + 1 if limit is not None else None)
        except http.client.HTTPException as exc:
            raise OSError("内核连接中断") from exc
        finally:
            connection.close()
