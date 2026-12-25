"""Portable Linux data snapshots with fail-closed restore preflight."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import tarfile
import tempfile
import time
import secrets
from pathlib import Path
from typing import Any, Iterable, Mapping

from .paths import config_home, data_home
from .state_store import secure_dir, write_json

BACKUP_VERSION = 1
MANIFEST_NAME = "manifest.json"
DEFAULT_DIRECTORIES = (
    "config",
    "personas",
    "memory",
    "plugins",
    "assets",
    "stickers",
    "sticker-packs",
    "收集的表情包",
    "sticker-collected",
    "runtime-state",
)
DATA_FILES = ('persona.json', 'settings.json', 'store.json', 'launcher-ui.json',
              'sticker-categories.json', 'sticker-categories.ignore.json',
              'sticker-semantics/annotations.json')
SAME_MACHINE_FILES = (
    'wechat-linux-bridge-state.json', 'wechat-linux-bridge-outbox.json',
    'wechat-linux-ui-jobs.json',
)
SKIP_DIRECTORIES = {
    "logs",
    "backups",
    "runtime-state/locks",
    "runtime-state/sockets",
}
SENSITIVE_KEYS = {
    "apikey",
    "api_key",
    "token",
    "inboundtoken",
    "password",
    "secret",
    "cookie",
    "authorization",
}


class BackupError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while True:
            chunk = source.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def _safe_relative(value: str) -> Path:
    rel = Path(str(value).replace("\\", "/"))
    if rel.is_absolute() or ".." in rel.parts or not rel.parts:
        raise BackupError("backup_path_invalid", "archive contains an unsafe path")
    if any(part in {"", ".", ".."} for part in rel.parts):
        raise BackupError("backup_path_invalid", "archive contains an unsafe path")
    return rel


def _redact(value: Any) -> Any:
    if isinstance(value, dict):
        result = {}
        for key, item in value.items():
            if str(key).casefold() in SENSITIVE_KEYS:
                result[key] = ""
            else:
                result[key] = _redact(item)
        return result
    if isinstance(value, list):
        return [_redact(item) for item in value]
    return value


def _iter_files(root: Path, relative_root: str = "") -> Iterable[tuple[str, Path]]:
    if not root.exists():
        return
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.is_symlink():
            continue
        rel = path.relative_to(root)
        name = "/".join(part for part in (relative_root, rel.as_posix()) if part)
        if ".pack-outbox" in name.split("/") or any(name == skip or name.startswith(skip + "/") for skip in SKIP_DIRECTORIES):
            continue
        yield name, path


class BackupManager:
    def __init__(
        self,
        *,
        data_root: Path | None = None,
        config_root: Path | None = None,
    ):
        self.data_root = Path(data_root or data_home())
        self.config_root = Path(config_root or config_home())

    def _configured_sticker_source(self) -> tuple[str, Path] | None:
        try:
            config = json.loads((self.config_root / "config.json").read_text("utf-8-sig"))
        except (OSError, ValueError, TypeError, json.JSONDecodeError):
            return None
        sticker = config.get("sticker") if isinstance(config, dict) else None
        raw = str((sticker or {}).get("dir") or "").strip() if isinstance(sticker, dict) else ""
        if not raw:
            return None
        normalized = raw.replace("\\", "/")
        parts = [part for part in normalized.split("/") if part not in {"", "."}]
        if not parts or ".." in parts:
            return None
        if parts[0] == "data":
            if len(parts) < 2:
                return None
            relative = Path(*parts[1:])
        else:
            configured = Path(raw).expanduser()
            if not configured.is_absolute():
                return None
            try:
                relative = configured.resolve().relative_to(self.data_root.resolve())
            except (OSError, ValueError):
                return None
        candidate = self.data_root / relative
        if not (candidate.is_dir() and not candidate.is_symlink()):
            return None
        try:
            _safe_relative(relative.as_posix())
        except BackupError:
            return None
        return relative.as_posix(), candidate

    def _sources(self, *, same_machine: bool = False) -> list[tuple[str, Path]]:
        sources = []
        seen = set()
        for name in DEFAULT_DIRECTORIES:
            candidates = [
                self.data_root / name,
                self.config_root / name,
            ]
            for candidate in candidates:
                key = str(candidate.resolve()) if candidate.exists() else str(candidate)
                if candidate.is_dir() and not candidate.is_symlink() and key not in seen:
                    sources.append((name, candidate))
                    seen.add(key)
                    break
        configured_stickers = self._configured_sticker_source()
        if configured_stickers:
            relative, candidate = configured_stickers
            key = str(candidate.resolve())
            covered = any(
                candidate.resolve().is_relative_to(source.resolve())
                for _, source in sources
            )
            if key not in seen and not covered:
                sources.append((relative, candidate))
                seen.add(key)
        config_file = self.config_root / "config.json"
        if config_file.is_file() and str(config_file.resolve()) not in seen:
            sources.append(("config/config.json", config_file))
        for name in DATA_FILES + (SAME_MACHINE_FILES if same_machine else ()):
            candidate = self.data_root / name
            if candidate.is_file() and not candidate.is_symlink() and not candidate.parent.is_symlink():
                sources.append((name, candidate))
        return sources

    def create(
        self,
        destination: Path | None = None,
        *,
        include_secrets: bool = False,
        platform: str = "linux",
        same_machine: bool = False,
    ) -> dict[str, Any]:
        secure_dir(self.data_root / "backups")
        target = Path(destination or (
            self.data_root / "backups" / f"whale-backup-{time.strftime('%Y%m%d-%H%M%S')}.tar.gz"
        ))
        if target.exists():
            raise BackupError("backup_exists", "backup destination already exists")
        target.parent.mkdir(parents=True, exist_ok=True)
        entries = []
        with tempfile.TemporaryDirectory(prefix="whale-backup-") as temporary:
            staging = Path(temporary)
            payload = secure_dir(staging / "payload")
            for relative, source in self._sources(same_machine=same_machine):
                if source.is_file():
                    destination_file = payload / relative
                    destination_file.parent.mkdir(parents=True, exist_ok=True)
                    if relative == 'config/config.json' or relative in DATA_FILES:
                        try:
                            value = json.loads(source.read_text('utf-8-sig'))
                        except (OSError, ValueError) as exc:
                            raise BackupError('config_invalid', 'settings cannot be exported') from exc
                        write_json(destination_file, value if include_secrets else _redact(value))
                    else:
                        shutil.copy2(source, destination_file)
                    entries.append(_entry(relative, destination_file))
                    continue
                for name, file in _iter_files(source, relative):
                    destination_file = payload / name
                    destination_file.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(file, destination_file)
                    entries.append(_entry(name, destination_file))
            manifest = {
                "format": "whale-data-backup/1",
                "version": BACKUP_VERSION,
                "createdAt": time.time(),
                "platform": str(platform or "linux"),
                "includeSecrets": bool(include_secrets),
                'scope': 'same-machine' if same_machine else 'portable',
                "entryCount": len(entries),
                "entries": entries,
            }
            (staging / MANIFEST_NAME).write_text(
                json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                "utf-8",
            )
            with tarfile.open(target, "w:gz", compresslevel=6) as archive:
                archive.add(staging / MANIFEST_NAME, arcname=MANIFEST_NAME)
                archive.add(payload, arcname="payload")
        try:
            target.chmod(0o600)
        except OSError:
            pass
        return {
            "ok": True,
            "path": str(target),
            "bytes": target.stat().st_size,
            "sha256": _sha256(target),
            "entries": len(entries),
            "includeSecrets": bool(include_secrets),
        }

    def inspect(self, archive_path: Path) -> dict[str, Any]:
        path = Path(archive_path)
        if not path.is_file():
            raise BackupError("backup_missing", "backup archive does not exist")
        manifest = None
        entries = []
        actual = {}
        with tarfile.open(path, "r:gz") as archive:
            members = archive.getmembers()
            for member in members:
                if not (member.isfile() or member.isdir()):
                    raise BackupError('backup_entry_invalid', 'archive contains a non-regular entry')
                if member.issym() or member.islnk():
                    raise BackupError("backup_symlink", "backup archive contains links")
                _safe_relative(member.name)
                if member.name == MANIFEST_NAME:
                    source = archive.extractfile(member)
                    if source is None:
                        raise BackupError("backup_manifest_missing", "backup manifest is unreadable")
                    try:
                        manifest = json.loads(source.read().decode("utf-8"))
                    except (UnicodeDecodeError, ValueError, json.JSONDecodeError) as exc:
                        raise BackupError("backup_manifest_invalid", "backup manifest is invalid") from exc
                elif member.isfile():
                    entries.append(member.name)
                    source = archive.extractfile(member)
                    digest = hashlib.sha256()
                    for chunk in iter(lambda: source.read(1024 * 1024), b''):
                        digest.update(chunk)
                    actual[member.name] = (digest.hexdigest(), member.size)
        if len({member.name for member in members}) != len(members):
            raise BackupError('backup_entry_mismatch', 'backup contains duplicate entries')
        if not isinstance(manifest, dict):
            raise BackupError("backup_manifest_missing", "backup manifest is missing")
        if manifest.get("format") != "whale-data-backup/1" or manifest.get("version") != BACKUP_VERSION:
            raise BackupError("backup_version_unsupported", "backup version is not supported")
        expected = manifest.get("entries")
        if not isinstance(expected, list):
            raise BackupError("backup_manifest_invalid", "backup entry list is missing")
        expected_names = set()
        for entry in expected:
            if not isinstance(entry, dict):
                raise BackupError("backup_manifest_invalid", "backup entry is invalid")
            name = str(entry.get("path") or "")
            _safe_relative("payload/" + name)
            expected_names.add("payload/" + name)
            if not isinstance(entry.get("sha256"), str) or len(entry["sha256"]) != 64:
                raise BackupError("backup_manifest_invalid", "backup checksum is invalid")
            if actual.get('payload/' + name) != (entry['sha256'], entry.get('bytes')):
                raise BackupError('backup_checksum_mismatch', 'backup content failed preflight')
        if len(expected_names) != len(expected):
            raise BackupError('backup_manifest_invalid', 'backup manifest contains duplicate paths')
        if expected_names != set(entries):
            raise BackupError("backup_entry_mismatch", "backup entries do not match manifest")
        return {
            "ok": True,
            "manifest": manifest,
            "entryCount": len(entries),
            "sha256": _sha256(path),
        }

    def preflight(
        self,
        archive_path: Path,
        target_root: Path | None = None,
        target_config_root: Path | None = None,
    ) -> dict[str, Any]:
        inspection = self.inspect(archive_path)
        target = Path(target_root or self.data_root)
        action = "restore"
        return {
            **inspection,
            "action": action,
            "target": str(target),
            "targetConfigRoot": str(Path(target_config_root or self.config_root)),
            "requiresConfirmation": True,
            "willRestore": [entry["path"] for entry in inspection["manifest"]["entries"]],
            "willNotRestore": ["logs", "backups", "runtime-state/locks", "runtime-state/sockets"],
        }

    def restore(
        self,
        archive_path: Path,
        target_root: Path | None = None,
        *,
        confirm: bool = False,
        target_config_root: Path | None = None,
    ) -> dict[str, Any]:
        if not confirm:
            raise BackupError("backup_confirmation_required", "restore requires explicit confirmation")
        target = Path(target_root or self.data_root)
        preflight = self.preflight(archive_path, target, target_config_root)
        target.mkdir(parents=True, exist_ok=True)
        config_target = Path(target_config_root or self.config_root)
        config_target.mkdir(parents=True, exist_ok=True, mode=0o700)
        rollback = target / f".restore-rollback-{secrets.token_hex(8)}"
        rollback.mkdir(mode=0o700)
        with tempfile.TemporaryDirectory(prefix="whale-restore-") as temporary:
            staging = Path(temporary)
            with tarfile.open(archive_path, "r:gz") as archive:
                archive.extractall(staging, filter="data")
            payload = staging / "payload"
            manifest = preflight["manifest"]
            installed: list[tuple[Path, Path | None]] = []
            try:
                for entry in manifest["entries"]:
                    relative = _safe_relative(str(entry["path"]))
                    source = payload / relative
                    if not source.is_file():
                        raise BackupError("backup_entry_missing", f"backup entry is missing: {relative}")
                    if _sha256(source) != entry["sha256"]:
                        raise BackupError("backup_checksum_mismatch", f"backup entry checksum failed: {relative}")
                    if relative == Path("config/config.json"):
                        destination = config_target / "config.json"
                    else:
                        destination = target / relative
                    root = config_target if relative == Path('config/config.json') else target
                    if not destination.resolve().is_relative_to(root.resolve()):
                        raise BackupError('restore_path_conflict', 'restore path escapes the data directory')
                    if destination.is_dir():
                        raise BackupError("restore_path_conflict", f"restore path is a directory: {relative}")
                    old = rollback / relative
                    previous = None
                    if destination.exists():
                        old.parent.mkdir(parents=True, exist_ok=True)
                        shutil.copy2(destination, old)
                        previous = old
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    installed.append((destination, previous))
                    shutil.copy2(source, destination)
            except BaseException:
                for destination, previous in reversed(installed):
                    try:
                        if destination.exists() and destination.is_file():
                            destination.unlink()
                        if previous is not None and previous.exists():
                            shutil.copy2(previous, destination)
                    except OSError:
                        pass
                raise
        write_json(target / "restore-state.json", {
            "restoredAt": time.time(),
            "source": str(archive_path),
            "rollback": str(rollback),
            "requiresResumeCheck": True,
            "autoSend": False,
        })
        return {
            "ok": True,
            "target": str(target),
            "targetConfigRoot": str(config_target),
            "rollback": str(rollback),
            "requiresResumeCheck": True,
            "autoSend": False,
        }


def _entry(relative: str, path: Path) -> dict[str, Any]:
    return {
        "path": relative,
        "bytes": path.stat().st_size,
        "sha256": _sha256(path),
    }
