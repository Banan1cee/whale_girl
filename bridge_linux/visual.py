"""Read-only bubble direction evidence for the current X11 chat."""

from __future__ import annotations

from collections import Counter

from .atspi import AtspiBridgeError, AtspiWechat, _bounds, _walk
from .x11 import X11WindowController, _gdk_window, map_atspi_bounds


def bubble_direction(pixels, width: int, height: int, stride: int, channels: int) -> str:
    """Use unequal side margins; centered or uniform rows stay unknown."""
    if (width < 20 or height < 10 or channels not in (3, 4)
            or stride < width * channels or len(pixels) < stride * (height - 1) + width * channels):
        return "unknown"
    top, bottom = height // 10, height - height // 10

    def varies(column):
        offset = top * stride + column * channels
        base = pixels[offset:offset + 3]
        for y in range(top + 1, bottom):
            offset = y * stride + column * channels
            if any(abs(pixels[offset + c] - base[c]) > 12 for c in range(3)):
                return True
        return False

    left = next((x for x in range(width) if varies(x)), None)
    right = next((x for x in range(width) if varies(width - 1 - x)), None)
    if (left is None or right is None or abs(left - right) <= width * 0.12
            or min(left, right) >= width * 0.2):
        return "unknown"
    return "left" if left < right else "right"


def visual_status(client: AtspiWechat, target: str) -> dict:
    """Return counts only; pixels and chat bodies never leave this call."""
    import gi

    gi.require_version("Gdk", "3.0")
    from gi.repository import Gdk

    nodes = client.nodes(target)
    controller = X11WindowController()
    window = controller.find_main_window(nodes.application.get_process_id(), nodes.title, frame_bounds=nodes.frame_bounds)
    controller.assert_foreground(window)
    native = _gdk_window(window.xid)
    image = Gdk.pixbuf_get_from_window(native, 0, 0, native.get_width(), native.get_height())
    if image is None or (image.get_width(), image.get_height()) != window.bounds[2:]:
        raise AtspiBridgeError("capture_geometry_mismatch", "窗口截图尺寸与物理窗口不一致")
    counts = Counter({"left": 0, "right": 0, "unknown": 0})
    for row in _walk(nodes.message_list):
        if row.role != "list item":
            continue
        try:
            x, y, width, height = map_atspi_bounds(nodes.frame_bounds, _bounds(row.node), window.bounds)
        except RuntimeError:
            counts["unknown"] += 1
            continue
        x -= window.bounds[0]
        y -= window.bounds[1]
        if x < 0 or y < 0 or x + width > image.get_width() or y + height > image.get_height():
            counts["unknown"] += 1
            continue
        crop = image.new_subpixbuf(x, y, width, height)
        counts[bubble_direction(crop.get_pixels(), width, height, crop.get_rowstride(), crop.get_n_channels())] += 1
    controller.assert_foreground(window)
    fresh = client.nodes(target)
    if fresh.title != nodes.title or fresh.messages != nodes.messages or fresh.frame_bounds != nodes.frame_bounds:
        raise AtspiBridgeError("capture_target_changed", "截图期间会话、消息或窗口发生变化")
    return {"ok": True, "directionCounts": dict(counts), "bodyLogged": False,
            "senderIdentityVerified": False, "automaticReceiveReady": False}
