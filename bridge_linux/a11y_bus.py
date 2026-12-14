"""Budgeted AT-SPI snapshots with stable references and short caching."""

from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Any, Callable, Iterable

from .atspi import AtspiBridgeError, AtspiWechat


@dataclass(frozen=True)
class Snapshot:
    title: str
    editor_path: tuple[int, ...]
    send_path: tuple[int, ...]
    message_path: tuple[int, ...]
    frame_bounds: tuple[int, int, int, int]
    editor_bounds: tuple[int, int, int, int]
    messages: tuple[str, ...]
    captured_at: float
    elapsed_ms: int


class A11yBus:
    def __init__(
        self,
        client: AtspiWechat | None = None,
        *,
        cache_seconds: float = 0.15,
        clock: Callable[[], float] = time.monotonic,
    ):
        self.client = client or AtspiWechat()
        self.cache_seconds = max(0.0, float(cache_seconds))
        self.clock = clock
        self._cache: dict[str, tuple[float, Snapshot]] = {}

    def snapshot(self, expected_title: str = "") -> Snapshot:
        key = str(expected_title or "")
        cached = self._cache.get(key)
        now = self.clock()
        if cached is not None and now - cached[0] <= self.cache_seconds:
            return cached[1]
        started = now
        node = self.client.nodes(expected_title)
        snapshot = Snapshot(
            title=node.title,
            editor_path=tuple(node.editor_path),
            send_path=tuple(node.send_path),
            message_path=tuple(node.message_list_path),
            frame_bounds=tuple(node.frame_bounds),
            editor_bounds=tuple(node.editor_bounds),
            messages=tuple(node.messages),
            captured_at=time.time(),
            elapsed_ms=int((self.clock() - started) * 1000),
        )
        self._cache[key] = (self.clock(), snapshot)
        return snapshot

    def verify(self, expected_title: str) -> Snapshot:
        snapshot = self.snapshot(expected_title)
        if snapshot.title != expected_title:
            raise AtspiBridgeError("target_mismatch", "current chat no longer matches the target")
        if not snapshot.editor_path or not snapshot.send_path or not snapshot.message_path:
            raise AtspiBridgeError("chat_view_not_ready", "chat structure is incomplete")
        return snapshot

    def clear_cache(self) -> None:
        self._cache.clear()

    def find(
        self,
        app: Any,
        *,
        roles: Iterable[str],
        names: Iterable[str] = (),
    ) -> list[tuple[int, ...]]:
        from .atspi import _walk

        wanted_roles = {str(role).casefold() for role in roles}
        wanted_names = {str(name).casefold() for name in names}
        found = []
        for item in _walk(app):
            if item.role in wanted_roles and (
                not wanted_names or item.name.casefold() in wanted_names
            ):
                found.append(tuple(item.path))
        return found
