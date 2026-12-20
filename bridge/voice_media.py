"""Windows voice settings, synthesis, device and playback helpers without .NET."""
from __future__ import annotations

import asyncio
import copy
import io
import json
import math
import os
import re
import time
import threading
import uuid
import wave
from pathlib import Path
from typing import Any, Callable

import requests


BREEZE_BASE = "https://api.breeze.blue/v1"
BREEZE_DEFAULT_MODEL = "breeze-tts-2"
BREEZE_DEFAULT_VOICE = "voc_u3nxkd5578wc"
MINIMAX_DEFAULT_VOICE = "qiaopi_mengmei"
COSY_MODEL = "FunAudioLLM/CosyVoice2-0.5B"
MOSS_MODEL = "fnlp/MOSS-TTSD-v0.5"
DEEPSEEK_MODEL = "deepseek-tts"
DEEPSEEK_DEFAULT_VOICE = "stella"

PROVIDERS = {
    "breezeblue": {
        "name": "BreezeBlue",
        "base": BREEZE_BASE,
        "key_url": "https://breezeblue.ai/zh/app/developer/api-keys",
        "model": BREEZE_DEFAULT_MODEL,
        "voice": BREEZE_DEFAULT_VOICE,
    },
    "minimax": {
        "name": "MiniMax",
        "base": "https://api.minimax.cn/v1",
        "key_url": "https://platform.minimax.cn/console/keys",
        "model": "speech-2.8-turbo",
        "voice": MINIMAX_DEFAULT_VOICE,
    },
    "siliconflow": {
        "name": "硅基流动 SiliconFlow",
        "base": "https://api.siliconflow.cn/v1",
        "key_url": "https://cloud.siliconflow.cn/account/ak",
        "model": COSY_MODEL,
        "voice": COSY_MODEL + ":claire",
    },
    "deepseek": {
        "name": "DeepSeek",
        "base": "https://api.deepseek.com",
        "key_url": "https://platform.deepseek.com/api_keys",
        "model": DEEPSEEK_MODEL,
        "voice": DEEPSEEK_DEFAULT_VOICE,
    },
}

DEFAULT_SETTINGS = {
    "Enabled": False,
    "Probability": 25,
    "Groups": True,
    "Private": True,
    "Provider": "breezeblue",
    "Address": BREEZE_BASE,
    "Model": BREEZE_DEFAULT_MODEL,
    "Voice": BREEZE_DEFAULT_VOICE,
    "Profiles": {},
    "Device": "",
    "Instructions": "",
    "RecordingHotkey": "Ctrl+Alt",
    "SynthTimeoutSec": 85,
}


def provider(value: str) -> dict[str, str]:
    item = PROVIDERS.get(str(value or "").strip())
    if not item:
        raise ValueError("不支持的语音厂商，请重新选择")
    return item


def key_file(root: str | os.PathLike[str], provider_id: str) -> Path:
    provider(provider_id)
    name = "voice-send-breeze.key" if provider_id == "breezeblue" else f"voice-send-{provider_id}.key"
    return Path(root) / "data" / name


def provider_rows(root: str, *, catalogs: bool = False) -> list[dict[str, Any]]:
    rows = []
    for provider_id, item in PROVIDERS.items():
        rows.append(
            {
                "Id": provider_id,
                "Name": item["name"],
                "KeyUrl": item["key_url"],
                "defaults": {"Model": item["model"], "Voice": item["voice"], "Instructions": ""},
                "hasKey": bool(load_key(key_file(root, provider_id))),
                **({
                    "models": provider_choices(provider_id, [], "", False),
                    "voices": provider_choices(provider_id, [], "", True),
                } if catalogs else {}),
            }
        )
    return rows


def load_key(path: str | os.PathLike[str]) -> str:
    file = Path(path)
    if not file.is_file():
        return ""
    try:
        import win32crypt

        _description, data = win32crypt.CryptUnprotectData(
            file.read_bytes(), None, None, None, 0
        )
        return data.decode("utf-8")
    except Exception:
        return ""


def save_key(path: str | os.PathLike[str], value: str) -> None:
    if not str(value or "").strip():
        return
    import win32crypt

    file = Path(path)
    file.parent.mkdir(parents=True, exist_ok=True)
    protected = win32crypt.CryptProtectData(
        str(value).strip().encode("utf-8"), None, None, None, None, 0
    )
    temporary = file.with_name(file.name + ".tmp")
    temporary.write_bytes(protected)
    os.replace(temporary, file)


def normalize_settings(raw: Any) -> dict[str, Any]:
    source = raw if isinstance(raw, dict) else {}
    value = dict(DEFAULT_SETTINGS)
    for key in value:
        if key in source:
            value[key] = source[key]
    value["Enabled"] = value.get("Enabled") is True
    value["Groups"] = value.get("Groups") is not False
    value["Private"] = value.get("Private") is not False
    try:
        value["Probability"] = float(value.get("Probability", 25))
    except (TypeError, ValueError):
        value["Probability"] = 25
    try:
        value["SynthTimeoutSec"] = float(value.get("SynthTimeoutSec", 85))
    except (TypeError, ValueError):
        value["SynthTimeoutSec"] = 85
    profiles = value.get("Profiles")
    value["Profiles"] = copy.deepcopy(profiles) if isinstance(profiles, dict) else {}
    for key in ("Provider", "Address", "Model", "Voice", "Device", "Instructions", "RecordingHotkey"):
        value[key] = str(value.get(key) or "")
    provider_id = value["Provider"] or "breezeblue"
    provider(provider_id)
    value["Provider"] = provider_id
    if not source.get("Address"):
        value["Address"] = PROVIDERS[provider_id]["base"]
    if not source.get("Model"):
        value["Model"] = PROVIDERS[provider_id]["model"]
    if not source.get("Voice"):
        value["Voice"] = PROVIDERS[provider_id]["voice"]
        if provider_id == "siliconflow":
            value["Voice"] = value["Model"] + ":claire"
    if not value["RecordingHotkey"]:
        value["RecordingHotkey"] = "Ctrl+Alt"
    return value


def load_settings(root: str) -> dict[str, Any]:
    path = Path(root) / "data" / "voice-send.json"
    if not path.is_file():
        return normalize_settings({})
    try:
        settings = normalize_settings(json.loads(path.read_text(encoding="utf-8-sig")))
        # 旧桌面端允许填到 180，读取时按实际合成预算显示，不改写原文件。
        seconds = settings["SynthTimeoutSec"]
        settings["SynthTimeoutSec"] = max(5, min(90, seconds)) if math.isfinite(seconds) else 85
        return settings
    except Exception:
        return normalize_settings({})


def cancel_jobs(root: str) -> None:
    directory = Path(root) / "data" / "voice-send-jobs"
    if not directory.is_dir():
        return
    for file in directory.glob("*.json"):
        if re.fullmatch(r"[a-f0-9]{32}\.json", file.name):
            try:
                Path(str(file) + ".cancel").write_text("cancelled", encoding="utf-8")
            except OSError:
                pass


def save_settings(root: str, raw: Any, new_key: str = "") -> dict[str, Any]:
    value = normalize_settings(raw)
    probability = value["Probability"]
    if not math.isfinite(probability) or probability < 0 or probability > 100:
        raise ValueError("概率必须为 0～100")
    timeout = value["SynthTimeoutSec"]
    if not math.isfinite(timeout) or timeout < 5 or timeout > 90:
        raise ValueError("合成超时必须为 5～90 秒")
    value["RecordingHotkey"] = shortcut_label(value["RecordingHotkey"])
    item = provider(value["Provider"])
    value["Address"] = item["base"]
    if new_key.strip() and any(ch.isspace() for ch in new_key.strip()):
        raise ValueError("语音 Key 不能包含空格或换行")
    if value["Enabled"]:
        value["Device"] = require_device(value["Device"])
        if not str(new_key or "").strip() and not load_key(key_file(root, value["Provider"])):
            raise ValueError("请先配置当前厂商的 Key")
    # 桌面与手机发来的配置不一定带有完整的厂商历史，按模型合并以免切换时覆盖。
    profiles = load_settings(root)["Profiles"]
    for pid, incoming in value["Profiles"].items():
        if isinstance(incoming, dict):
            profiles[pid] = _merge_profile(profiles.get(pid), incoming)
    pid = value["Provider"]
    profiles[pid] = _merge_profile(profiles.get(pid), {
        k: value[k] for k in ("Model", "Voice", "Instructions")
    })
    value["Profiles"] = profiles
    save_key(key_file(root, pid), new_key.strip())
    path = Path(root) / "data" / "voice-send.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + "." + uuid.uuid4().hex + ".tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
    os.replace(temporary, path)
    if not value["Enabled"]:
        cancel_jobs(root)
    saved = load_settings(root)
    if saved != value:
        raise ValueError("语音设置写入后校验不一致，请刷新后重试")
    return saved


def _merge_profile(previous, incoming):
    previous = previous if isinstance(previous, dict) else {}
    merged = {**previous, **incoming}
    voices = {}
    for row in (previous, incoming):
        if isinstance(row.get("ModelVoices"), dict):
            voices.update(row["ModelVoices"])
        if row.get("Model") and row.get("Voice"):
            voices[row["Model"]] = row["Voice"]
    merged["ModelVoices"] = voices
    return merged


def shortcut_label(value: str) -> str:
    keys, labels = parse_shortcut(value)
    if not keys:
        raise ValueError("快捷键不能为空")
    return "+".join(labels)


def parse_shortcut(value: str) -> tuple[list[int], list[str]]:
    text = str(value or "").strip()
    if not text:
        raise ValueError("请填写微信录音快捷键，例如 Ctrl+Alt")
    tokens = [token.strip() for token in text.split("+")]
    if len(tokens) > 4 or any(not token for token in tokens):
        raise ValueError("快捷键格式无效")
    modifiers: set[int] = set()
    main: int | None = None
    main_label = ""
    for token in tokens:
        key = token.upper()
        modifier = {"CTRL": 0x11, "CONTROL": 0x11, "ALT": 0x12, "SHIFT": 0x10}.get(key, 0)
        if modifier:
            if modifier in modifiers:
                raise ValueError("快捷键修饰键不能重复")
            modifiers.add(modifier)
            continue
        if main is not None:
            raise ValueError("只能配置一个普通按键，其他按键须为 Ctrl、Alt、Shift")
        if len(key) == 1 and (key.isdigit() or "A" <= key <= "Z"):
            main = ord(key)
            main_label = key
        elif re.fullmatch(r"F(?:[1-9]|1[0-9]|2[0-4])", key):
            main = 0x70 + int(key[1:]) - 1
            main_label = key
        elif key in ("=", "OEMPLUS"):
            main = 0xBB
            main_label = "="
        elif key == "TAB":
            main = 0x09
            main_label = "Tab"
        else:
            raise ValueError("支持 Ctrl/Alt/Shift、Tab、字母、数字、F1～F24 和 = 号")
    keys: list[int] = []
    labels: list[str] = []
    for code, label in ((0x11, "Ctrl"), (0x12, "Alt"), (0x10, "Shift")):
        if code in modifiers:
            keys.append(code)
            labels.append(label)
    if main is not None:
        keys.append(main)
        labels.append(main_label)
    if not keys:
        raise ValueError("快捷键不能为空")
    return keys, labels


def shortcut_matches_button(text: str, value: str) -> bool:
    if "发语音" not in str(text or ""):
        return False
    match = re.search(r"按住\s*([^()（）]+)", str(text))
    if not match:
        return False
    try:
        return parse_shortcut(match.group(1))[0] == parse_shortcut(value)[0]
    except ValueError:
        return False


def resolve_device(saved: str, devices: list[dict[str, str]]) -> str:
    """只接受精确端点。旧 WPF 保存的是 WinRT 设备路径中间的一整段。"""
    saved = saved.strip().casefold()
    if saved:
        matches = [d for d in devices if d["id"].casefold() == saved]
        if not matches and re.fullmatch(r"\{0\.0\.0\.[0-9a-f]{8}\}\.\{[0-9a-f-]{36}\}", saved):
            matches = [d for d in devices if d["id"].casefold().split("#")[-2:-1] == [saved]]
    else:
        # CABLE In 16ch 和 CABLE Input 是两个端点，不把扬声器当作兜底。
        matches = [d for d in devices if re.fullmatch(
            r"CABLE Input(?:\s*\(VB-Audio Virtual Cable\))?", d["name"].strip(), re.I
        )]
    return matches[0]["id"] if len(matches) == 1 else ""


def require_device(saved: str) -> str:
    selected = resolve_device(saved, list_audio_devices())
    if not selected:
        raise ValueError("所选声卡不可用，请刷新声卡并选择 CABLE Input")
    return selected


def list_audio_devices() -> list[dict[str, str]]:
    from winrt.windows.devices.enumeration import DeviceInformation
    from winrt.windows.media.devices import MediaDevice

    async def enumerate_devices() -> list[dict[str, str]]:
        # 枚举驱动可能挂起，不能拖住整个语音设置页和手机请求。
        collection = await asyncio.wait_for(DeviceInformation.find_all_async_aqs_filter(
            MediaDevice.get_audio_render_selector()
        ), timeout=6)
        return [{"id": item.id, "name": item.name} for item in collection]

    return asyncio.run(enumerate_devices())


def _session() -> requests.Session:
    session = requests.Session()
    session.trust_env = False
    return session


def _headers(provider_id: str, key: str) -> dict[str, str]:
    if not str(key or "").strip():
        raise ValueError("请填写 " + PROVIDERS[provider_id]["name"] + " Key")
    if provider_id == "breezeblue":
        return {"xi-api-key": str(key).strip(), "Content-Type": "application/json"}
    return {"Authorization": "Bearer " + str(key).strip(), "Content-Type": "application/json"}


def _read_response(response: requests.Response, maximum: int) -> bytes:
    total = 0
    chunks: list[bytes] = []
    for chunk in response.iter_content(16384):
        if not chunk:
            continue
        total += len(chunk)
        if total > maximum:
            raise ValueError("语音接口响应过大")
        chunks.append(chunk)
    return b"".join(chunks)


def finalize_wave(data: bytes) -> bytes:
    if len(data) < 44 or data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError("语音接口未返回有效 WAV 音频")
    result = bytearray(data)
    riff = int.from_bytes(result[4:8], "little")
    unknown_riff = riff >= 0xFFFF0000
    if not unknown_riff and riff + 8 > len(result):
        raise ValueError("WAV 音频下载不完整，请重试")
    block_align = 0
    at = 12
    while at + 8 <= len(result):
        length = int.from_bytes(result[at + 4 : at + 8], "little")
        start = at + 8
        end = start + length
        tag = bytes(result[at : at + 4])
        if tag == b"data":
            if block_align <= 0:
                raise ValueError("WAV 缺少有效采样格式")
            if unknown_riff and length >= 0xFFFF0000:
                actual = len(result) - start
                if actual % block_align:
                    raise ValueError("WAV 音频采样不完整")
                result[4:8] = (len(result) - 8).to_bytes(4, "little")
                result[at + 4 : at + 8] = actual.to_bytes(4, "little")
                return bytes(result)
            if unknown_riff or end > len(result) or length % block_align:
                raise ValueError("WAV 音频长度异常或下载不完整")
            return bytes(result)
        if end > len(result):
            raise ValueError("WAV 音频头不完整")
        if tag == b"fmt ":
            if length < 16:
                raise ValueError("WAV 采样格式不完整")
            fmt = int.from_bytes(result[start : start + 2], "little")
            channels = int.from_bytes(result[start + 2 : start + 4], "little")
            rate = int.from_bytes(result[start + 4 : start + 8], "little")
            byte_rate = int.from_bytes(result[start + 8 : start + 12], "little")
            block_align = int.from_bytes(result[start + 12 : start + 14], "little")
            bits = int.from_bytes(result[start + 14 : start + 16], "little")
            if (
                fmt not in (1, 3)
                or not 1 <= channels <= 8
                or not 8000 <= rate <= 192000
                or not 8 <= bits <= 32
                or bits % 8
                or block_align != channels * bits // 8
                or byte_rate != rate * block_align
            ):
                raise ValueError("WAV 采样格式异常或不支持")
        at = end + (length % 2)
    raise ValueError("WAV 没有音频数据")


def validate_wave(path: str | os.PathLike[str]) -> float:
    with wave.open(str(path), "rb") as source:
        seconds = source.getnframes() / max(1, source.getframerate())
        if source.getnframes() <= 0:
            raise ValueError("合成接口返回了空音频或异常音频")
    if seconds < 1:
        raise ValueError(f"合成音频实际只有 {seconds:.2f} 秒，需达到 1 秒才能发送")
    if seconds > 55:
        raise ValueError(f"合成音频实际为 {seconds:.2f} 秒，超过 55 秒发送上限，请缩短回复")
    return seconds


def pad_short_speech(audio: bytes) -> bytes:
    # 短句也能组成有效的微信录音。仅补全已完整下载的 PCM，翻唱原音频仍按原规则校验。
    with wave.open(io.BytesIO(audio), "rb") as src:
        frames, rate = src.getnframes(), src.getframerate()
        if frames >= rate or frames <= 0:
            return audio
        channels, width = src.getnchannels(), src.getsampwidth()
        if not 8000 <= rate <= 192000 or not 1 <= channels <= 8 or not 1 <= width <= 4:
            raise ValueError("语音采样格式异常")
        pcm = src.readframes(frames)
        if len(pcm) != frames * channels * width:
            raise ValueError("合成音频下载不完整")
    out = io.BytesIO()
    with wave.open(out, "wb") as dest:
        dest.setparams((channels, width, rate, 0, "NONE", ""))
        silence = b"\x80" if width == 1 else bytes(width)
        dest.writeframes(pcm + silence * (rate - frames) * channels)
    return out.getvalue()


def synthesize(
    settings: dict[str, Any],
    key: str,
    text: str,
    file: str,
    instructions: str = "",
    timeout: float = 85,
) -> dict[str, Any]:
    provider_id = settings["Provider"]
    item = provider(provider_id)
    model = settings["Model"]
    voice = settings["Voice"]
    if not 1 <= len(text or "") <= 1000:
        raise ValueError("请输入 1～1000 字")
    started = time.monotonic()
    headers = _headers(provider_id, key)
    with _session() as session:
        if provider_id == "breezeblue":
            if not re.fullmatch(r"[A-Za-z0-9_-]{1,160}", voice or ""):
                raise ValueError("请选择有效的 BreezeBlue voice_id")
            body: dict[str, Any] = {"text": text}
            if model:
                body["model_id"] = model
            if instructions:
                body["instructions"] = instructions
            response = session.post(
                BREEZE_BASE + "/text-to-speech/" + voice,
                params={"output_format": "wav", "delivery": "sync"},
                headers=headers,
                json=body,
                timeout=timeout,
                stream=True,
            )
        elif provider_id == "deepseek":
            response = session.post(
                item["base"] + "/v1/tools/tts",
                headers=headers,
                json={
                    "text": text,
                    "voice_id": voice or DEEPSEEK_DEFAULT_VOICE,
                    "format": "wav",
                    "filter_markdown": True,
                },
                timeout=timeout,
                stream=True,
            )
        elif provider_id == "minimax":
            response = session.post(
                item["base"] + "/t2a_v2",
                headers=headers,
                json={
                    "model": model,
                    "text": text,
                    "stream": False,
                    "output_format": "hex",
                    "voice_setting": {"voice_id": voice, "speed": 1, "vol": 1, "pitch": 0},
                    "audio_setting": {"sample_rate": 32000, "format": "wav", "channel": 1},
                },
                timeout=timeout,
                stream=True,
            )
        else:
            input_text = (
                "[S1]" + text
                if model == MOSS_MODEL
                else text
                if not instructions
                else instructions.strip() + "<|endofprompt|>" + text
            )
            response = session.post(
                item["base"] + "/audio/speech",
                headers=headers,
                json={
                    "model": model,
                    "voice": voice,
                    "input": input_text,
                    "response_format": "wav",
                    "sample_rate": 32000,
                    "stream": False,
                },
                timeout=timeout,
                stream=True,
            )
        headers_ms = int((time.monotonic() - started) * 1000)
        status = response.status_code
        if not 200 <= status < 300 or status == 202:
            raise RuntimeError(
                f"{item['name']} HTTP {status}：请检查 Key、余额、模型和音色"
            )
        audio = _read_response(response, 34 * 1024 * 1024 if provider_id == "minimax" else 16 * 1024 * 1024)
        if provider_id == "minimax":
            payload = json.loads(audio.decode("utf-8"))
            info = payload.get("base_resp") or {}
            if info.get("status_code") != 0:
                raise RuntimeError(
                    "MiniMax 业务错误 "
                    + str(info.get("status_code"))
                    + "：请检查 Key 权限、余额和音色"
                )
            audio = bytes.fromhex((payload.get("data") or {}).get("audio") or "")
        if provider_id in ("siliconflow", "deepseek", "breezeblue"):
            audio = finalize_wave(audio)
        if not audio:
            raise ValueError("语音接口未返回音频")
        Path(file).write_bytes(pad_short_speech(audio))
        validate_wave(file)
        return {
            "RequestMs": int((time.monotonic() - started) * 1000),
            "HeadersMs": headers_ms,
            "HttpStatus": status,
        }


def provider_choices(
    provider_id: str,
    options: list[dict[str, str]],
    selected: str,
    voices: bool,
    model: str = "",
) -> list[dict[str, str]]:
    item = provider(provider_id)
    if provider_id == "breezeblue":
        selected = selected or (BREEZE_DEFAULT_VOICE if voices else BREEZE_DEFAULT_MODEL)
        presets = (
            [{"Id": BREEZE_DEFAULT_VOICE, "Name": "大肥鱼（机灵版）"}]
            if voices
            else [
                {"Id": BREEZE_DEFAULT_MODEL, "Name": "Breeze TTS 2 · 中英双语版（默认，中文性能更好）"},
                {"Id": "breeze-tts-2-multilingual", "Name": "Breeze TTS 2 · 多语言版"},
            ]
        )
    elif provider_id == "minimax":
        selected = selected or (MINIMAX_DEFAULT_VOICE if voices else "speech-2.8-turbo")
        presets = (
            [
                {"Id": MINIMAX_DEFAULT_VOICE, "Name": "俏皮萌妹（普通话）（默认）"},
                {"Id": "Chinese (Mandarin)_Gentle_Senior", "Name": "温柔学姐"},
                {"Id": "male-qn-qingse", "Name": "青涩青年"},
            ]
            if voices
            else [
                {"Id": "speech-2.8-turbo", "Name": "Speech 2.8 Turbo（默认）"},
                {"Id": "speech-2.8-hd", "Name": "Speech 2.8 HD"},
                {"Id": "speech-2.6-turbo", "Name": "Speech 2.6 Turbo"},
                {"Id": "speech-2.6-hd", "Name": "Speech 2.6 HD"},
                {"Id": "speech-02-turbo", "Name": "Speech 02 Turbo"},
                {"Id": "speech-02-hd", "Name": "Speech 02 HD"},
                {"Id": "speech-01-turbo", "Name": "Speech 01 Turbo"},
                {"Id": "speech-01-hd", "Name": "Speech 01 HD"},
            ]
        )
        if voices:
            try:
                presets.extend(json.loads(Path(__file__).with_name("minimax-voices.json").read_text(encoding="utf-8-sig")))
            except (OSError, ValueError):
                pass
    elif provider_id == "deepseek":
        selected = selected or (DEEPSEEK_DEFAULT_VOICE if voices else DEEPSEEK_MODEL)
        presets = (
            [
                {"Id": "stella", "Name": "海星（女声，默认）"},
                {"Id": "tide", "Name": "暗潮（男声）"},
            ]
            if voices
            else [{"Id": DEEPSEEK_MODEL, "Name": "DeepSeek 语音合成（按字符计费）"}]
        )
    else:
        model = model or item["model"]
        selected = selected or (model + ":claire" if voices else item["model"])
        presets = (
            [
                {"Id": model + ":claire", "Name": "温柔女声 Claire（默认）"},
                {"Id": model + ":anna", "Name": "沉稳女声 Anna"},
                {"Id": model + ":bella", "Name": "激情女声 Bella"},
                {"Id": model + ":diana", "Name": "欢快女声 Diana"},
                {"Id": model + ":alex", "Name": "沉稳男声 Alex"},
                {"Id": model + ":benjamin", "Name": "低沉男声 Benjamin"},
                {"Id": model + ":charles", "Name": "磁性男声 Charles"},
                {"Id": model + ":david", "Name": "欢快男声 David"},
            ]
            if voices
            else [
                {"Id": COSY_MODEL, "Name": "CosyVoice 2（默认）"},
                {"Id": MOSS_MODEL, "Name": "MOSS-TTSD 0.5 · 中英对话语音"},
            ]
        )
    merged = [*presets, *options]
    result: list[dict[str, str]] = []
    seen: set[str] = set()
    for choice in merged:
        choice_id = str(choice.get("Id") or "").strip()
        if not choice_id or choice_id in seen:
            continue
        seen.add(choice_id)
        result.append({"Id": choice_id, "Name": str(choice.get("Name") or choice_id)})
    if selected not in seen:
        result.append({"Id": selected, "Name": "已保存的自定义" + ("音色" if voices else "模型")})
    return result


def catalog(provider_id: str, key: str, voices: bool, search: str = "", model: str = "") -> list[dict[str, str]]:
    provider(provider_id)
    if provider_id == "deepseek":
        return provider_choices(provider_id, [], "", voices)
    headers = _headers(provider_id, key)
    with _session() as session:
        if provider_id == "breezeblue":
            path = "/voices" if voices else "/models"
            response = session.get(
                BREEZE_BASE + path + ("?page_size=100&search=" + requests.utils.quote(search or "") if voices else ""),
                headers=headers,
                timeout=20,
            )
        elif provider_id == "minimax":
            if not voices:
                return provider_choices(provider_id, [], "", False)
            response = session.post(
                PROVIDERS[provider_id]["base"] + "/get_voice",
                headers=headers,
                json={"voice_type": "all"},
                timeout=20,
            )
        else:
            response = session.get(
                PROVIDERS[provider_id]["base"] + ("/audio/voice/list" if voices else "/models?type=audio"),
                headers=headers,
                timeout=20,
            )
        status = response.status_code
        if not 200 <= status < 300:
            raise RuntimeError(f"{PROVIDERS[provider_id]['name']} HTTP {status}")
        payload = response.json()
    options: list[dict[str, str]] = []
    if provider_id == "breezeblue":
        entries = payload.get("voices", []) if voices else payload
        for entry in entries:
            choice_id = entry.get("voice_id" if voices else "model_id")
            name = entry.get("name") or choice_id
            options.append({"Id": choice_id, "Name": name})
        return provider_choices(provider_id, options, "", voices, model)
    if provider_id == "minimax":
        info = payload.get("base_resp") or {}
        if info.get("status_code") != 0:
            raise RuntimeError("MiniMax 业务错误：请检查 Key 权限")
        for group in ("system_voice", "voice_cloning", "voice_generation"):
            for entry in payload.get(group) or []:
                options.append({"Id": entry.get("voice_id"), "Name": entry.get("voice_name") or entry.get("voice_id")})
    else:
        entries = payload.get("results" if voices else "data", [])
        for entry in entries:
            if voices:
                if entry.get("model") != (model or COSY_MODEL):
                    continue
                options.append({"Id": entry.get("uri"), "Name": entry.get("customName") or entry.get("uri")})
            else:
                choice_id = entry.get("id")
                if choice_id in (COSY_MODEL, MOSS_MODEL) or entry.get("sub_type") == "text-to-speech":
                    options.append({"Id": choice_id, "Name": choice_id})
    options = [
        item
        for item in options
        if not search
        or search.lower() in str(item.get("Name") or "").lower()
        or search.lower() in str(item.get("Id") or "").lower()
    ]
    return provider_choices(provider_id, options, "", voices, model)


def check_key(provider_id: str, key: str) -> tuple[bool, str]:
    provider(provider_id)
    if not str(key or "").strip():
        return False, "请先填写 " + PROVIDERS[provider_id]["name"] + " Key"
    try:
        if provider_id == "deepseek":
            response = _session().get(
                PROVIDERS[provider_id]["base"] + "/v1/models",
                headers=_headers(provider_id, key),
                timeout=15,
            )
            if response.status_code != 200:
                return False, f"API Key 不可用：HTTP {response.status_code}"
            return True, "DeepSeek Key 鉴权通过（合成按字符计费）"
        catalog(provider_id, key, provider_id == "minimax")
        return True, PROVIDERS[provider_id]["name"] + " 连接与鉴权通过（合成仍需额度和模型权限）"
    except Exception:
        return False, "API Key 不可用或接口响应异常，请检查账户权限"


def _media_player_play(
    file: str,
    device_id: str,
    check: Callable[[], None],
    cancelled: Callable[[], bool],
) -> None:
    from winrt.windows.devices.enumeration import DeviceInformation
    from winrt.windows.foundation import Uri
    from winrt.windows.media.playback import MediaPlaybackState, MediaPlayer

    async def play() -> None:
        device = await asyncio.wait_for(DeviceInformation.create_from_id_async(device_id), timeout=3)
        if device is None:
            raise ValueError("播放设备已断开")
        player = MediaPlayer()
        ended = threading.Event()
        failed = threading.Event()

        def on_ended(_sender: Any, _args: Any) -> None:
            ended.set()

        def on_failed(_sender: Any, args: Any) -> None:
            # WinRT 在回调线程上报告错误，直接抛异常不会传到录音任务。
            failed.set()
            ended.set()

        try:
            player.audio_device = device
            player.real_time_playback = True
            player.add_media_ended(on_ended)
            player.add_media_failed(on_failed)
            # WinRT Uri 会将已转义的 UTF-8 中文路径错误解码。交给它处理原生绝对路径。
            player.set_uri_source(Uri(str(Path(file).resolve())))
            seconds = validate_wave(file)
            if cancelled():
                raise RuntimeError("语音发送已取消")
            check()
            started = time.monotonic()
            player.play()
            while not ended.is_set():
                if cancelled():
                    raise RuntimeError("语音发送已取消")
                elapsed = time.monotonic() - started
                if elapsed >= seconds:
                    # 结束通知丢失时，只有播放器已停在这个 WAV 的末尾才允许松键发送。
                    # 中途暂停、尚未开始和播放卡住都不能只按计时判为成功。
                    session = player.playback_session
                    if session.playback_state == MediaPlaybackState.PAUSED:
                        duration = session.natural_duration.total_seconds()
                        position = session.position.total_seconds()
                        if abs(duration - seconds) <= 0.02 and abs(position - duration) <= 0.01:
                            break
                if elapsed > seconds + 3:
                    raise RuntimeError("音频设备播放超时")
                check()
                await asyncio.sleep(0.08)
            if failed.is_set():
                raise RuntimeError("虚拟声卡播放失败，请检查输出设备与音频格式")
        finally:
            player.close()

    asyncio.run(play())


def play_audio(
    file: str,
    device_id: str,
    check: Callable[[], None],
    cancelled: Callable[[], bool] = lambda: False,
) -> None:
    validate_wave(file)
    _media_player_play(file, require_device(device_id), check, cancelled)
