"""JSON over stdin/stdout for the Flutter desktop. Credentials never enter argv or logs."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path


def _text(request, name):
    value = request.get(name)
    return value.strip() if isinstance(value, str) else ""


def _progress(job, message):
    print(json.dumps({"testId": job, "progress": message}, ensure_ascii=False), flush=True)


def run(request):
    from bridge import voice_media

    from . import voice_settings as voice
    from . import voice_tests

    action = request.get("action")
    key = _text(request, "key")
    if action == "load":
        devices, error = voice.endpoints()
        settings = voice.load_settings()
        settings["Device"] = voice.DEVICE if devices else ""
        return dict(
            ok=True,
            settings=settings,
            devices=devices,
            deviceError=error,
            providers=voice_media.provider_rows("", has_key=lambda name: bool(voice.load_key(name))),
        )
    if action in ("save", "disable"):
        settings = (
            voice.disable() if action == "disable" else voice.save_settings(request.get("settings"), key)
        )
        if not settings["Enabled"]:
            voice_tests.cancel_all()
        return dict(ok=True, settings=settings)
    if action in ("check-key", "models", "voices"):
        name = _text(request, "provider")
        voice_media.provider(name)
        if name == voice_media.LOCAL_PROVIDER:
            raise ValueError("本机语音无需密钥，请直接填写本机模型和音色 ID")
        key = key or voice.load_key(name)
        if action == "check-key":
            ok, message = voice_media.check_key(name, key)
            return dict(ok=ok, message=message, error=None if ok else message)
        return dict(
            ok=True,
            choices=voice_media.catalog(
                name, key, action == "voices", _text(request, "search"), _text(request, "model")
            ),
        )
    if action == "preview":
        settings = voice_media.normalize_settings(request.get("settings"))
        if settings["Provider"] not in (voice_media.LOCAL_PROVIDER, "volcengine"):
            raise ValueError("请选择火山引擎或本机语音")
        text = _text(request, "text")
        if not 1 <= len(text) <= 200:
            raise ValueError("试听文本应为 1～200 字")
        with tempfile.TemporaryDirectory(prefix="whale-preview-") as directory:
            file = Path(directory) / "preview.wav"
            duration = voice.synthesize(settings, text, file, key=key, instructions="")
            try:
                subprocess.run(
                    ["paplay", str(file)],
                    timeout=duration + 6,
                    check=True,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except (OSError, subprocess.SubprocessError):
                raise ValueError("试听播放失败，请检查 pulseaudio-utils 和当前用户的音频服务") from None
        return dict(ok=True, message="试听完成，未发送微信消息")
    if action == "test":
        return dict(ok=True, message=voice_tests.submit(_progress if request.get("progress") else None))
    if action == "cancel-test":
        voice_tests.cancel(_text(request, "testId"))
        return dict(ok=True)
    raise ValueError("未知语音操作")


def main():
    try:
        raw = sys.stdin.buffer.read(1024 * 1024 + 1)
        request = json.loads(raw) if len(raw) <= 1024 * 1024 else None
        if not isinstance(request, dict):
            raise ValueError("无效的语音请求")
        result = run(request)
    except ImportError:
        result = dict(ok=False, error="语音模块缺少依赖，请安装 python3-requests 和 python3-cryptography")
    except (ValueError, RuntimeError) as exc:
        # Only expose application validation messages. Never relay a network exception or key.
        message = str(exc) if type(exc) in (ValueError, RuntimeError) else ""
        if not message or len(message) > 180 or not any("\u4e00" <= c <= "\u9fff" for c in message):
            message = "语音参数或服务响应无效，请检查配置"
        result = dict(ok=False, error=message)
    except Exception:
        result = dict(ok=False, error="语音操作失败，请检查服务连接、文件权限和音频设备")
    print(json.dumps(result, ensure_ascii=False, allow_nan=False), flush=True)
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
