"""Structured group mentions independent of mutable display names."""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from typing import Iterable

AT_DELIM = "\u2005"
ATUSERLIST_RE = re.compile(r"<atuserlist[^>]*>(.*?)</atuserlist>", re.I | re.S)
TAG_RE = re.compile(r"<[^>]+>")
SPLIT_RE = re.compile(r"[,;\s]+")
GROUP_SENDER_RE = re.compile(r"^([A-Za-z][A-Za-z0-9_\-]{2,}):\s*")


@dataclass(frozen=True)
class GroupMention:
    sender: str
    body: str
    at_usernames: tuple[str, ...]
    display_mentions: tuple[str, ...]


def _normalize(value: str) -> str:
    text = unicodedata.normalize("NFKC", str(value or ""))
    return " ".join(text.translate(dict.fromkeys(map(ord, "\u200b\u200c\u200d\ufeff"), None)).split()).casefold()


def at_usernames(source: object) -> tuple[str, ...]:
    if source is None:
        return ()
    if isinstance(source, (bytes, bytearray)):
        raw = bytes(source)
        text = ""
        for encoding in ("utf-8", "utf-16-le", "gb18030"):
            try:
                text = raw.decode(encoding)
                break
            except UnicodeDecodeError:
                continue
    else:
        text = str(source)
    match = ATUSERLIST_RE.search(text)
    if not match:
        return ()
    body = re.sub(r"<!\[CDATA\[(.*?)\]\]>", r"\1", match.group(1), flags=re.S)
    body = TAG_RE.sub("", body)
    return tuple(part for part in SPLIT_RE.split(body) if part)


def display_mentions(text: str) -> tuple[str, ...]:
    value = str(text or "")
    values = []
    for match in re.finditer(r"@\s*([^\n@"+AT_DELIM+r"]+)", value):
        name = match.group(1).strip(" \t\r\n,:;!?")
        if name and _normalize(name) not in {"all", "所有人", "全体成员"}:
            values.append(name)
    return tuple(dict.fromkeys(values))


def parse_group_message(content: object, source: object = None) -> GroupMention:
    text = str(content or "")
    sender = ""
    match = GROUP_SENDER_RE.match(text)
    if match and (match.group(1).startswith("wxid_") or "@" in match.group(1)):
        sender = match.group(1)
        text = text[match.end():]
    return GroupMention(
        sender=sender,
        body=text,
        at_usernames=at_usernames(source),
        display_mentions=display_mentions(text),
    )


def mentions_identity(
    message: GroupMention,
    *,
    self_usernames: Iterable[str] = (),
    self_names: Iterable[str] = (),
) -> bool:
    usernames = {str(item) for item in self_usernames if str(item)}
    if usernames and usernames.intersection(message.at_usernames):
        return True
    names = {_normalize(item) for item in self_names if _normalize(item)}
    return any(_normalize(item) in names for item in message.display_mentions)


def format_mention(name: str) -> str:
    clean = " ".join(str(name or "").split())
    if not clean or "@" in clean or "\n" in clean:
        raise ValueError("mention display name is invalid")
    return f"@{clean}{AT_DELIM}"


def format_group_reply(name: str, body: str) -> str:
    text = str(body or "").strip()
    if not text:
        raise ValueError("mention body is empty")
    return format_mention(name) + text
