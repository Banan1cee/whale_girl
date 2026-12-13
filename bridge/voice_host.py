"""JSON adapter used by the Flutter launcher for voice settings and checks."""
from __future__ import annotations

import json
import sys
import time
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import voice_media


def _text(body: dict, key: str) -> str:
    value = body.get(key, "")
    return "" if value is None else str(value)


def _test(root: str) -> str:
    if voice_media.load_settings(root).get("Enabled") is not True:
        raise RuntimeError("请先打开语音发送实验开关")
    directory = Path(root) / "data" / "voice-send-tests"
    directory.mkdir(parents=True, exist_ok=True)
    stem = uuid.uuid4().hex
    path = directory / stem
    complete = False
    started = time.monotonic()
    try:
        (path.with_suffix(".tmp")).write_text(
            json.dumps({"CreatedAt": int(time.time() * 1000)}), encoding="utf-8"
        )
        path.with_suffix(".tmp").replace(path.with_suffix(".json"))
        while True:
            if voice_media.load_settings(root).get("Enabled") is not True:
                raise RuntimeError("语音发送已关闭")
            result_file = path.with_suffix(".result")
            if result_file.exists():
                complete = True
                result = json.loads(result_file.read_text(encoding="utf-8-sig"))
                status = result.get("Status")
                error = result.get("Error", "")
                if status == "sent_unconfirmed":
                    return "测试录音和发送操作已完成，请到文件传输助手试听（尚未确认微信送达）"
                if status == "uncertain":
                    return "测试发送结果未确认，请检查文件传输助手；不会自动重发。" + str(error)
                return "测试发送失败：" + str(error)
            if not path.with_suffix(".claimed").exists() and time.monotonic() - started > 8:
                raise RuntimeError("桥接未接收测试，请启动或重启桥接后再试")
            if time.monotonic() - started > 200:
                raise RuntimeError("测试超时，已请求取消；请检查文件传输助手，不会自动重发")
            time.sleep(0.1)
    finally:
        if not complete:
            try:
                path.with_suffix(".cancel").write_text("cancelled", encoding="utf-8")
            except OSError:
                pass
        suffixes = (
            (".json", ".tmp", ".claimed", ".result", ".cancel")
            if complete
            else (".json", ".tmp")
        )
        for suffix in suffixes:
            try:
                path.with_suffix(suffix).unlink()
            except OSError:
                pass


def run(root: str, request: dict) -> object:
    action = str(request.get("action") or "")
    if action == "load":
        return {
            "ok": True,
            "settings": voice_media.load_settings(root),
            "devices": voice_media.list_audio_devices(),
            "providers": voice_media.provider_rows(root),
        }
    if action == "save":
        voice_media.save_settings(root, request.get("settings"), _text(request, "key"))
        return {"ok": True}
    if action in ("check-key", "models", "voices"):
        provider_id = _text(request, "provider")
        key = _text(request, "key") or voice_media.load_key(
            voice_media.key_file(root, provider_id)
        )
        if action == "check-key":
            available, message = voice_media.check_key(provider_id, key)
            return {
                "ok": available,
                "message": message,
                "error": None if available else message,
            }
        return {
            "ok": True,
            "choices": voice_media.catalog(
                provider_id,
                key,
                action == "voices",
                _text(request, "search"),
                _text(request, "model"),
            ),
        }
    if action == "test":
        return {"ok": True, "message": _test(root)}
    raise ValueError("未知语音操作")


def main() -> int:
    try:
        sys.stdin.reconfigure(encoding="utf-8")
        sys.stdout.reconfigure(encoding="utf-8")
        root = str(Path(sys.argv[1]).resolve())
        request = json.loads(sys.stdin.read())
        output = run(root, request if isinstance(request, dict) else {})
        sys.stdout.write(json.dumps(output, ensure_ascii=False))
        return 0
    except Exception as exc:
        sys.stdout.write(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
