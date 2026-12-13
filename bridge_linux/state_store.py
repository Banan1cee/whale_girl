"""Atomic private state files shared by the Linux runtime and bridge."""

from __future__ import annotations

import json
import os
import secrets
from pathlib import Path
from typing import Any


def secure_dir(path: Path) -> Path:
    path = Path(path)
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        path.chmod(0o700)
    except OSError:
        pass
    return path


def atomic_write_text(path: Path, text: str, mode: int = 0o600) -> Path:
    target = Path(path)
    secure_dir(target.parent)
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    descriptor = None
    temporary = None
    for _attempt in range(8):
        candidate = target.with_name(
            f".{target.name}.{os.getpid()}.{secrets.token_hex(8)}.tmp"
        )
        try:
            descriptor = os.open(candidate, flags, mode)
            temporary = candidate
            break
        except FileExistsError:
            continue
    if descriptor is None or temporary is None:
        raise OSError("unable to create a unique state file")
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as output:
            output.write(text)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, target)
        try:
            target.chmod(mode)
        except OSError:
            pass
    finally:
        try:
            temporary.unlink()
        except OSError:
            pass
    return target


def write_json(path: Path, value: Any, mode: int = 0o600) -> Path:
    text = json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True)
    return atomic_write_text(path, text + "\n", mode=mode)


def read_json(path: Path, fallback: Any = None) -> Any:
    try:
        return json.loads(Path(path).read_text("utf-8"))
    except (OSError, TypeError, ValueError, json.JSONDecodeError):
        return fallback


def read_private_text(path: Path, *, limit: int = 4096) -> str:
    target = Path(path)
    data = target.read_bytes()
    if len(data) > limit:
        raise ValueError("private text file is too large")
    return data.decode("utf-8").strip()
