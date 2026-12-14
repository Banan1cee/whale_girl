"""Visible login state, explicit login controls and short-lived QR presentation."""

from __future__ import annotations

import base64
import time
from dataclasses import dataclass
from typing import Any

from .atspi import AtspiBridgeError, AtspiWechat, _bounds, _mouse_click, _walk
from .session import BaseSession, wechat_pids
from .x11 import X11WindowController, X11WindowError, _gdk_window, map_atspi_bounds


LOGIN_BUTTONS = {
    'continue': frozenset({'登录', '进入微信', 'log in', 'login', 'enter wechat'}),
    'show-qr': frozenset({'切换账号', '重新扫码', 'switch account', 'scan again'}),
}


def _visible(node: Any) -> bool:
    try:
        import gi
        gi.require_version('Atspi', '2.0')
        from gi.repository import Atspi
        states = node.get_state_set()
        bounds = _bounds(node)
        return (states.contains(Atspi.StateType.SHOWING)
                and states.contains(Atspi.StateType.VISIBLE)
                and len(bounds) == 4 and min(bounds[2:]) > 0)
    except Exception:
        return False


def _login_nodes(probe: AtspiWechat, pid: int) -> list:
    application = probe.find_application()
    if int(application.get_process_id()) != pid:
        raise AtspiBridgeError('window_pid_changed', 'login UI does not belong to the WeChat process')
    return [item for item in _walk(application) if _visible(item.node)]


def _buttons(items: list, operation: str) -> list:
    return [item for item in items if item.role == 'push button'
            and item.name.strip().casefold() in LOGIN_BUTTONS[operation]]


def _logged_in_shell(items: list) -> bool:
    navigation = any(item.role == 'tool bar' and item.name.strip().casefold() in {'导航', 'navigation'}
                     for item in items)
    conversations = any(item.role == 'list' and item.name.strip().casefold() in {'会话', 'chats', 'conversations'}
                        for item in items)
    return navigation and conversations


@dataclass(frozen=True)
class LoginSnapshot:
    status: str
    reason: str
    automaticSend: bool = False
    accountVisible: bool = False
    availableActions: tuple[str, ...] = ()

    def as_dict(self) -> dict[str, Any]:
        return {
            "status": self.status,
            "reason": self.reason,
            "automaticSend": self.automaticSend,
            "accountVisible": self.accountVisible,
            "availableActions": list(self.availableActions),
        }


def login_status(
    session: BaseSession | None,
    client: AtspiWechat | None = None,
) -> LoginSnapshot:
    if session is None or session.status().state != "running":
        return LoginSnapshot("unavailable", "session_not_running")
    pids = wechat_pids()
    if not pids:
        return LoginSnapshot("logged_out", "wechat_not_running")
    if len(pids) > 1:
        return LoginSnapshot("verification_required", "multiple_wechat_processes")
    probe = client or AtspiWechat()
    try:
        state = probe.inspect()
    except AtspiBridgeError as exc:
        return LoginSnapshot("verification_required", exc.code)
    if state.get("ok") is True:
        return LoginSnapshot(
            "logged_in",
            "chat_view_ready",
            automaticSend=bool(state.get("sendReady")),
            accountVisible=bool(state.get("currentChat")),
        )
    reason = str(state.get("reason") or "accessibility_unavailable")
    try:
        items = _login_nodes(probe, pids[0])
        if _logged_in_shell(items):
            return LoginSnapshot('logged_in', 'conversation_list_ready')
        labels = {item.name.strip().casefold() for item in items}
        actions = tuple(key for key in LOGIN_BUTTONS if len(_buttons(items, key)) == 1)
        if labels & {'网络连接已断开', '无法加载', 'network disconnected'}:
            return LoginSnapshot('verification_required', 'login_network_unavailable', availableActions=actions)
        if labels & {'请在手机上确认登录', '请在手机上确认', '需在手机上完成登录',
                     '上次在锁定状态下退出微信，本次登录需要通过手机确认。',
                     'confirm on your phone', 'confirm login on phone'}:
            return LoginSnapshot('awaiting_phone', 'phone_confirmation_required', availableActions=actions)
        if 'continue' in actions:
            return LoginSnapshot('awaiting_login', 'remembered_account_login_required', availableActions=actions)
        if labels & {'二维码', '扫码登录', 'qr code', 'scan to log in'}:
            return LoginSnapshot('awaiting_scan', 'qr_view_visible', availableActions=actions)
        return LoginSnapshot('verification_required', reason, availableActions=actions)
    except AtspiBridgeError as exc:
        return LoginSnapshot('verification_required', exc.code)
    except Exception:
        return LoginSnapshot('verification_required', 'login_view_unavailable')


def login_action(session: BaseSession | None, operation: str,
                 client: AtspiWechat | None = None) -> dict[str, Any]:
    """Click one allowlisted visible login button, never arbitrary desktop input."""
    if operation not in LOGIN_BUTTONS:
        raise AtspiBridgeError('login_action_invalid', 'unknown login operation')
    probe = client or AtspiWechat()
    state = login_status(session, probe)
    if operation not in state.availableActions:
        raise AtspiBridgeError('login_action_unavailable', 'the requested login button is not visible')
    pids = wechat_pids()
    if len(pids) != 1:
        raise AtspiBridgeError('wechat_process_ambiguous', 'cannot identify one WeChat process')
    controller = X11WindowController()
    try:
        window = controller.activate(controller.find_main_window(pids[0]))
        # Activation can change Qt screens. Resolve the button again before input.
        if probe.inspect().get('ok') is True:
            raise AtspiBridgeError('login_action_unavailable', 'WeChat is already logged in')
        items = _login_nodes(probe, pids[0])
        if _logged_in_shell(items):
            raise AtspiBridgeError('login_action_unavailable', 'WeChat is already logged in')
        buttons = _buttons(items, operation)
        if len(buttons) != 1:
            raise AtspiBridgeError('login_button_ambiguous', 'cannot identify one visible login button')
        button = buttons[0]
        frames = [item for item in items if item.role in {'frame', 'window'}
                  and button.path[:len(item.path)] == item.path]
        if not frames:
            raise AtspiBridgeError('login_frame_missing', 'cannot identify the login window geometry')
        frame = max(frames, key=lambda item: len(item.path))
        physical = map_atspi_bounds(_bounds(frame.node), _bounds(button.node), window.bounds)
        controller.assert_foreground(window)
        if not _mouse_click(physical):
            raise AtspiBridgeError('login_click_failed', 'login button click was rejected')
    except X11WindowError as exc:
        raise AtspiBridgeError(exc.code, str(exc)) from exc
    return {'operation': operation, 'clicked': True, 'automaticSend': False,
            'requiresResumeCheck': True}


def capture_login_qr(
    session: BaseSession | None,
    client: AtspiWechat | None = None,
    *,
    ttl_seconds: int = 60,
) -> dict[str, Any]:
    """Capture a detected QR code from the isolated WeChat window in memory."""
    if session is None or session.status().state != "running":
        raise AtspiBridgeError("session_not_running", "the Linux session is not running")
    if login_status(session, client).status != 'awaiting_scan':
        raise AtspiBridgeError('qr_not_visible', 'WeChat is not showing its QR login page')
    pids = wechat_pids()
    if len(pids) != 1:
        raise AtspiBridgeError("wechat_process_ambiguous", "cannot identify one WeChat process")
    try:
        import cv2
        import gi
        import numpy

        gi.require_version("Gdk", "3.0")
        from gi.repository import Gdk
    except Exception as exc:
        raise AtspiBridgeError(
            "qr_detector_unavailable",
            "OpenCV, NumPy, and GDK are required for QR detection",
        ) from exc

    controller = X11WindowController()
    try:
        window = controller.find_main_window(pids[0])
        native = _gdk_window(window.xid)
    except X11WindowError as exc:
        raise AtspiBridgeError(exc.code, str(exc)) from exc
    image = Gdk.pixbuf_get_from_window(
        native,
        0,
        0,
        native.get_width(),
        native.get_height(),
    )
    if image is None:
        raise AtspiBridgeError("window_capture_unavailable", "cannot capture the WeChat window")
    ok, png = image.save_to_bufferv("png", [], [])
    if not ok or not png:
        raise AtspiBridgeError("window_capture_unavailable", "cannot encode the WeChat window")
    encoded = numpy.frombuffer(png, dtype=numpy.uint8)
    frame = cv2.imdecode(encoded, cv2.IMREAD_COLOR)
    if frame is None:
        raise AtspiBridgeError("window_capture_invalid", "window capture could not be decoded")
    # QRCodeDetector returns one candidate. A crop is returned instead of the
    # full desktop, so messages in the rest of the WeChat window are not exposed.
    crop = _qr_crop(frame, cv2)
    crop_ok, crop_png = cv2.imencode(".png", crop, [cv2.IMWRITE_PNG_COMPRESSION, 3])
    if not crop_ok:
        raise AtspiBridgeError("qr_capture_failed", "QR crop could not be encoded")
    now = time.time()
    return {
        "status": "awaiting_scan",
        "expiresAt": now + max(20, min(180, int(ttl_seconds))),
        "mime": "image/png",
        "data": base64.b64encode(crop_png.tobytes()).decode("ascii"),
        "bodyLogged": False,
        "cached": False,
    }


def _qr_crop(frame: Any, cv2: Any) -> Any:
    detected, points = cv2.QRCodeDetector().detect(frame)
    if not detected or points is None:
        raise AtspiBridgeError("qr_not_visible", "no QR code is currently visible")
    xs = [float(point[0]) for point in points[0]]
    ys = [float(point[1]) for point in points[0]]
    margin = 12
    left = max(0, int(min(xs)) - margin)
    top = max(0, int(min(ys)) - margin)
    right = min(frame.shape[1], int(max(xs)) + margin)
    bottom = min(frame.shape[0], int(max(ys)) + margin)
    return frame[top:bottom, left:right]
