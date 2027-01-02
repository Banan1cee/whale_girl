"""Linux storage, synthesis and private PulseAudio endpoint for the desktop voice host."""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
from pathlib import Path

from bridge import voice_media
from bridge.voice_policy import synth_timeout

from .paths import config_home, data_home
from .state_store import atomic_write_text, read_json, secure_dir, write_json

DEVICE = "pulse:private"


def endpoints():
    missing = [tool for tool in ("pactl", "paplay", "ffprobe") if not shutil.which(tool)]
    if missing:
        return [], "缺少 " + "、".join(missing) + "，请安装 pulseaudio-utils 和 ffmpeg"
    try:
        if not subprocess.run(
            ["pactl", "info"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
            timeout=4,
        ).returncode:
            return [{"id": DEVICE, "name": "独立录音通道（PulseAudio / PipeWire）"}], ""
    except (OSError, subprocess.TimeoutExpired):
        pass
    return [], "无法连接当前用户的 PulseAudio 或 PipeWire 音频服务"


def _protector(create):
    from cryptography.fernet import Fernet

    path = config_home() / "voice-secret.key"
    if create:
        secure_dir(path.parent)
        try:
            descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        except FileExistsError:
            pass
        else:
            with os.fdopen(descriptor, "wb") as target:
                target.write(Fernet.generate_key())
                target.flush()
                os.fsync(target.fileno())
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError("语音密钥文件需由当前用户独占，请检查文件权限")
        return Fernet(source.read(64))


def _key_path(name):
    voice_media.provider(name)
    if name == voice_media.LOCAL_PROVIDER:
        raise ValueError("本机语音无需密钥")
    return data_home() / "voice" / (name + ".enc")


def load_key(name):
    path = _key_path(name)
    if not path.is_file():
        return ""
    try:
        return _protector(False).decrypt(path.read_bytes()).decode("utf-8")
    except Exception:
        # 不向前端传递密文、路径、库错误或原始凭据。禁止回退到其他厂商的密钥。
        return ""


def load_settings():
    raw = read_json(data_home() / "voice-send.json", {})
    try:
        value = voice_media.normalize_settings(raw)
    except (ValueError, TypeError, OverflowError):
        value = voice_media.normalize_settings({})
    value["SynthTimeoutSec"] = synth_timeout(value)
    return value


def save_settings(raw, key=""):
    value = voice_media.prepare_settings(
        raw,
        key,
        existing=load_settings(),
        use_hotkey=False,
        resolve_output=lambda device: voice_media.resolve_device(device, endpoints()[0]),
        has_key=lambda name: bool(load_key(name)),
    )
    if key.strip():
        path = _key_path(value["Provider"])
        token = _protector(True).encrypt(key.strip().encode("utf-8"))
        atomic_write_text(path, token.decode("ascii"))
    write_json(data_home() / "voice-send.json", value)
    return value


def disable():
    # 即使声卡已拔掉或旧配置的其他字段失效，也必须可以关闭。
    value = load_settings()
    value["Enabled"] = False
    write_json(data_home() / "voice-send.json", value)
    return value


def synthesize(settings, text, path: Path, *, key="", instructions=None, limit=90):
    local = settings["Provider"] == voice_media.LOCAL_PROVIDER
    if local:
        instructions, key = "", ""
    else:
        key = key or load_key(settings["Provider"])
        if not key:
            raise ValueError("请先配置当前厂商的 Key")
        if not isinstance(instructions, str) or len(instructions) > 8000:
            instructions = settings.get("Instructions", "")
    voice_media.synthesize(
        settings, key, text, str(path), instructions, timeout=min(limit, synth_timeout(settings))
    )
    return voice_media.validate_wave(path)
