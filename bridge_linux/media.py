"""Bounded attachment handling and a deterministic image clipboard adapter."""

from __future__ import annotations

import os
import shutil
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .atspi import AtspiBridgeError, AtspiWechat, _action, _action_count, _click_action_index
from .x11 import X11WindowController, X11WindowError
from .runtime_control import automatic_ui_write

MAX_IMAGE_BYTES = 20 * 1024 * 1024
IMAGE_EXTENSIONS = frozenset({".png", ".jpg", ".jpeg", ".gif", ".webp"})
AUDIO_EXTENSIONS = frozenset({".wav", ".ogg", ".opus", ".mp3", ".m4a"})
MEDIA_TYPES = {
    "图片": "image",
    "动画表情": "sticker",
    "语音": "voice",
    "视频": "video",
    "文件/链接/卡片": "attachment",
}


class MediaError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class MediaFile:
    path: Path
    kind: str
    bytes: int
    mime: str


def validate_media_file(path: Path | str, *, kind: str = "image") -> MediaFile:
    target = Path(path).expanduser()
    if not target.is_absolute():
        raise MediaError("media_path_relative", "media path must be absolute")
    if target.is_symlink() or not target.is_file():
        raise MediaError("media_file_invalid", "media file does not exist or is a symlink")
    size = target.stat().st_size
    if size <= 0 or size > MAX_IMAGE_BYTES:
        raise MediaError("media_size_invalid", "media file size is outside the allowed range")
    suffix = target.suffix.casefold()
    if kind in {"image", "sticker"} and suffix not in IMAGE_EXTENSIONS:
        raise MediaError("media_type_invalid", "media file is not a supported image")
    if kind == "voice" and suffix not in AUDIO_EXTENSIONS:
        raise MediaError("media_type_invalid", "media file is not a supported audio file")
    mime = {
        ".png": "image/png",
        ".jpg": "image/jpeg",
        ".jpeg": "image/jpeg",
        ".gif": "image/gif",
        ".webp": "image/webp",
        ".wav": "audio/wav",
        ".ogg": "audio/ogg",
        ".opus": "audio/opus",
        ".mp3": "audio/mpeg",
        ".m4a": "audio/mp4",
    }.get(suffix, "application/octet-stream")
    return MediaFile(path=target, kind=kind, bytes=size, mime=mime)


def media_kind(message: dict[str, Any]) -> str:
    return MEDIA_TYPES.get(str(message.get("type") or ""), "unknown")


def media_readback_matches(
    message: dict[str, Any],
    *,
    kind: str,
) -> bool:
    expected = "sticker" if kind == "sticker" else "image"
    return media_kind(message) == expected


class ImageClipboardSender:
    """Paste one validated image, then click the verified AT-SPI send action."""

    def __init__(self, client: AtspiWechat | None = None):
        self.client = client or AtspiWechat()
        self.control = getattr(self.client, 'control', None)

    def _require(self, name: str) -> str:
        path = shutil.which(name)
        if not path:
            raise MediaError("media_dependency_missing", f"{name} is required")
        return path

    @automatic_ui_write
    def send(self, path: Path | str, target: str) -> dict[str, Any]:
        media = validate_media_file(path, kind="image")
        xclip = self._require("xclip")
        xdotool = self._require("xdotool")
        nodes = self.client.nodes(target)
        action = _action(nodes.send_button)
        click_index = _click_action_index(nodes.send_button)
        if action is None or click_index is None or _action_count(nodes.send_button) < 1:
            raise MediaError("send_action_unavailable", "send button has no click action")
        try:
            pid = int(nodes.application.get_process_id())
            controller = X11WindowController()
            window = controller.find_main_window(pid, target)
            window = controller.activate(window)
        except (X11WindowError, OSError, ValueError) as exc:
            raise MediaError(
                str(getattr(exc, "code", "window_activation_failed")),
                str(exc),
            ) from exc
        loaded = subprocess.run(
            [xclip, "-selection", "clipboard", "-t", media.mime, "-i", str(media.path)],
            check=False,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=8,
        )
        if loaded.returncode != 0:
            raise MediaError("clipboard_load_failed", "image could not be placed on the clipboard")
        controller.assert_foreground(window)
        pasted = subprocess.run(
            [xdotool, "key", "--window", str(window.xid), "ctrl+v"],
            check=False,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5,
        )
        if pasted.returncode != 0:
            raise MediaError("media_paste_failed", "image paste command was rejected")
        time.sleep(0.4)
        fresh = self.client.nodes(target)
        controller.assert_foreground(window)
        if fresh.title != target or fresh.editor_path != nodes.editor_path:
            raise MediaError("foreground_target_changed", "target changed before image submission")
        accepted = _action(fresh.send_button).do_action(click_index)
        return {
            "status": "submitted" if accepted is not False else "not_sent",
            "kind": media.kind,
            "bytes": media.bytes,
            "bodyLogged": False,
        }


class VoicePressSender:
    """Play one audio file into a private PulseAudio sink and hold the voice button."""

    VOICE_NAMES = {"语音", "voice", "按住说话", "按住 说话", "语音输入", "voice input"}

    def __init__(self, client: AtspiWechat | None = None):
        self.client = client or AtspiWechat()

    def _require(self, name: str) -> str:
        path = shutil.which(name)
        if not path:
            raise MediaError("media_dependency_missing", f"{name} is required")
        return path

    def _duration(self, ffprobe: str, path: Path) -> float:
        result = subprocess.run(
            [
                ffprobe,
                "-v", "error",
                "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1",
                str(path),
            ],
            check=False,
            capture_output=True,
            text=True,
            timeout=10,
        )
        try:
            duration = float(result.stdout.strip())
        except (TypeError, ValueError):
            duration = 0.0
        if result.returncode != 0 or not 0.4 <= duration <= 60.0:
            raise MediaError("audio_duration_invalid", "audio duration must be 0.4-60 seconds")
        return duration

    def _voice_button(self, target: str):
        from .atspi import _bounds, _normalize_title, _walk

        app = self.client.find_application()
        nodes = self.client.nodes(target)
        button = next(
            (
                item for item in _walk(app)
                if item.role == "push button"
                and _normalize_title(item.name) in {_normalize_title(name) for name in self.VOICE_NAMES}
                and _bounds(item.node)
            ),
            None,
        )
        if button is None:
            raise MediaError("voice_button_unavailable", "voice button is not exposed by AT-SPI")
        return nodes, button

    def send(self, path: Path | str, target: str) -> dict[str, Any]:
        media = validate_media_file(path, kind="voice")
        pactl = self._require("pactl")
        paplay = self._require("paplay")
        xdotool = self._require("xdotool")
        ffprobe = self._require("ffprobe")
        duration = self._duration(ffprobe, media.path)
        nodes, button = self._voice_button(target)
        try:
            pid = int(nodes.application.get_process_id())
            controller = X11WindowController()
            window = controller.find_main_window(pid, target)
            window = controller.activate(window)
        except (X11WindowError, OSError, ValueError) as exc:
            raise MediaError(
                str(getattr(exc, "code", "window_activation_failed")),
                str(exc),
            ) from exc

        loaded = subprocess.run(
            [
                pactl,
                "load-module",
                "module-null-sink",
                "sink_name=whale_voice_audio",
                "rate=48000",
                "channels=1",
            ],
            check=False,
            capture_output=True,
            text=True,
            timeout=8,
        )
        module = loaded.stdout.strip()
        if loaded.returncode != 0 or not module.isdigit():
            raise MediaError("audio_sink_failed", "private PulseAudio sink could not be created")
        try:
            subprocess.run(
                [pactl, "set-default-source", "whale_voice_audio.monitor"],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
            )
            from .x11 import map_atspi_bounds

            physical = map_atspi_bounds(
                nodes.frame_bounds,
                _bounds(button.node),
                window.bounds,
            )
            x = physical[0] + physical[2] // 2
            y = physical[1] + physical[3] // 2
            controller.assert_foreground(window)
            player = subprocess.Popen(
                [paplay, "--device=whale_voice_audio", str(media.path)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            pressed = subprocess.run(
                [xdotool, "mousemove", str(x), str(y), "mousedown", "1"],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
            )
            if pressed.returncode != 0:
                player.terminate()
                raise MediaError("voice_press_failed", "voice button press was rejected")
            time.sleep(duration + 0.15)
            released = subprocess.run(
                [xdotool, "mouseup", "1"],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
            )
            player.wait(timeout=8)
            if released.returncode != 0:
                raise MediaError("voice_release_failed", "voice button release was rejected")
            fresh = self.client.nodes(target)
            controller.assert_foreground(window)
            if fresh.title != target:
                raise MediaError("foreground_target_changed", "target changed during voice submission")
            return {
                "status": "submitted",
                "kind": "voice",
                "bytes": media.bytes,
                "durationSeconds": round(duration, 3),
                "bodyLogged": False,
            }
        finally:
            subprocess.run(
                [pactl, "unload-module", module],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
            )
