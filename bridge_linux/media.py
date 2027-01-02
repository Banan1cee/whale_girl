"""Bounded attachment handling and a deterministic image clipboard adapter."""

from __future__ import annotations

import os
import json
import shutil
import secrets
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .atspi import (AtspiWechat, _action, _click_action_index,
                    _clear, _text_value, _mouse_click)
from .x11 import X11WindowController, X11WindowError, map_atspi_bounds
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
    """Paste one image into an empty editor and submit its verified preview."""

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
        if not _clear(nodes.input_node):
            raise MediaError('draft_not_empty', 'existing draft must be cleared before image paste')

        def checked_editor():
            current = self.client.nodes(target)
            if (current.title != target or current.editor_path != nodes.editor_path
                    or current.frame_bounds != nodes.frame_bounds
                    or int(current.application.get_process_id()) != pid):
                raise MediaError("foreground_target_changed", "target changed before image submission")
            return current

        try:
            pid = int(nodes.application.get_process_id())
            controller = X11WindowController()
            window = controller.find_main_window(pid, target, frame_bounds=nodes.frame_bounds)
            window = controller.activate(window)
            fresh = checked_editor()
            if not _clear(fresh.input_node):
                raise MediaError('draft_not_empty', 'existing draft must be cleared before image paste')
            if fresh.input_node.get_component_iface().grab_focus() is False:
                raise MediaError('editor_focus_failed', 'image editor could not receive focus')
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
        if not _clear(checked_editor().input_node):
            raise MediaError('draft_not_empty', 'existing draft must be cleared before image paste')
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
        fresh = checked_editor()
        controller.assert_foreground(window)
        if _text_value(fresh.input_node) != '\ufffc':
            raise MediaError('image_preview_unverified', 'one inline image was not verified after paste')
        click_index = _click_action_index(fresh.send_button)
        if click_index is not None:
            accepted = _action(fresh.send_button).do_action(click_index)
        else:
            physical = map_atspi_bounds(fresh.frame_bounds, fresh.send_bounds, window.bounds)
            controller.assert_foreground(window)
            accepted = _mouse_click(physical)
        return {
            "status": "submitted" if accepted is not False else "not_sent",
            "kind": media.kind,
            "bytes": media.bytes,
            "bodyLogged": False,
        }


class VoicePressSender:
    """Record private playback through the verified native voice recorder."""

    VOICE_NAMES = {'发语音', '按住说话', '按住 说话', 'hold to talk', 'send voice message'}

    def __init__(self, client: AtspiWechat | None = None):
        self.client = client or AtspiWechat()
        self.control = getattr(self.client, 'control', None)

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
        from .login import _visible

        nodes = self.client.nodes(target)
        buttons = [
                item for item in _walk(nodes.application)
                if item.role == "push button"
                and nodes.editor_path and item.path[:1] == nodes.editor_path[:1]
                and _normalize_title(item.name) in {_normalize_title(name) for name in self.VOICE_NAMES}
                and _bounds(item.node) and _visible(item.node)
        ]
        if len(buttons) != 1:
            raise MediaError('voice_button_unavailable', 'one visible voice recording button is required')
        return nodes, buttons[0]

    def _recorder(self, target: str):
        from .atspi import _bounds, _walk, infer_current_chat
        from .login import _visible
        from .navigator import AtspiNavigationAdapter

        app = self.client.find_application()
        if infer_current_chat(app) != target or AtspiNavigationAdapter(self.client).selected_row() != target:
            raise MediaError('foreground_target_changed', 'recording target is no longer selected')
        items = [item for item in _walk(app) if _visible(item.node)]
        frames = [item for item in items if item.role == 'frame']
        buttons = {}
        for key, names in [('cancel', {'取消', 'Cancel'}),
                           ('send', {'发送语音', '发送语音消息', 'Send voice message'})]:
            matches = [item for item in items if item.role == 'push button' and item.name in names]
            if len(matches) != 1:
                raise MediaError('voice_recorder_unverified', 'voice recorder controls are not unique')
            buttons[key] = matches[0]
        if len(frames) != 1:
            raise MediaError('voice_recorder_unverified', 'voice recorder frame is not unique')
        return app, _bounds(frames[0].node), buttons

    @staticmethod
    def _audio_list(pactl: str, kind: str) -> list[dict]:
        result = subprocess.run([pactl, '--format=json', 'list', kind],
                                capture_output=True, text=True, timeout=5)
        if not result.returncode:
            items = json.loads(result.stdout)
            if isinstance(items, list) and all(isinstance(item, dict) for item in items):
                return items
        raise MediaError('audio_capture_unavailable', 'audio capture could not be inspected')

    def _capture_ready(self, pactl: str, source_name: str, pid: int) -> bool:
        sources = [s for s in self._audio_list(pactl, 'sources') if s.get('name') == source_name]
        streams = self._audio_list(pactl, 'source-outputs')
        if len(sources) != 1 or len(streams) > 1:
            raise MediaError('audio_capture_ambiguous', 'voice capture source or stream is not unique')
        if not streams:
            return False
        stream = streams[0]
        props = stream.get("properties") or {}
        if props.get("application.process.binary") != "wechat" or str(props.get("application.process.id")) != str(pid):
            raise MediaError('audio_wrong_pid', 'recording belongs to a different process')
        # Never move a live microphone recording into a voice message.
        if int(stream["source"]) != int(sources[0]["index"]):
            raise MediaError('audio_wrong_source', 'recorder did not start on the private monitor')
        return True

    @automatic_ui_write
    def send(self, path: Path | str, target: str, *, can_submit=None,
             before_record=None, cancelled=None) -> dict[str, Any]:
        def check_allowed():
            if (cancelled and cancelled()) or (can_submit and not can_submit()):
                raise MediaError('voice_cancelled', 'voice permission or account changed')

        check_allowed()
        media = validate_media_file(path, kind="voice")
        pactl = self._require("pactl")
        paplay = self._require("paplay")
        ffprobe = self._require("ffprobe")
        duration = self._duration(ffprobe, media.path)
        nodes, button = self._voice_button(target)
        if not _clear(nodes.input_node):
            raise MediaError('draft_not_empty', 'voice submission requires an empty draft')
        try:
            pid = int(nodes.application.get_process_id())
            controller = X11WindowController()
            window = controller.find_main_window(pid, target, frame_bounds=nodes.frame_bounds)
            window = controller.activate(window)
        except (X11WindowError, OSError, ValueError) as exc:
            raise MediaError(
                str(getattr(exc, "code", "window_activation_failed")),
                str(exc),
            ) from exc

        # 切换默认输入可能影响正在录音的其它应用。存在录音流时不改变设备。
        if self._audio_list(pactl, 'source-outputs'):
            raise MediaError('audio_capture_busy', 'another recording is already active')
        previous = subprocess.run([pactl, 'get-default-source'], check=False,
                                  capture_output=True, text=True, timeout=5)
        if previous.returncode or not previous.stdout.strip():
            raise MediaError('audio_source_unavailable', 'the current audio source could not be verified')
        sink = "whale_voice_" + secrets.token_hex(8)
        monitor = sink + ".monitor"
        loaded = subprocess.run(
            [
                pactl,
                "load-module",
                "module-null-sink",
                "sink_name=" + sink,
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
        player = None
        recording = False
        submitted = False
        try:
            selected = subprocess.run(
                [pactl, "set-default-source", monitor],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
            )
            if selected.returncode:
                raise MediaError('audio_source_failed', 'private audio source selection failed')
            from .atspi import _bounds

            fresh, button = self._voice_button(target)
            if (int(fresh.application.get_process_id()) != pid or fresh.frame_bounds != nodes.frame_bounds
                    or fresh.editor_path != nodes.editor_path or not _clear(fresh.input_node)):
                raise MediaError('foreground_target_changed', 'recording target changed after activation')
            physical = map_atspi_bounds(
                nodes.frame_bounds,
                _bounds(button.node),
                window.bounds,
            )
            if before_record:
                before_record()
            check_allowed()
            controller.assert_foreground(window)
            if not _mouse_click(physical):
                raise MediaError('voice_open_failed', 'native recorder activation was rejected')
            recording = True
            deadline = time.monotonic() + 5
            while True:
                try:
                    self._recorder(target)
                    check_allowed()
                    if self._capture_ready(pactl, monitor, pid):
                        break
                except MediaError as exc:
                    if exc.code != 'voice_recorder_unverified':
                        raise
                if time.monotonic() >= deadline:
                    raise MediaError('voice_capture_timeout', 'native recorder and microphone stream did not become ready')
                time.sleep(.1)
            # Match the Windows lead-in/tail so recorder buffering cannot clip a short utterance.
            def check_recording():
                check_allowed()
                controller.assert_foreground(window)
                if not self._capture_ready(pactl, monitor, pid):
                    raise MediaError('audio_capture_lost', 'recording stream disappeared during playback')

            time.sleep(.5)
            check_recording()
            player = subprocess.Popen(
                [paplay, '--device=' + sink, str(media.path)],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            deadline = time.monotonic() + duration + 5
            while True:
                try:
                    player.wait(timeout=.25)
                    break
                except subprocess.TimeoutExpired:
                    if time.monotonic() >= deadline:
                        raise MediaError('audio_timeout', 'private playback timed out')
                    check_recording()
            if player.returncode:
                raise MediaError('audio_playback_failed', 'private voice playback failed')
            time.sleep(.35)
            check_recording()
            app, frame, buttons = self._recorder(target)
            controller.assert_foreground(window)
            if app.get_process_id() != pid:
                raise MediaError('window_pid_changed', 'WeChat changed during voice recording')
            send_bounds = map_atspi_bounds(frame, _bounds(buttons['send'].node), window.bounds)
            check_allowed()
            controller.assert_foreground(window)
            if not _mouse_click(send_bounds):
                raise MediaError('voice_submit_rejected', 'voice submit click was rejected')
            submitted = True
            return {
                "status": "submitted",
                "kind": "voice",
                "bytes": media.bytes,
                "durationSeconds": round(duration, 3),
                "bodyLogged": False,
            }
        finally:
            if recording and not submitted:
                try:
                    app, frame, buttons = self._recorder(target)
                    controller.assert_foreground(window)
                    if int(app.get_process_id()) == pid:
                        _mouse_click(map_atspi_bounds(frame, _bounds(buttons['cancel'].node), window.bounds))
                except Exception:
                    pass
            if player is not None and player.poll() is None:
                try:
                    player.terminate()
                    player.wait(timeout=3)
                except (OSError, subprocess.SubprocessError):
                    pass
            # 录音期间用户主动切换了输入设备时，保留其选择。
            restore = True
            try:
                current = subprocess.run([pactl, 'get-default-source'], check=False,
                                         capture_output=True, text=True, timeout=5)
                if current.returncode == 0 and current.stdout.strip():
                    restore = current.stdout.strip() == monitor
            except (OSError, subprocess.SubprocessError):
                pass
            cleanup = [["unload-module", module]]
            if restore:
                cleanup.insert(0, ["set-default-source", previous.stdout.strip()])
            for args in cleanup:
                try:
                    subprocess.run([pactl, *args], check=False, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, timeout=5)
                except (OSError, subprocess.SubprocessError):
                    continue
