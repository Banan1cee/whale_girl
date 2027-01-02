"""One-shot desktop voice tests. Only the running bridge may consume a request."""

from __future__ import annotations

import os
import re
import time
import uuid

from .paths import bridge_ready_file, runtime_home
from .state_store import read_json, secure_dir, write_json

TEXT = "哈喽哈喽，可以听见我说话么"
_JOB = re.compile(r"[a-f0-9]{32}")
_CLAIM_LIMIT = 30
_SEND_LIMIT = 135


def _directory():
    return runtime_home() / "voice-tests"


def _valid_id(value):
    return isinstance(value, str) and _JOB.fullmatch(value)


def cancel(job):
    if not _valid_id(job):
        raise ValueError("无效的测试编号")
    path = _directory() / job
    if path.with_suffix(".request").exists() or path.with_suffix(".active").exists():
        write_json(path.with_suffix(".cancel"), True)


def cancel_all():
    for suffix in (".request", ".active"):
        for file in _directory().glob("*" + suffix):
            if _valid_id(file.stem):
                cancel(file.stem)


def _ready():
    status = read_json(bridge_ready_file(), {})
    if not isinstance(status, dict):
        return {}
    return status


def submit(progress=None):
    from bridge.voice_media import LOCAL_PROVIDER

    from .voice_settings import load_settings

    settings = load_settings()
    if settings["Provider"] == LOCAL_PROVIDER:
        raise ValueError("本机语音请使用本地试听")
    if not settings["Enabled"]:
        raise ValueError("请先开启并保存语音发送")
    status = _ready()
    pid = status.get("pid")
    if (
        status.get("state") != "running"
        or status.get("bridgeReady") is not True
        or type(pid) is not int
        or pid <= 0
        or not isinstance(status.get("at"), (float, int))
        or not 0 <= time.time() - status["at"] <= _CLAIM_LIMIT
    ):
        raise ValueError("请先启动微信桥接并完成登录")
    if status.get("sendEnabled") is not True:
        raise ValueError("请先在微信桥接中允许 Linux 自动发送")
    if status.get("database") is not True or status.get("atspi") is not True:
        raise ValueError("请在诊断中检查微信消息回读和无障碍权限")
    if status.get("controlAutoAllowed") is not True:
        raise ValueError("自动操作已暂停，请先结束人工接管，再到微信桥接点击「检查并恢复自动发送」")
    now = time.time()
    folder = secure_dir(_directory())
    for file in folder.iterdir():
        if _valid_id(file.stem) and file.suffix in {".request", ".active", ".cancel", ".result", ".stage"}:
            try:
                if now - file.stat().st_mtime > 600:
                    file.unlink()
            except OSError:
                pass
    path = folder / uuid.uuid4().hex
    write_json(path.with_suffix(".request"), dict(pid=pid, created=now, provider=settings["Provider"]))
    last = ""
    start = time.monotonic()
    try:
        while True:
            result = read_json(path.with_suffix(".result"))
            if isinstance(result, dict):
                if result.get("status") == "confirmed":
                    return "测试语音已发送到文件传输助手并通过回读确认"
                if result.get("status") == "uncertain":
                    raise ValueError("语音已尝试提交，未能确认结果，请检查文件传输助手，避免重复发送")
                if result.get("status") == "cancelled":
                    raise ValueError("测试已取消或当前设置已更改")
                raise ValueError("测试未发送，请检查服务密钥、录音通道、账号和文件传输助手会话")
            stage = read_json(path.with_suffix(".stage"), "等待微信桥接接收测试")
            if progress and stage != last:
                progress(path.name, stage)
                last = stage
            if _ready().get("pid") != pid or time.monotonic() - start >= _SEND_LIMIT:
                raise ValueError("测试已超时或桥接已退出，请先检查文件传输助手，避免重复发送")
            if time.monotonic() - start > _CLAIM_LIMIT and path.with_suffix(".request").exists():
                raise ValueError("微信桥接未接收测试，请检查桥接状态")
            time.sleep(0.2)
    finally:
        cancel(path.name)
        path.with_suffix(".request").unlink(missing_ok=True)
        if not path.with_suffix(".active").exists():
            for ext in (".result", ".cancel", ".stage"):
                path.with_suffix(ext).unlink(missing_ok=True)


def poll(deliver):
    """Claim once, even if the bridge exits after submitting the recording."""
    for file in _directory().glob("*.request"):
        if not _valid_id(file.stem):
            continue
        active = file.with_suffix(".active")
        try:
            file.rename(active)
        except OSError:
            continue
        result = "cancelled"
        try:
            request = read_json(active, {})
            if not isinstance(request, dict):
                continue
            created = request.get("created")
            if (
                request.get("pid") != os.getpid()
                or type(created) not in (int, float)
                or not 0 <= time.time() - created <= _CLAIM_LIMIT
            ):
                continue

            def allowed():
                return (
                    0 <= time.time() - created < _SEND_LIMIT - 4
                    and active.is_file()
                    and not file.with_suffix(".cancel").exists()
                )

            if allowed():
                result = deliver(
                    request.get("provider"),
                    allowed,
                    lambda message: write_json(file.with_suffix(".stage"), message),
                )
                if result not in ("confirmed", "uncertain") and not allowed():
                    result = "cancelled"
        except Exception:
            result = "failed"
        finally:
            active.unlink(missing_ok=True)
            write_json(file.with_suffix(".result"), {"status": result})
        return
