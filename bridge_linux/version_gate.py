"""Strict client compatibility gate for the Linux WeChat bridge."""

from __future__ import annotations

import os
import shutil
import subprocess
from dataclasses import dataclass

SUPPORTED_WECHAT_VERSION = "4.1.13.29"


class VersionGateError(RuntimeError):
    pass


class ClientMissingError(VersionGateError):
    """The client has not been installed yet."""


@dataclass(frozen=True)
class ClientInfo:
    executable: str
    version: str


def _dpkg_version(executable: str) -> str:
    if not shutil.which("dpkg-query"):
        return ""
    try:
        out = subprocess.check_output(
            ["dpkg-query", "-W", "-f=${Version}", "wechat"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=5,
        ).strip()
    except Exception:
        return ""
    if not out:
        return ""
    return out.split("-", 1)[0].split("+", 1)[0]


def client_version(executable: str | None = None) -> ClientInfo:
    exe = executable or shutil.which("wechat") or ""
    if not exe or not os.path.exists(exe):
        raise ClientMissingError("未找到 Linux 微信客户端（/usr/bin/wechat）")
    version = _dpkg_version(exe)
    if not version:
        raise VersionGateError("无法读取微信客户端版本；首版只支持 Ubuntu 24.04 的官方 deb")
    return ClientInfo(executable=exe, version=version)


def check_client_version(executable: str | None = None) -> ClientInfo:
    info = client_version(executable)
    if info.version != SUPPORTED_WECHAT_VERSION:
        raise VersionGateError(
            f"Linux 微信桥只支持 {SUPPORTED_WECHAT_VERSION}，当前为 {info.version}"
        )
    return info
