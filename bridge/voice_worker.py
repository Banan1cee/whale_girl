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

# 单独的语音进程没有窗口消息循环。先指定 COM 多线程模式，否则 UIA 加载的
# comtypes 默认使用 STA，WinRT 的播放结束回调可能一直得不到分发。
if __name__ == "__main__":
    sys.coinit_flags = 0  # COINIT_MULTITHREADED

sys.path.insert(0, str(Path(__file__).resolve().parent))
import voice_media


user32 = ctypes.windll.user32 if sys.platform == "win32" else None
ULONG_PTR = ctypes.c_ulonglong if ctypes.sizeof(ctypes.c_void_p) == 8 else ctypes.c_ulong


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


# Win32 校验完整 INPUT 的大小，即使只发送键盘事件也必须包含联合体中最大的成员。
class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG), ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD), ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD), ("dwExtraInfo", ULONG_PTR),
    ]


class INPUT_UNION(ctypes.Union):
    _fields_ = [("ki", KEYBDINPUT), ("mi", MOUSEINPUT)]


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
    # 右 Alt 的按下和松开都要带扩展键标记，否则微信可能识别成左 Alt。
    if vk == voice_media.RIGHT_ALT:
        flags |= 0x0001  # KEYEVENTF_EXTENDEDKEY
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


_last_target_check_at = 0.0
_RECORDING_SENTINEL = "__WHALE_VOICE_RECORDING__"


def _chat_matches(observed: str, expected: str) -> bool:
    if observed == expected:
        return True
    stripped = re.sub(r"\s*[(（]\d+[)）]$", "", str(observed or "")).strip()
    return bool(stripped) and stripped == expected


def _try_chat_name(hwnd: int) -> tuple[str, int]:
    _auto, root = _uia_root(hwnd)
    node_count = 0
    scanned = False
    title_name = ""
    has_record_view = False
    try:
        import uia_tree
        for _lvl, node in uia_tree.descendants(
            root, deadline=time.monotonic() + 2.5, max_nodes=1200, max_depth=30
        ):
            node_count += 1
            if uia_tree.is_chat_input(node) and str(node.Name or "").strip():
                return _clean_chat_name(node.Name), node_count
            if not title_name and uia_tree.control_id_matches(node, "current_chat_name_label"):
                try:
                    if not node.IsOffscreen and str(node.Name or "").strip():
                        title_name = str(node.Name).strip()
                except Exception:
                    pass
            if getattr(node, "ClassName", "") == "mmui::ChatVoiceRecordView":
                has_record_view = True
        scanned = True
    except Exception:
        pass
    if title_name:
        return title_name, node_count
    if has_record_view:
        return _RECORDING_SENTINEL, node_count
    if scanned and node_count <= 2:
        return "", 0
    field = root.Control(searchDepth=30, AutomationId="chat_input_field")
    if field.Exists(0.3) and str(field.Name or "").strip():
        return _clean_chat_name(field.Name), max(node_count, 1)
    return "", node_count


def _chat_name(hwnd: int) -> str:
    name, _node_count = _try_chat_name(hwnd)
    if not name:
        raise RuntimeError("无法确认当前微信会话")
    return name


def _is_whole_text_version(hwnd: int) -> bool:
    try:
        import bg_sender
        import uia_tree
        return bg_sender._running_wechat_version(hwnd) in uia_tree.WHOLE_TEXT_VERSIONS
    except Exception:
        return False


def _has_recording_button(hwnd: int, shortcut: str) -> bool:
    _auto, root = _uia_root(hwnd)
    try:
        import uia_tree
        seen = 0
        for _lvl, control in uia_tree.descendants(
            root, deadline=time.monotonic() + 3.0, max_nodes=1600, max_depth=35
        ):
            seen += 1
            if control.ControlTypeName == "ButtonControl" and voice_media.shortcut_matches_button(
                control.Name, shortcut
            ):
                return True
        if seen > 0:
            return False
    except Exception:
        pass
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


def _bring_to_foreground(hwnd: int) -> None:
    if int(user32.GetForegroundWindow()) == hwnd:
        return
    for attempt in range(3):
        if user32.IsIconic(hwnd):
            user32.ShowWindow(hwnd, 9)  # SW_RESTORE
        elif not user32.IsWindowVisible(hwnd):
            user32.ShowWindow(hwnd, 5)  # SW_SHOW
        if attempt > 0:
            try:
                _key(0x12, False)  # VK_MENU 解锁 Windows 前台锁
                _key(0x12, True)
            except Exception:
                pass
            time.sleep(0.04)
        user32.SetForegroundWindow(hwnd)
        time.sleep(0.08 if attempt == 0 else 0.1)
        if int(user32.GetForegroundWindow()) == hwnd:
            time.sleep(0.15)
            return
        try:
            user32.SwitchToThisWindow(hwnd, True)
        except Exception:
            pass
        time.sleep(0.1)
        if int(user32.GetForegroundWindow()) == hwnd:
            time.sleep(0.15)
            return


def _capture(hwnd: int, shortcut: str) -> str:
    foreground = int(user32.GetForegroundWindow())
    if foreground != hwnd:
        raise RuntimeError("请保持微信目标聊天在前台")
    chat, node_count = _try_chat_name(hwnd)
    if not chat and node_count == 0 and int(user32.GetForegroundWindow()) == hwnd:
        try:
            import uia_boot
            uia_boot.ensure(prefer_hwnd=hwnd, strict=True, wake=False)
        except Exception:
            pass
        chat, _node_count = _try_chat_name(hwnd)
    if not chat or chat == _RECORDING_SENTINEL:
        raise RuntimeError("无法确认当前微信会话")
    if not _has_recording_button(hwnd, shortcut):
        raise RuntimeError(
            "微信的发语音快捷键与配置不一致，请在两边设置为 "
            + voice_media.shortcut_label(shortcut)
        )
    return chat


def _check_target(hwnd: int, chat: str, *, force: bool = False) -> None:
    global _last_target_check_at
    if int(user32.GetForegroundWindow()) != hwnd:
        raise RuntimeError("前台窗口已变化，取消本次录音")
    now = time.monotonic()
    if not force and (now - _last_target_check_at) < 0.5:
        return
    _last_target_check_at = now
    current, node_count = _try_chat_name(hwnd)
    if int(user32.GetForegroundWindow()) != hwnd:
        raise RuntimeError("前台窗口已变化，取消本次录音")
    if current == _RECORDING_SENTINEL:
        return
    if current:
        if _chat_matches(current, chat):
            return
        raise RuntimeError("当前会话已变化，取消本次录音")
    if _is_whole_text_version(hwnd):
        return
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
    releasing = False
    held: list[int] = []
    metrics: dict = {}
    started = time.monotonic()
    stage = "任务准备"
    cancel_path = Path(str(path) + ".cancel")

    def cancelled():
        return cancel_path.exists() or voice_media.load_settings(root).get("Enabled") is not True

    try:
        with open(str(path) + ".claimed", "x", encoding="utf-8"):
            pass
        if time.time() - path.stat().st_mtime > 180:
            raise RuntimeError("任务已过期")
        job = json.loads(path.read_text(encoding="utf-8-sig"))
        if cancel_path.exists():
            raise RuntimeError("语音任务已取消")
        settings = voice_media.load_settings(root)
        if settings.get("Enabled") is not True:
            raise RuntimeError("自动语音未启用")
        stage = "虚拟声卡"
        settings["Device"] = voice_media.require_device(settings.get("Device", ""))
        stage = "录音快捷键"
        keys, _labels = voice_media.parse_shortcut(settings["RecordingHotkey"])
        stage = "语音合成"
        if str(job.get("Mode") or "tts").lower() == "cover":
            _verify_cover(audio, str(job.get("Sha256") or ""), int(job.get("Size") or 0))
        else:
            local = settings["Provider"] == voice_media.LOCAL_PROVIDER
            # 只有文件传输助手试发任务自带合成预算。排队期间用户可能已切到本机服务。
            if local and "SynthTimeoutSec" in job:
                raise ValueError("本机语音请在电脑上使用本地试听")
            key = "" if local else voice_media.load_key(voice_media.key_file(root, settings["Provider"]))
            timeout = min(90, max(5, float(settings.get("SynthTimeoutSec") or 85)),
                          max(5, float(job.get("SynthTimeoutSec") or 90)))
            instructions = job.get("Instructions")
            if not isinstance(instructions, str) or len(instructions) > 8000:
                instructions = settings.get("Instructions", "")
            if local:
                instructions = ""
            metrics = voice_media.synthesize(
                settings,
                key,
                str(job.get("Text") or ""),
                str(audio),
                instructions,
                timeout,
            )
        voice_media.validate_wave(audio)
        stage = "微信会话校验"
        Path(str(path) + ".ready").write_text("ready", encoding="utf-8")
        deadline = time.monotonic() + 25
        while not Path(str(path) + ".go").exists():
            if cancelled():
                raise RuntimeError("语音发送已取消或实验开关已关闭")
            if time.monotonic() > deadline:
                raise RuntimeError("桥接没有确认目标会话")
            time.sleep(0.1)
        target = json.loads(Path(str(path) + ".go").read_text(encoding="utf-8-sig"))
        # .go 和 .cancel 可能同时到达，切换窗口前再检查一次。
        if cancelled():
            raise RuntimeError("语音发送已取消或实验开关已关闭")
        hwnd = int(job.get("Hwnd") or 0)
        _bring_to_foreground(hwnd)
        stage = "微信录音按钮与快捷键"
        chat = _capture(hwnd, settings["RecordingHotkey"])
        if chat != str(target.get("Chat") or ""):
            raise RuntimeError("目标窗口或会话校验失败")
        deadline = time.monotonic() + 5
        while _shortcut_pressed(keys):
            if cancelled():
                raise RuntimeError("语音发送已取消")
            if time.monotonic() > deadline:
                raise RuntimeError("请松开录音快捷键")
            time.sleep(0.03)
        _check_target(hwnd, chat, force=True)
        if cancelled():
            raise RuntimeError("语音发送已取消")
        for key in keys:
            _key(key, False)
            held.append(key)
        recording = True
        time.sleep(0.5)
        stage = "声卡播放"
        voice_media.play_audio(
            str(audio),
            settings["Device"],
            lambda: _check_target(hwnd, chat),
            cancelled,
        )
        time.sleep(0.35)
        _check_target(hwnd, chat, force=True)
        if cancelled():
            raise RuntimeError("录音已取消")
        # 微信松键才会提交。松键失败时维持结果未知，只清理还按着的键。
        stage = "松开录音快捷键"
        releasing = True
        while held:
            _key(held[-1], True)
            held.pop()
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
        timed_out = isinstance(exc, TimeoutError) or "timed out" in str(exc).lower()
        kind = (
            "timeout"
            if timed_out
            else "http"
            if "HTTP" in str(exc)
            else "network"
            if "Connection" in str(exc)
            else "local"
        )
        _write_result(
            Path(str(path) + ".result"),
            {
                "Status": "uncertain" if recording else "failed",
                "Error": f"{stage}超时，请稍后再试" if timed_out else f"{stage}：{exc}",
                "ErrorKind": kind,
                "RequestMs": metrics.get("RequestMs"),
                "HeadersMs": metrics.get("HeadersMs"),
                "HttpStatus": metrics.get("HttpStatus"),
            },
        )
        return 3 if recording else 2
    finally:
        if held:
            # 失败也有 .result，不能据此认定录音完成。只对刚才验证过的窗口取消。
            if recording and not releasing and hwnd:
                try:
                    user32.SendMessageTimeoutW(
                        wintypes.HWND(hwnd), 0x0100, wintypes.WPARAM(0x1B),
                        wintypes.LPARAM(0), 2, 300, None,
                    )
                except OSError:
                    pass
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
    # 桥接、试发和翻唱沿用 4.3 的调用约定，只传任务文件。
    # 从程序位置确定安装目录，不能从任务路径反推，也不依赖启动时的工作目录。
    if len(sys.argv) == 2:
        return run(str(Path(__file__).resolve().parent.parent), sys.argv[1])
    if len(sys.argv) == 3:
        return run(str(Path(sys.argv[1]).resolve()), sys.argv[2])
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
