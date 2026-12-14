"""Read-only login status and short-lived QR presentation."""

from __future__ import annotations

import base64
import time
from dataclasses import dataclass
from typing import Any

from .atspi import AtspiBridgeError, AtspiWechat
from .session import BaseSession, wechat_pids
from .x11 import X11WindowController, X11WindowError, _gdk_window


@dataclass(frozen=True)
class LoginSnapshot:
    status: str
    reason: str
    automaticSend: bool = False
    accountVisible: bool = False

    def as_dict(self) -> dict[str, Any]:
        return {
            "status": self.status,
            "reason": self.reason,
            "automaticSend": self.automaticSend,
            "accountVisible": self.accountVisible,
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
        from .atspi import _walk
        labels = {item.name.strip().casefold() for item in _walk(probe.find_application())}
        if labels & {'请在手机上确认登录', '请在手机上确认', 'confirm on your phone', 'confirm login on phone'}:
            return LoginSnapshot('awaiting_phone', 'phone_confirmation_required')
    except Exception:
        pass
    if reason in {"application_missing", "chat_view_not_ready"}:
        return LoginSnapshot("awaiting_scan", reason)
    return LoginSnapshot("verification_required", reason)


def capture_login_qr(
    session: BaseSession | None,
    client: AtspiWechat | None = None,
    *,
    ttl_seconds: int = 60,
) -> dict[str, Any]:
    """Capture a detected QR code from the isolated WeChat window in memory."""
    if session is None or session.status().state != "running":
        raise AtspiBridgeError("session_not_running", "the Linux session is not running")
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
