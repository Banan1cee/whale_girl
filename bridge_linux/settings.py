"""Pure Linux bridge config semantics shared with startup tests.

Keep ``inbound_token`` aligned with ``bridge/runtime_config.py``: a missing
field uses the public localhost default, while an explicitly empty value stays
empty and must be rejected by the daemon.
"""

from __future__ import annotations

import json
import os

from .paths import config_file


def load_config() -> dict:
    try:
        value = json.loads(config_file().read_text('utf-8-sig'))
    except FileNotFoundError:
        return {}
    if not isinstance(value, dict):
        raise ValueError('配置根节点必须是对象')
    return value


def sending_enabled(config: dict, environ=None) -> bool:
    override = (os.environ if environ is None else environ).get('WHALE_LINUX_BRIDGE_SEND')
    if override is not None:
        return override == '1'
    return _section(config, 'wechat').get('linuxSendEnabled') is True


def _section(config: dict, name: str) -> dict:
    value = config.get(name)
    if value is None:
        return {}
    if not isinstance(value, dict):
        raise ValueError(f"配置节必须是对象：{name}")
    return value


def inbound_token(config: dict) -> str:
    gateway = _section(_section(config, "gateway"), "wechat")
    return str(gateway.get("inboundToken", "change-me-wechat") or "")


def unbound_account_allowed(config: dict, count: int) -> bool:
    # 关闭双开守卫也不能省略发送前的 PID、会话和已登录账号验证。
    return count == 1 or _section(config, "wechat").get("accountGuard") is False


def _compatibility(config: dict) -> dict:
    return _section(_section(config, "wechat"), "bgSend")


def text_method(config: dict) -> str:
    options = _compatibility(config)
    if _section(config, 'wechat').get('backgroundSend') is False or options.get('enabled') is False:
        return 'mouse'
    return 'action' if options.get('fallbackToForeground') is False else 'auto'


def allow_restore(config: dict) -> bool:
    return _compatibility(config).get('unhideWindow') is not False


def readback_seconds(config: dict) -> float:
    # 关闭额外等待仍须做一次送达核对，不能把未确认的消息当作成功。
    return 0.0 if _compatibility(config).get('verify') is False else 20.0


def clean_bubbles(bubbles: list[str], config: dict) -> list[str]:
    drop = _compatibility(config).get('stripUnencodable') is not False
    result = []
    for item in bubbles:
        if not drop and '\x00' in item:
            raise ValueError('unsupported_character')
        clean = item.replace('\x00', '').encode('utf-8', errors='ignore' if drop else 'strict').decode()
        if not clean.strip():
            raise ValueError('empty_bubble')
        result.append(clean)
    return result
