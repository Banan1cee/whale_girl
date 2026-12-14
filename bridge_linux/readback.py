"""Fail-closed database evidence for a submitted WeChat message."""

from __future__ import annotations

import unicodedata
from dataclasses import dataclass
from typing import Any, Iterable

from .messages import is_self_message, message_cursor, message_key


@dataclass(frozen=True)
class SendBaseline:
    cursor: tuple[int, int, int, str]
    message_keys: frozenset[str]


def baseline(messages: Iterable[dict[str, Any]]) -> SendBaseline:
    rows = list(messages)
    cursor = max((message_cursor(row) for row in rows), default=(0, 0, 0, ""))
    return SendBaseline(cursor=cursor, message_keys=frozenset(message_key(row) for row in rows))


def _normalize_text(value: str) -> str:
    text = unicodedata.normalize("NFKC", str(value or ""))
    return "\n".join(line.rstrip() for line in text.strip().splitlines())


def _bubble_candidates(bubbles: Iterable[str]) -> set[str]:
    expected = [_normalize_text(item) for item in bubbles if _normalize_text(item)]
    if not expected:
        return set()
    return {
        _normalize_text("\n".join(expected)),
        _normalize_text("".join(expected)),
    }


def _new_rows(
    before: SendBaseline,
    after: Iterable[dict[str, Any]],
) -> list[dict[str, Any]]:
    rows = []
    for row in after:
        if message_key(row) in before.message_keys:
            continue
        if message_cursor(row) < before.cursor:
            continue
        rows.append(row)
    rows.sort(key=message_cursor)
    return rows


def confirm_send(
    before: SendBaseline,
    after: Iterable[dict[str, Any]],
    *,
    own_username: str,
    bubbles: Iterable[str],
    submitted: bool,
    target_username: str = "",
) -> dict[str, Any]:
    """Return confirmed only for new self messages after the captured cursor."""
    texts = [_normalize_text(item) for item in bubbles if _normalize_text(item)]
    expected = _bubble_candidates(texts)
    if not submitted:
        return {
            "status": "not_sent",
            "reason": "submit_not_attempted",
            "matchedMessageIds": [],
            "bodyLogged": False,
        }
    new_rows = _new_rows(before, after)
    self_rows = [row for row in new_rows if is_self_message(row, own_username)]
    matching_rows = []
    for row in self_rows:
        if target_username and str(row.get("username") or "") not in {"", target_username}:
            continue
        body = _normalize_text(str(row.get("content") or ""))
        if body in expected and len(texts) == 1:
            return {
                "status": "confirmed",
                "reason": "new_self_message",
                "matchedMessageIds": [message_key(row)],
                "serverId": str(row.get("server_id") or ""),
                "localId": int(row.get("local_id") or 0),
                "bodyLogged": False,
            }
        if len(texts) > 1:
            if any(message_key(item) == message_key(row) for item in matching_rows):
                continue
            matching_rows.append(row)
            matching_rows = matching_rows[-len(texts):]
            if [_normalize_text(str(item.get('content') or '')) for item in matching_rows] == texts:
                return {
                    'status': 'confirmed',
                    'reason': 'new_self_messages',
                    'matchedMessageIds': [message_key(item) for item in matching_rows],
                    'bodyLogged': False,
                }
    return {
        "status": "uncertain",
        "reason": "no_matching_new_self_message",
        "matchedMessageIds": [],
        "newSelfCount": len(self_rows),
        "bodyLogged": False,
    }


def reconcile_uncertain(
    before: SendBaseline,
    after: Iterable[dict[str, Any]],
    *,
    own_username: str,
    bubbles: Iterable[str],
) -> dict[str, Any]:
    """Read-only reconciliation; it never submits another UI action."""
    return confirm_send(
        before,
        after,
        own_username=own_username,
        bubbles=bubbles,
        submitted=True,
    )


def confirm_media_send(
    before: SendBaseline,
    after: Iterable[dict[str, Any]],
    *,
    own_username: str,
    kinds: Iterable[str],
    submitted: bool,
    target_username: str = "",
) -> dict[str, Any]:
    expected = set(str(kind) for kind in kinds)
    if not submitted:
        return {
            "status": "not_sent",
            "reason": "submit_not_attempted",
            "matchedMessageIds": [],
            "bodyLogged": False,
        }
    new_rows = _new_rows(before, after)
    self_rows = [row for row in new_rows if is_self_message(row, own_username)]
    for row in self_rows:
        if target_username and str(row.get("username") or "") not in {"", target_username}:
            continue
        kind = str(row.get("type") or "")
        if kind in expected:
            return {
                "status": "confirmed",
                "reason": "new_self_media_message",
                "matchedMessageIds": [message_key(row)],
                "mediaType": kind,
                "bodyLogged": False,
            }
    return {
        "status": "uncertain",
        "reason": "no_matching_new_self_media_message",
        "matchedMessageIds": [],
        "newSelfCount": len(self_rows),
        "bodyLogged": False,
    }
