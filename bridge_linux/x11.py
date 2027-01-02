"""X11 window identity and activation without process injection."""

from __future__ import annotations

import re
import shutil
import subprocess
import time
from dataclasses import dataclass


class X11WindowError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def map_atspi_bounds(
    atspi_frame: tuple[int, int, int, int],
    target: tuple[int, int, int, int],
    physical_frame: tuple[int, int, int, int],
) -> tuple[int, int, int, int]:
    if len(atspi_frame) != 4 or len(target) != 4 or len(physical_frame) != 4:
        raise X11WindowError("coordinate_map_invalid", "窗口或控件几何缺失")
    ax, ay, aw, ah = atspi_frame
    tx, ty, tw, th = target
    px, py, pw, ph = physical_frame
    if min(aw, ah, tw, th, pw, ph) <= 0:
        raise X11WindowError("coordinate_map_invalid", "坐标映射包含非正尺寸")
    sx = pw / float(aw)
    sy = ph / float(ah)
    if sx <= 0 or sy <= 0 or abs(sx - sy) > 0.15:
        raise X11WindowError("coordinate_scale_mismatch", "AT-SPI 与 X11 窗口缩放比例不一致")
    if not 0.75 <= sx <= 4.0:
        raise X11WindowError("coordinate_scale_mismatch", "窗口缩放比例超出安全范围")
    mapped = (
        px + round((tx - ax) * sx),
        py + round((ty - ay) * sy),
        max(1, round(tw * sx)),
        max(1, round(th * sy)),
    )
    mx, my, mw, mh = mapped
    if mx < px or my < py or mx + mw > px + pw or my + mh > py + ph:
        raise X11WindowError("coordinate_outside_window", "映射后的发送按钮不在物理窗口内")
    return mapped


@dataclass(frozen=True)
class WindowInfo:
    xid: int
    pid: int
    title: str
    bounds: tuple[int, int, int, int]


def _xprop(*args: str) -> str:
    if not shutil.which("xprop"):
        raise X11WindowError("xprop_missing", "缺少 xprop，无法证明前台窗口属于微信")
    try:
        result = subprocess.run(
            ["xprop", *args],
            check=False,
            capture_output=True,
            text=True,
            timeout=3,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise X11WindowError("xprop_failed", f"xprop 执行失败：{type(exc).__name__}") from exc
    if result.returncode != 0:
        raise X11WindowError("xprop_failed", "xprop 无法读取窗口属性")
    return result.stdout


def client_window_ids() -> tuple[int, ...]:
    text = _xprop("-root", "_NET_CLIENT_LIST")
    return tuple(int(value, 16) for value in re.findall(r"0x[0-9a-fA-F]+", text))


def window_info(xid: int) -> WindowInfo:
    text = _xprop("-id", hex(int(xid)), "_NET_WM_PID", "WM_NAME", "_NET_WM_NAME")
    pid_match = re.search(r"_NET_WM_PID\(CARDINAL\)\s*=\s*(\d+)", text)
    if not pid_match:
        raise X11WindowError("window_pid_missing", "窗口缺少 _NET_WM_PID")
    names = re.findall(r'(?:WM_NAME|_NET_WM_NAME)[^=]*=\s*"([^"]*)"', text)
    title = names[-1] if names else ""
    if not shutil.which("xwininfo"):
        raise X11WindowError("xwininfo_missing", "缺少 xwininfo，无法证明窗口物理几何")
    try:
        geometry = subprocess.run(
            ["xwininfo", "-id", hex(int(xid))],
            check=False,
            capture_output=True,
            text=True,
            timeout=3,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise X11WindowError("xwininfo_failed", f"xwininfo 执行失败：{type(exc).__name__}") from exc
    if geometry.returncode != 0:
        raise X11WindowError("xwininfo_failed", "xwininfo 无法读取窗口几何")
    fields = {}
    for line in geometry.stdout.splitlines():
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        fields[key.strip()] = value.strip()
    try:
        bounds = (
            int(fields["Absolute upper-left X"]),
            int(fields["Absolute upper-left Y"]),
            int(fields["Width"]),
            int(fields["Height"]),
        )
    except (KeyError, ValueError) as exc:
        raise X11WindowError("xwininfo_invalid", "xwininfo 返回的窗口几何不完整") from exc
    return WindowInfo(xid=int(xid), pid=int(pid_match.group(1)), title=title, bounds=bounds)


def _gdk_window(xid: int):
    import gi

    gi.require_version("Gdk", "3.0")
    gi.require_version("GdkX11", "3.0")
    from gi.repository import Gdk, GdkX11

    display = Gdk.Display.get_default()
    if display is None:
        raise X11WindowError("display_unavailable", "没有可用的 X11 显示")
    try:
        window = GdkX11.X11Window.foreign_new_for_display(display, int(xid))
    except Exception as exc:
        raise X11WindowError("window_lookup_failed", f"无法取得 X11 窗口：{type(exc).__name__}") from exc
    if window is None:
        raise X11WindowError("window_missing", "X11 窗口不存在")
    return window


def active_xid() -> int:
    import gi

    gi.require_version("Gdk", "3.0")
    gi.require_version("GdkX11", "3.0")
    from gi.repository import Gdk, GdkX11

    screen = Gdk.Screen.get_default()
    if screen is None:
        raise X11WindowError("display_unavailable", "没有可用的 X11 屏幕")
    window = GdkX11.X11Screen.get_active_window(screen)
    return int(window.get_xid()) if window is not None else 0


class X11WindowController:
    def find_main_window(self, pid: int, title: str = "", *, frame_bounds: tuple[int, int, int, int] | None = None) -> WindowInfo:
        wanted_pid = int(pid)
        wanted_title = str(title or "").strip()
        matches = []
        for xid in client_window_ids():
            try:
                info = window_info(xid)
            except X11WindowError:
                continue
            if info.pid != wanted_pid:
                continue
            if wanted_title and info.title != wanted_title and info.title.casefold() not in {"微信", "wechat", "weixin"}:
                continue
            matches.append(info)
        if not matches:
            raise X11WindowError("main_window_missing", "找不到属于当前微信 PID 的主窗口")
        if len(matches) > 1 and frame_bounds and len(frame_bounds) == 4 and min(frame_bounds[2:]) > 0:
            # Match all four AT-SPI frame coordinates against standard 1x/2x X11 scaling.
            # Never guess based on window size, order, or the PID alone.
            proven = [info for info in matches if any(all(abs(p - scale * a) <= 4 for p, a in zip(info.bounds, frame_bounds)) for scale in (1, 2))]
            if len(proven) == 1:
                return proven[0]
        if len(matches) > 1:
            raise X11WindowError("main_window_ambiguous", "当前微信 PID 对应多个候选主窗口")
        return matches[0]

    def activate(self, info: WindowInfo, timeout: float = 2.0) -> WindowInfo:
        from .settings import allow_restore, load_config

        window = _gdk_window(info.xid)
        restore = allow_restore(load_config())
        if not restore:
            if not window.is_visible():
                raise X11WindowError("window_restore_disabled", "已禁止恢复隐藏的微信窗口")
            from gi.repository import Gdk
            if window.get_state() & (Gdk.WindowState.ICONIFIED | Gdk.WindowState.WITHDRAWN):
                raise X11WindowError("window_restore_disabled", "已禁止恢复最小化的微信窗口")
        try:
            if restore:
                window.show()
            window.raise_()
            window.focus(0)
            display = window.get_display()
            flush = getattr(display, "flush", None)
            if flush is not None:
                flush()
        except Exception as exc:
            raise X11WindowError("window_activation_failed", f"激活微信主窗失败：{type(exc).__name__}") from exc
        deadline = time.monotonic() + max(0.1, float(timeout))
        while time.monotonic() < deadline:
            if active_xid() == info.xid:
                fresh = window_info(info.xid)
                self._assert_unchanged(info, fresh)
                return fresh
            time.sleep(0.05)
        raise X11WindowError("window_not_foreground", "微信主窗未成为当前前台窗口，拒绝鼠标点击")

    @staticmethod
    def _assert_unchanged(info: WindowInfo, fresh: WindowInfo) -> None:
        if fresh.pid != info.pid:
            raise X11WindowError("window_pid_changed", "微信窗口 PID 在点击前发生变化")
        if fresh.title != info.title or fresh.bounds != info.bounds:
            raise X11WindowError("window_changed", "微信窗口标题或几何在点击前发生变化")

    def assert_foreground(self, info: WindowInfo) -> None:
        if active_xid() != info.xid:
            raise X11WindowError("window_not_foreground", "微信主窗不是当前前台窗口，拒绝鼠标点击")
        self._assert_unchanged(info, window_info(info.xid))
