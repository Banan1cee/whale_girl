"""Pure message parsing shared by catalog, jobs, and readback."""

from __future__ import annotations

import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from typing import Any

_SENDER_PREFIX = re.compile(r"^([A-Za-z][A-Za-z0-9_\-]{2,}):\s*")


@dataclass(frozen=True)
class ParsedMessage:
    sender_username: str
    body: str
    content: str
    is_group: bool


def parse_group_content(content: Any, sender_username: str = "") -> ParsedMessage:
    text = str(content or "")
    match = _SENDER_PREFIX.match(text)
    if match and (match.group(1).startswith("wxid_") or "@" in match.group(1)):
        sender = match.group(1)
        body = text[match.end():]
        return ParsedMessage(sender, body, text, True)
    return ParsedMessage(str(sender_username or ""), text, text, False)


def message_cursor(message: dict[str, Any]) -> tuple[int, int, int, str]:
    return (
        int(message.get("sort_seq") or 0),
        int(message.get("create_time") or 0),
        int(message.get("local_id") or 0),
        str(message.get("shard") or ""),
    )


def message_key(message: dict[str, Any]) -> str:
    return str(
        message.get("msg_id")
        or f"{message.get('shard', '')}:{message.get('local_id', '')}"
    )


def is_self_message(message: dict[str, Any], own_username: str) -> bool:
    owner = str(own_username or "").strip()
    sender = str(message.get("sender_username") or "").strip()
    return bool(owner and sender and sender == owner)


def summarize_xml_content(content: Any) -> str:
    text = str(content or "").strip()
    if not text.startswith("<") or "<!DOCTYPE" in text.upper() or "<!ENTITY" in text.upper():
        return ""
    try:
        root = ET.fromstring(text)
    except (ET.ParseError, ValueError):
        return ""
    app = root if root.tag == "appmsg" else root.find("appmsg")
    if app is None:
        return ""
    kind = str(app.findtext("type") or "")
    title = " ".join(str(app.findtext("title") or "").split())[:240]
    if kind == "6":
        return f"[file] {title or 'unnamed'}"
    if kind == "5":
        return f"[link] {title or 'untitled'}"
    if kind == "19":
        return f"[forwarded chat] {title or 'untitled'}"
    return ""


def friendly_message_text(message: dict[str, Any]) -> str:
    kind = str(message.get("type") or "")
    content = message.get("content")
    parsed = parse_group_content(content, str(message.get("sender_username") or ""))
    body = parsed.body.strip()
    if kind == "文本":
        return body
    summary = summarize_xml_content(body)
    if summary:
        return summary
    labels = {
        "图片": "[image]",
        "语音": "[voice]",
        "视频": "[video]",
        "动画表情": "[sticker]",
        "文件/链接/卡片": "[attachment]",
        "位置": "[location]",
        "系统消息": "",
    }
    return labels.get(kind, f"[{kind}]" if kind else "")
