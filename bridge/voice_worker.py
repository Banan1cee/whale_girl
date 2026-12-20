"""One-shot automatic voice worker without .NET/WPF dependencies."""
from __future__ import annotations

import ctypes
import hashlib
import json
import os
import re
import sys
import time
from ctypes import wintypes
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import voice_media


user32 = ctypes.windll.user32
ULONG_PTR = ctypes.c_ulonglong if ctypes.sizeof(ctypes.c_void_p) == 8 else ctypes.c_ulong


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG), ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD), ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD), ("dwExtraInfo", ULONG_PTR),
    ]


class INPUT_UNION(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT)]


class INPUT(ctypes.Structure):
    _anonymous_ = ("u",)
    _fields_ = [("type", wintypes.DWORD), ("u", INPUT_UNION)]


def _valid_path(root: str, path: str) -> bool:
    try:
        directory = (Path(root) / "data" / "voice-send-jobs").resolve()
        full = Path(path).resolve()
        return (
            full.parent == directory
            and re.fullmatch(r"[a-f0-9]{32}\.json", full.name) is not None
            and not any(parent.is_symlink() for parent in [full.parent, full])
        )
    except OSError:
        return False


def _key(vk: int, up: bool) -> None:
    flags = 0x0002 if up else 0
    event = INPUT(type=1, u=INPUT_UNION(ki=KEYBDINPUT(vk, 0, flags, 0, 0)))
    if user32.SendInput(1, ctypes.byref(event), ctypes.sizeof(INPUT)) != 1:
        raise RuntimeError("录音按键操作失败，请检查程序权限")



def _shortcut_pressed(keys: list[int]) -> bool:
    return any(user32.GetAsyncKeyState(key) & 0x8000 for key in keys)


def _clean_chat_name(value: str) -> str:
    return re.sub(r"(?:(?:长按|按住)鼠标\s*)?语音输入(?:文字)?$", "", str(value or "").strip()).strip()


def _uia_root(hwnd: int):
    import uiautomation as auto

    return auto, auto.ControlFromHandle(hwnd)


def _chat_name(hwnd: int) -> str:
    auto, root = _uia_root(hwnd)
    field = root.Control(searchDepth=30, AutomationId="chat_input_field")
    if not field.Exists(1) or not str(field.Name or "").strip():
        raise RuntimeError("无法确认当前微信会话")
    return _clean_chat_name(field.Name)


def _has_recording_button(hwnd: int, shortcut: str) -> bool:
    auto, root = _uia_root(hwnd)
    pending = [(root, 0)]
    while pending:
        control, depth = pending.pop()
        if control.ControlTypeName == "ButtonControl" and voice_media.shortcut_matches_button(
            control.Name, shortcut
        ):
            return True
        if depth < 40:
            pending.extend((child, depth + 1) for child in control.GetChildren())
    return False


def _capture(hwnd: int, shortcut: str) -> str:
    foreground = int(user32.GetForegroundWindow())
    if foreground != hwnd:
        raise RuntimeError("请保持微信目标聊天在前台")
    chat = _chat_name(hwnd)
    if not _has_recording_button(hwnd, shortcut):
        raise RuntimeError(
            "微信的发语音快捷键与配置不一致，请在两边设置为 "
            + voice_media.shortcut_label(shortcut)
        )
    return chat


def _check_target(hwnd: int, chat: str) -> None:
    if int(user32.GetForegroundWindow()) != hwnd or _chat_name(hwnd) != chat:
        raise RuntimeError("窗口或会话已变化，取消本次录音")


def _write_result(path: Path, value: dict) -> None:
    temporary = Path(str(path) + ".tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
    os.replace(temporary, path)


def _verify_cover(audio: Path, expected_hash: str, expected_size: int) -> None:
    if not audio.is_file() or audio.stat().st_size != int(expected_size):
        raise RuntimeError("cover audio size mismatch")
    if hashlib.sha256(audio.read_bytes()).hexdigest().lower() != str(expected_hash).lower():
        raise RuntimeError("cover audio hash mismatch")


def run(root: str, path_text: str) -> int:
    if not _valid_path(root, path_text):
        return 2
    path = Path(path_text)
    audio = Path(str(path) + ".wav")
    recording = False
    held: list[int] = []
    metrics: dict = {}
    started = time.monotonic()
    try:
        with open(str(path) + ".claimed", "x", encoding="utf-8"):
            pass
        if time.time() - path.stat().st_mtime > 180:
            raise RuntimeError("任务已过期")
        job = json.loads(path.read_text(encoding="utf-8-sig"))
        settings = voice_media.load_settings(root)
        if settings.get("Enabled") is not True:
            raise RuntimeError("自动语音未启用")
        if not settings.get("Device"):
            raise RuntimeError("尚未选择虚拟声卡")
        keys, _labels = voice_media.parse_shortcut(settings["RecordingHotkey"])
        if str(job.get("Mode") or "tts").lower() == "cover":
            _verify_cover(audio, str(job.get("Sha256") or ""), int(job.get("Size") or 0))
        else:
            key = voice_media.load_key(voice_media.key_file(root, settings["Provider"]))
            instructions = job.get("Instructions")
            if not isinstance(instructions, str) or len(instructions) > 8000:
                instructions = settings.get("Instructions", "")
            metrics = voice_media.synthesize(
                settings,
                key,
                str(job.get("Text") or ""),
                str(audio),
                instructions,
                min(90, max(5, float(settings.get("SynthTimeoutSec") or 85))),
            )
        voice_media.validate_wave(audio)
        Path(str(path) + ".ready").write_text("ready", encoding="utf-8")
        deadline = time.monotonic() + 25
        while not Path(str(path) + ".go").exists():
            if Path(str(path) + ".cancel").exists() or voice_media.load_settings(root).get("Enabled") is not True:
                raise RuntimeError("语音发送已取消或实验开关已关闭")
            if time.monotonic() > deadline:
                raise RuntimeError("桥接没有确认目标会话")
            time.sleep(0.1)
        target = json.loads(Path(str(path) + ".go").read_text(encoding="utf-8-sig"))
        if voice_media.load_settings(root).get("Enabled") is not True:
            raise RuntimeError("自动语音已关闭")
        hwnd = int(job.get("Hwnd") or 0)
        if target.get('Background') is True:
            import bg_media

            def cancelled():
                return (Path(str(path) + ".cancel").exists()
                        or voice_media.load_settings(root).get("Enabled") is not True)

            def play(check):
                voice_media.play_audio(str(audio), settings["Device"], check, cancelled)

            with bg_media.session(hwnd, target['Unhide']) as sender:
                info = bg_media.bg.read_ui(hwnd)
                if (sender.original_fg != target['Foreground'] or info['ctrl'].ProcessId != target['Pid']
                        or not target['Chat'] or bg_media.exact_chat(info) != target['Chat']
                        or not bg_media.bg._is_blank(info['value']) or cancelled()):
                    raise RuntimeError('后台语音目标或窗口已变更')
                start = bg_media.button(info, '发语音')
                bg_media.check_window(sender)
                recording = True
                bg_media.record(sender, target['Chat'], start, play, cancelled)
                time.sleep(.4)
            _write_result(Path(str(path) + ".result"), {
                "Status": "sent_unconfirmed",
                **{k: metrics.get(k) for k in ("RequestMs", "HeadersMs", "HttpStatus")},
            })
            return 0
        user32.ShowWindow(hwnd, 9)
        user32.SetForegroundWindow(hwnd)
        time.sleep(0.2)
        chat = _capture(hwnd, settings["RecordingHotkey"])
        if chat != str(target.get("Chat") or ""):
            raise RuntimeError("目标窗口或会话校验失败")
        deadline = time.monotonic() + 5
        while _shortcut_pressed(keys):
            if time.monotonic() > deadline:
                raise RuntimeError("请松开录音快捷键")
            time.sleep(0.03)
        _check_target(hwnd, chat)
        recording = True
        for key in keys:
            _key(key, False)
            held.append(key)
        time.sleep(0.5)
        voice_media.play_audio(
            str(audio),
            settings["Device"],
            lambda: _check_target(hwnd, chat),
            lambda: Path(str(path) + ".cancel").exists()
            or voice_media.load_settings(root).get("Enabled") is not True,
        )
        time.sleep(0.35)
        _check_target(hwnd, chat)
        _write_result(
            Path(str(path) + ".result"),
            {
                "Status": "sent_unconfirmed",
                "RequestMs": metrics.get("RequestMs"),
                "HeadersMs": metrics.get("HeadersMs"),
                "HttpStatus": metrics.get("HttpStatus"),
            },
        )
        return 0
    except Exception as exc:
        kind = (
            "timeout"
            if isinstance(exc, TimeoutError)
            else "http"
            if "HTTP" in str(exc)
            else "network"
            if "Connection" in str(exc) or "timed out" in str(exc)
            else "local"
        )
        _write_result(
            Path(str(path) + ".result"),
            {
                "Status": "uncertain" if recording else "failed",
                "Error": str(exc),
                "ErrorKind": kind,
                "RequestMs": metrics.get("RequestMs"),
                "HeadersMs": metrics.get("HeadersMs"),
                "HttpStatus": metrics.get("HttpStatus"),
            },
        )
        return 3 if recording else 2
    finally:
        if held:
            if not Path(str(path) + ".result").exists():
                user32.SendMessageTimeoutW(
                    wintypes.HWND(int(json.loads(path.read_text(encoding="utf-8-sig")).get("Hwnd") or 0)),
                    0x0100,
                    wintypes.WPARAM(0x1B),
                    wintypes.LPARAM(0),
                    2,
                    300,
                    None,
                )
            for key in reversed(held):
                try:
                    _key(key, True)
                except Exception:
                    pass
        try:
            audio.unlink()
        except OSError:
            pass


def main() -> int:
    if len(sys.argv) != 3:
        return 2
    return run(str(Path(sys.argv[1]).resolve()), sys.argv[2])


if __name__ == "__main__":
    raise SystemExit(main())
