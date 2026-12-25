"""Launch helpers for the Linux WeChat desktop client."""

from __future__ import annotations

import os
import shutil
import subprocess


def start_managed_wechat(
    executable: str,
    environment: dict[str, str] | None = None,
) -> subprocess.Popen:
    """Start a WeChat process owned by the selected session backend."""
    if not executable:
        raise RuntimeError("Linux WeChat executable is missing")
    env = dict(os.environ if environment is None else environment)
    env["QT_LINUX_ACCESSIBILITY_ALWAYS_ON"] = "1"
    env["QT_ACCESSIBILITY"] = "1"
    env.setdefault("NO_AT_BRIDGE", "0")
    return subprocess.Popen(
        [executable],
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def launch_wechat(executable: str | None = None) -> int:
    exe = executable or shutil.which("wechat") or ""
    if not exe:
        raise RuntimeError("未找到 Linux 微信客户端")
    # Qt only exports the accessibility tree when one of these is enabled.
    proc = start_managed_wechat(exe)
    return int(proc.pid)
