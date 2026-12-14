"""Stable conversation identities independent of display-name collisions."""

from __future__ import annotations

import hashlib
import sqlite3
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

FILEHELPER_USERNAME = "filehelper"
FILEHELPER_TITLES = frozenset({"文件传输助手", "file transfer", "file transfer assistant"})
TITLE_COLUMNS = (
    "remark",
    "remark_name",
    "nick_name",
    "nickname",
    "display_name",
    "chat_title",
    "title",
)


class CatalogError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def normalize_title(value: str) -> str:
    text = unicodedata.normalize("NFKC", str(value or ""))
    return " ".join(text.split()).casefold()


def _stable_id(account: str, username: str) -> str:
    digest = hashlib.sha256(f"{account}\0{username}".encode("utf-8")).hexdigest()[:24]
    return f"wechat:{digest}"


def _row_value(row: sqlite3.Row, names: Iterable[str]) -> str:
    keys = set(row.keys())
    for name in names:
        if name in keys:
            value = str(row[name] or "").strip()
            if value:
                return value
    return ""


@dataclass(frozen=True)
class ChatTarget:
    stable_id: str
    username: str
    title: str
    chat_type: str
    account: str

    def as_dict(self) -> dict[str, str]:
        return {
            "stableId": self.stable_id,
            "username": self.username,
            "title": self.title,
            "chatType": self.chat_type,
            "account": self.account,
        }


class ChatCatalog:
    def __init__(self, targets: Iterable[ChatTarget]):
        self._by_stable = {}
        self._by_username = {}
        self._by_title: dict[str, list[ChatTarget]] = {}
        for target in targets:
            if not target.username or not target.title:
                continue
            self._by_stable[target.stable_id] = target
            self._by_username[target.username] = target
            self._by_title.setdefault(normalize_title(target.title), []).append(target)

    def list(self) -> list[dict[str, str]]:
        return [
            target.as_dict()
            for target in sorted(
                self._by_stable.values(),
                key=lambda item: (normalize_title(item.title), item.username),
            )
        ]

    def resolve(self, stable_id: str) -> ChatTarget:
        target = self._by_stable.get(str(stable_id or ""))
        if target is None:
            raise CatalogError("target_unknown", "conversation is not present in the authorized catalog")
        return target

    def resolve_username(self, username: str) -> ChatTarget:
        target = self._by_username.get(str(username or ""))
        if target is None:
            raise CatalogError("target_unknown", "conversation username is not present in the catalog")
        return target

    def resolve_title(self, title: str) -> ChatTarget:
        matches = self._by_title.get(normalize_title(title), [])
        if not matches:
            raise CatalogError("target_unknown", "conversation title is not present in the catalog")
        if len({item.stable_id for item in matches}) > 1:
            raise CatalogError("target_ambiguous", "conversation title is not unique")
        return matches[0]

    def uniqueness(self, target: ChatTarget) -> bool:
        return len(self._by_title.get(normalize_title(target.title), [])) == 1

    @classmethod
    def from_rows(
        cls,
        rows: Iterable[dict[str, Any]],
        *,
        account: str,
    ) -> "ChatCatalog":
        targets = []
        for row in rows:
            username = str(row.get("username") or row.get("user_name") or "").strip()
            title = str(row.get("title") or row.get("displayName") or "").strip()
            if not username or not title:
                continue
            targets.append(ChatTarget(
                stable_id=_stable_id(account, username),
                username=username,
                title=title,
                chat_type="group" if username.endswith("@chatroom") else "private",
                account=account,
            ))
        return cls(targets)

    @classmethod
    def from_workdir(cls, workdir: Path | str, *, account: str) -> "ChatCatalog":
        root = Path(workdir)
        titles = _contact_titles(root)
        rows = []
        session_db = root / "session" / "session.db"
        if session_db.is_file():
            connection = sqlite3.connect(f"file:{session_db}?mode=ro", uri=True)
            connection.row_factory = sqlite3.Row
            try:
                for row in connection.execute("SELECT * FROM SessionTable WHERE is_hidden=0"):
                    username = _row_value(row, ("username", "user_name"))
                    if not username:
                        continue
                    title = _row_value(row, TITLE_COLUMNS) or titles.get(username, "")
                    if username == FILEHELPER_USERNAME and not title:
                        title = "文件传输助手"
                    if title:
                        rows.append({"username": username, "title": title})
            except sqlite3.Error as exc:
                raise CatalogError("catalog_unavailable", "session catalog cannot be read") from exc
            finally:
                connection.close()
        if FILEHELPER_USERNAME not in {row["username"] for row in rows}:
            rows.append({"username": FILEHELPER_USERNAME, "title": "文件传输助手"})
        return cls.from_rows(rows, account=account)


def _contact_titles(workdir: Path) -> dict[str, str]:
    candidates = [
        workdir / "contact" / "contact.db",
        workdir / "contact.db",
    ]
    titles: dict[str, str] = {}
    for path in candidates:
        if not path.is_file():
            continue
        connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
        connection.row_factory = sqlite3.Row
        try:
            tables = [
                str(row[0])
                for row in connection.execute(
                    "SELECT name FROM sqlite_master WHERE type='table'"
                )
            ]
        except sqlite3.Error:
            tables = []
        for table in tables:
            try:
                rows = connection.execute(
                    'SELECT * FROM "' + table.replace('"', '""') + '"'
                )
                for row in rows:
                    username = _row_value(row, ("username", "user_name", "UserName"))
                    title = _row_value(row, TITLE_COLUMNS)
                    if username and title:
                        titles.setdefault(username, title)
            except sqlite3.Error:
                continue
        connection.close()
    return titles


def contacts_from_workdir(workdir: Path | str) -> list[dict[str, str]]:
    """Return a bounded, read-only contact projection for synchronization."""
    root = Path(workdir)
    rows: dict[str, dict[str, str]] = {}
    for path in (
        root / "contact" / "contact.db",
        root / "contact.db",
    ):
        if not path.is_file():
            continue
        connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
        connection.row_factory = sqlite3.Row
        try:
            tables = [
                str(row[0])
                for row in connection.execute(
                    "SELECT name FROM sqlite_master WHERE type='table'"
                )
            ]
        except sqlite3.Error:
            tables = []
        for table in tables:
            try:
                cursor = connection.execute(
                    'SELECT * FROM "' + table.replace('"', '""') + '" LIMIT 10000'
                )
                for row in cursor:
                    username = _row_value(
                        row,
                        ("username", "user_name", "UserName"),
                    )
                    if not username:
                        continue
                    title = _row_value(row, TITLE_COLUMNS) or username
                    alias = _row_value(row, ("alias", "Alias", "wx_alias"))
                    rows[username] = {
                        "username": username,
                        "title": title,
                        "alias": alias,
                        "chatType": "group" if username.endswith("@chatroom") else "private",
                    }
            except sqlite3.Error:
                continue
        connection.close()
    return [rows[key] for key in sorted(rows)]
