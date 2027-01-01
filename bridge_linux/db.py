"""Read-only SQLCipher helpers for Linux WeChat databases.

Key acquisition is deliberately separate from decryption. The bridge only
operates after certification supplies a supported key source and the strict
client-version gate passes.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import re
import shutil
import sqlite3
import struct
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Optional

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

from .paths import db_cache_root, secure_dir
from .wcdb_config import load_profile, scan_config_objects

PAGE_SZ = 4096
RESERVE_SZ = 80
KDF_ITER = 256000
MAX_MEMORY_SCAN_BYTES = 1024 * 1024 * 1024
CIPHER_MARKER = b"com.Tencent.WCDB.Config.Cipher"
HEX_KEY_PATTERN = re.compile(rb"(?<![0-9a-fA-F])(?:[0-9a-fA-F]{96}|[0-9a-fA-F]{64})(?![0-9a-fA-F])")
WAL_HEADER_SZ = 32
WAL_FRAME_SZ = 24 + PAGE_SZ
DB_ROOT_NAMES = ("xwechat_files", "WeChat Files", "xwechat_files_data")
SEARCH_INDEX_DATABASES = frozenset({
    'contact/contact_fts.db', 'favorite/favorite_fts.db', 'message/message_fts.db',
})


def bridge_snapshot_keys(keys: dict[str, bytes]) -> dict[str, bytes]:
    """The message listener queries base tables, not custom-tokenizer indexes."""
    return {rel: key for rel, key in keys.items() if rel not in SEARCH_INDEX_DATABASES}


def message_database_paths(paths) -> set[str]:
    return {rel for rel in paths if re.fullmatch(r'message/message_\d+\.db', rel)}


def _pbkdf2(passwd: bytes, salt: bytes, iterations: int) -> bytes:
    return hashlib.pbkdf2_hmac("sha512", passwd, salt, iterations, dklen=32)


def verify_key(key: bytes, page1: bytes, salt: Optional[bytes] = None) -> bool:
    if len(page1) < PAGE_SZ:
        return False
    if len(key) == 48 and salt is None:
        key, salt = key[:32], key[32:]
    salt = salt or page1[:16]
    if len(salt) != 16:
        return False
    mac_key = _pbkdf2(key, bytes(byte ^ 0x3A for byte in salt), 2)
    mac_data = page1[16:PAGE_SZ - RESERVE_SZ + 16]
    stored = page1[PAGE_SZ - 64:PAGE_SZ]
    digest = hmac.new(mac_key, mac_data, hashlib.sha512)
    digest.update(struct.pack("<I", 1))
    return hmac.compare_digest(digest.digest(), stored)


def decrypt_page(key: bytes, page: bytes, page_no: int) -> bytes:
    iv = page[PAGE_SZ - RESERVE_SZ:PAGE_SZ - RESERVE_SZ + 16]
    data = page[16:PAGE_SZ - RESERVE_SZ] if page_no == 1 else page[:PAGE_SZ - RESERVE_SZ]
    decryptor = Cipher(algorithms.AES(key[:32]), modes.CBC(iv)).decryptor()
    body = decryptor.update(data) + decryptor.finalize()
    if page_no == 1:
        header = page[:16] if len(key) == 48 else b"SQLite format 3\x00"
        return header + body + b"\x00" * RESERVE_SZ
    return body + b"\x00" * RESERVE_SZ


@dataclass(frozen=True)
class Account:
    db_root: Path
    account: str

    @property
    def db_storage(self) -> Path:
        return self.db_root / self.account / "db_storage"


def find_accounts(users_root: Path) -> list[Account]:
    users_root = Path(users_root)
    out: dict[str, Account] = {}

    def push(db_root: Path, account: str, storage: Path) -> None:
        if not account or account in out or not storage.is_dir():
            return
        out[account] = Account(db_root, account)

    if users_root.name == "db_storage" and users_root.is_dir():
        push(users_root.parent.parent, users_root.parent.name, users_root)
        return [out[name] for name in sorted(out)]

    bases = [users_root, *(users_root / name for name in DB_ROOT_NAMES)]
    for base in bases:
        try:
            entries = list(base.iterdir())
        except OSError:
            continue
        for item in entries:
            try:
                if item.is_dir() and (item / "db_storage").is_dir():
                    push(base, item.name, item / "db_storage")
            except OSError:
                continue
    direct = users_root / "db_storage"
    if direct.is_dir():
        push(users_root.parent, users_root.name, direct)
    return [out[name] for name in sorted(out)]


def probable_key(value: bytes) -> bool:
    if len(value) != 32:
        return False
    if value == b"\x00" * 32 or len(set(value)) == 1:
        return False
    printable = sum(1 for byte in value if 32 <= byte < 127)
    if printable >= 28:
        return False
    return len(set(value)) >= 12


def db_page_map(account: Account) -> dict[str, bytes]:
    pages: dict[str, bytes] = {}
    for path in sorted(account.db_storage.rglob("*.db")):
        try:
            with path.open("rb") as source:
                page = source.read(PAGE_SZ)
        except OSError:
            continue
        if len(page) == PAGE_SZ:
            pages[str(path.relative_to(account.db_storage))] = page
    return pages


def scan_hex_keys(buffer: bytes, pages: dict[str, bytes], verifier=verify_key) -> dict[str, bytes]:
    """Verify Linux WCDB hex-encoded raw keys; never infer a key from shape."""
    found: dict[str, bytes] = {}
    for match in HEX_KEY_PATTERN.finditer(buffer):
        candidate = bytes.fromhex(match.group().decode("ascii"))
        for rel, page1 in pages.items():
            if rel in found:
                continue
            # Standard encrypted headers retain their own salt. Normalize to
            # 32 bytes so decryption does not mistake them for plaintext headers.
            if verifier(candidate[:32], page1):
                found[rel] = candidate[:32]
            elif len(candidate) == 48 and page1[:16] == b"SQLite format 3\x00" and verifier(candidate, page1):
                found[rel] = candidate
        if len(found) == len(pages):
            break
    return found


def scan_salt_keys(buffer: bytes, pages: dict[str, bytes], diagnostics: dict) -> dict[str, bytes]:
    """Test bounded raw-key windows adjacent to known encrypted-page salts."""
    diagnostics.setdefault('saltHits', 0)
    diagnostics.setdefault('saltCandidates', 0)
    diagnostics.setdefault('saltCandidateLimitReached', False)
    found = {}
    for rel, page in pages.items():
        salt = page[:16]
        if len(page) < PAGE_SZ or len(set(salt)) < 8 or salt == b'SQLite format 3\x00':
            continue
        hit = buffer.find(salt)
        while hit >= 0:
            diagnostics['saltHits'] += 1
            for offset in range(max(0, hit - 64), min(len(buffer) - 31, hit + 80)):
                candidate = buffer[offset:offset + 32]
                if not probable_key(candidate):
                    continue
                if diagnostics['saltCandidates'] >= 32768:
                    diagnostics['saltCandidateLimitReached'] = True
                    return found
                diagnostics['saltCandidates'] += 1
                if verify_key(candidate, page):
                    found[rel] = candidate
                    break
            if rel in found:
                break
            hit = buffer.find(salt, hit + len(salt))
    return found


def scan_buffer(buffer: bytes, pages: dict[str, bytes], verifier=verify_key) -> dict[str, bytes]:
    found: dict[str, bytes] = {}
    if not pages:
        return found
    found.update(scan_hex_keys(buffer, pages, verifier))
    if len(found) == len(pages):
        return found
    for offset in range(0, max(0, len(buffer) - 31), 4):
        candidate = buffer[offset:offset + 32]
        if not probable_key(candidate):
            continue
        for rel, page1 in pages.items():
            if rel in found:
                continue
            if verifier(candidate, page1):
                found[rel] = candidate
        if len(found) == len(pages):
            break
    return found


def _readable_regions(pid: int) -> list[tuple[int, int]]:
    regions: list[tuple[int, int]] = []
    ranked = []
    try:
        lines = Path(f"/proc/{pid}/maps").read_text("utf-8").splitlines()
    except OSError:
        return regions
    for line in lines:
        fields = line.split(maxsplit=5)
        if len(fields) < 2 or "r" not in fields[1]:
            continue
        start_text, end_text = fields[0].split("-", 1)
        try:
            start, end = int(start_text, 16), int(end_text, 16)
        except ValueError:
            continue
        if end > start:
            label = fields[5] if len(fields) > 5 else ''
            if label in {'[vvar]', '[vvar_vclock]'}:
                continue
            writable = 'w' in fields[1]
            priority = 0 if label == '[heap]' else (
                1 if writable and (not label or label.startswith('[anon')) else (
                    2 if writable else 3
                )
            )
            ranked.append((priority, start, end))
    return [(start, end) for _, start, end in sorted(ranked)]


def _scan_memory_range(fd: int, start: int, length: int, pages: dict[str, bytes]) -> dict[str, bytes]:
    try:
        chunk = os.pread(fd, length, start)
    except OSError:
        return {}
    return scan_buffer(chunk, pages) if chunk else {}


def scan_process_memory(
    pid: int,
    account: Account,
    *,
    max_bytes: int = MAX_MEMORY_SCAN_BYTES,
    marker_only: bool = True,
    diagnostics: Optional[dict] = None,
) -> dict[str, bytes]:
    """Read /proc/<pid>/mem without ptrace, writing, or injection."""
    pages = db_page_map(account)
    if not pages:
        return {}
    found: dict[str, bytes] = {}
    remaining = max(0, int(max_bytes))
    regions = _readable_regions(pid)
    try:
        profile = load_profile(pid)
    except (OSError, ValueError):
        profile = None
    stats = diagnostics if diagnostics is not None else {}
    stats.update(bytesRead=0, regionsTotal=len(regions), regionsVisited=0,
                 readErrors=0, markerHits=0, hexCandidates=0,
                 budgetExhausted=False, scanComplete=False,
                 readableBytes=sum(end - start for start, end in regions),
                 budgetBytes=remaining,
                 regionOrder='heap-anonymous-writable-first',
                 candidateStrategy='fingerprinted-config-hex-salt-and-marker',
                 configProfile='linux-4.1.13.29-a1ca2063' if profile else 'unavailable',
                 configObjects=0, configBlobs=0, configReadErrors=0,
                 configBytesRead=0, configObjectLimitReached=False,
                 excludedMappingKinds=['[vvar]', '[vvar_vclock]'],
                 saltHits=0, saltCandidates=0, saltCandidateLimitReached=False,
                 readErrorCodes={})
    mem_path = f"/proc/{pid}/mem"
    try:
        inherited = os.environ.get('WHALE_WECHAT_MEMORY_FD', '')
        inherited_pid = os.environ.get('WHALE_WECHAT_MEMORY_PID', '')
        if inherited and inherited_pid == str(pid):
            import fcntl
            descriptor = int(inherited)
            if (os.readlink(f'/proc/self/fd/{descriptor}') != mem_path
                    or fcntl.fcntl(descriptor, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
                raise OSError('invalid managed memory reader')
            fd = os.dup(descriptor)
        else:
            fd = os.open(mem_path, os.O_RDONLY)
    except (OSError, ValueError) as exc:
        raise RuntimeError(f"无法只读打开微信进程内存：{exc}") from exc
    try:
        def read_config(address, size):
            if not any(start <= address and address + size <= end for start, end in regions):
                return None
            try:
                return os.pread(fd, size, address)
            except OSError:
                return None

        chunk_size = 4 * 1024 * 1024
        overlap = 64 * 1024
        covered = 0
        for start, end in regions:
            if remaining <= 0 or len(found) == len(pages):
                break
            cursor = start
            stats['regionsVisited'] += 1
            while cursor < end and remaining > 0 and len(found) < len(pages):
                length = min(end - cursor, chunk_size, remaining)
                try:
                    chunk = os.pread(fd, length, cursor)
                except OSError as exc:
                    stats['readErrors'] += 1
                    code = str(exc.errno or 'unknown')
                    stats['readErrorCodes'][code] = stats['readErrorCodes'].get(code, 0) + 1
                    break
                if not chunk:
                    stats['readErrors'] += 1
                    break
                remaining -= len(chunk)
                stats['bytesRead'] += len(chunk)
                stats['hexCandidates'] += sum(1 for _ in HEX_KEY_PATTERN.finditer(chunk))
                unresolved = {rel: page for rel, page in pages.items() if rel not in found}
                if profile and not stats['configObjectLimitReached']:
                    found.update(scan_config_objects(
                        chunk, cursor, profile, read_config,
                        lambda decoded: scan_hex_keys(decoded, unresolved), stats,
                    ))
                unresolved = {rel: page for rel, page in pages.items() if rel not in found}
                found.update(scan_hex_keys(chunk, unresolved))
                unresolved = {rel: page for rel, page in pages.items() if rel not in found}
                if not stats['saltCandidateLimitReached']:
                    found.update(scan_salt_keys(chunk, unresolved, stats))
                hit = chunk.find(CIPHER_MARKER)
                while hit >= 0:
                    stats['markerHits'] += 1
                    window_start = max(0, hit - overlap)
                    window_end = min(len(chunk), hit + len(CIPHER_MARKER) + overlap)
                    found.update(scan_buffer(chunk[window_start:window_end], pages))
                    if len(found) == len(pages):
                        break
                    hit = chunk.find(CIPHER_MARKER, hit + 1)
                if not marker_only:
                    found.update(scan_buffer(chunk, pages))
                # The final chunk already covers the tail. Re-reading it with
                # one-byte steps can spend the whole budget in the first map.
                cursor += len(chunk) if cursor + len(chunk) >= end else max(1, len(chunk) - overlap)
            if cursor >= end:
                covered += 1
        stats['budgetExhausted'] = remaining <= 0 and covered < len(regions)
        stats['scanComplete'] = covered == len(regions) and stats['readErrors'] == 0
        stats['stopReason'] = 'all_database_keys_verified' if len(found) == len(pages) else (
            'budget_exhausted' if stats['budgetExhausted'] else (
                'read_errors' if stats['readErrors'] else 'all_regions_visited'
            )
        )
    finally:
        os.close(fd)
    return found


def account_workspace(account: Account, root: Path | str | None = None) -> Path:
    base = secure_dir(Path(root) if root is not None else db_cache_root())
    digest = hashlib.sha256(account.account.encode("utf-8")).hexdigest()[:20]
    return secure_dir(base / digest)


def _wal_state(path: Path) -> dict:
    if not path.is_file():
        return {"size": 0, "mtime_ns": 0, "salt": "", "frames": 0}
    try:
        stat = path.stat()
        with path.open("rb") as source:
            header = source.read(WAL_HEADER_SZ)
    except OSError:
        return {"size": 0, "mtime_ns": 0, "salt": "", "frames": 0}
    frames = max(0, (int(stat.st_size) - WAL_HEADER_SZ) // WAL_FRAME_SZ)
    return {
        "size": int(stat.st_size),
        "mtime_ns": int(stat.st_mtime_ns),
        "salt": header[16:24].hex() if len(header) == WAL_HEADER_SZ else "",
        "frames": frames,
    }


def _quick_check(path: Path) -> bool:
    try:
        conn = sqlite3.connect(f"file:{path}?mode=ro&immutable=1", uri=True)
        try:
            rows = conn.execute("PRAGMA quick_check").fetchall()
        finally:
            conn.close()
        return bool(rows) and all(str(row[0]) == "ok" for row in rows)
    except sqlite3.Error:
        return False


def _wal_checksum(data: bytes, salt1: int = 0, salt2: int = 0, big_endian: bool = False):
    order = ">" if big_endian else "<"
    for offset in range(0, len(data), 8):
        left = struct.unpack(order + "I", data[offset:offset + 4])[0]
        right = struct.unpack(order + "I", data[offset + 4:offset + 8])[0]
        salt1 = (salt1 + left + salt2) & 0xFFFFFFFF
        salt2 = (salt2 + right + salt1) & 0xFFFFFFFF
    return salt1, salt2


def _page_hmac_valid(page: bytes, page_no: int, key: bytes, db_salt: bytes) -> bool:
    if len(page) != PAGE_SZ:
        return False
    salt = key[32:] if len(key) == 48 else db_salt
    if len(salt) != 16:
        return False
    mac_salt = bytes(value ^ 0x3A for value in salt)
    mac_key = _pbkdf2(key[:32], mac_salt, 2)
    mac_data = page[16:PAGE_SZ - 64] if page_no == 1 else page[:PAGE_SZ - 64]
    digest = hmac.new(mac_key, mac_data, hashlib.sha512)
    digest.update(struct.pack("<I", page_no))
    return hmac.compare_digest(digest.digest(), page[-64:])


def _committed_wal_boundary(wal_path: Path, key: bytes, db_salt: bytes) -> int:
    """Validate WAL checksums/pages and return the last committed frame index."""
    stat = wal_path.stat()
    frames = max(0, (int(stat.st_size) - WAL_HEADER_SZ) // WAL_FRAME_SZ)
    if frames <= 0:
        return -1
    with wal_path.open("rb") as wal:
        header = wal.read(WAL_HEADER_SZ)
        if len(header) != WAL_HEADER_SZ:
            return -1
        magic = struct.unpack(">I", header[:4])[0]
        if magic not in {0x377F0682, 0x377F0683}:
            raise RuntimeError("unsupported WAL header")
        big_endian = bool(magic & 1)
        calculated = _wal_checksum(header[:24], big_endian=big_endian)
        stored = struct.unpack(">II", header[24:32])
        if calculated != stored:
            raise RuntimeError("WAL header checksum failed")
        salt = header[16:24]
        checksum = stored
        last_commit = -1
        for index in range(frames):
            frame_header = wal.read(24)
            page = wal.read(PAGE_SZ)
            if len(frame_header) < 24 or len(page) < PAGE_SZ or frame_header[8:16] != salt:
                break
            page_no = struct.unpack(">I", frame_header[:4])[0]
            if page_no <= 0:
                break
            plain = decrypt_page(key, page, page_no)
            if page_no == 1:
                valid = len(key) == 48 and plain[16:18] == b"\x01\x01" or (
                    len(key) != 48 and plain[:16] == b"SQLite format 3\x00"
                )
                if not valid:
                    break
            if not _page_hmac_valid(page, page_no, key, db_salt):
                raise RuntimeError("WAL page authentication failed")
            checksum = _wal_checksum(frame_header[:8] + plain, *checksum, big_endian=big_endian)
            if checksum != struct.unpack(">II", frame_header[16:24]):
                break
            if int.from_bytes(frame_header[4:8], "big"):
                last_commit = index
        return last_commit


def merge_wal(
    destination: Path,
    wal_path: Path,
    key: bytes,
    *,
    from_frame: int = 0,
    expected_salt: str = "",
    db_salt: bytes = b"",
) -> int:
    """Apply encrypted WCDB WAL frames to a decrypted main-library copy."""
    if not wal_path.is_file():
        return 0
    wal_size = wal_path.stat().st_size
    if wal_size <= WAL_HEADER_SZ:
        return 0
    frame_count = (wal_size - WAL_HEADER_SZ) // WAL_FRAME_SZ
    last_commit = _committed_wal_boundary(wal_path, key, db_salt)
    if last_commit < 0:
        return 0
    max_page = 0
    with destination.open("r+b") as target, wal_path.open("rb") as wal:
        header = wal.read(WAL_HEADER_SZ)
        salt = header[16:24]
        if expected_salt and salt.hex() != str(expected_salt):
            raise RuntimeError("WAL generation changed")
        wal.seek(WAL_HEADER_SZ + last_commit * WAL_FRAME_SZ + 4)
        committed_pages = int.from_bytes(wal.read(4), 'big')
        if committed_pages <= 0:
            raise RuntimeError('WAL commit page count invalid')
        for index in range(max(0, int(from_frame)), min(frame_count, last_commit + 1)):
            wal.seek(WAL_HEADER_SZ + index * WAL_FRAME_SZ)
            frame_header = wal.read(24)
            page = wal.read(PAGE_SZ)
            if len(frame_header) < 24 or len(page) < PAGE_SZ:
                break
            if frame_header[8:16] != salt:
                continue
            page_no = struct.unpack(">I", frame_header[:4])[0]
            if page_no <= 0:
                continue
            plain = decrypt_page(key, page, page_no)
            if page_no == 1:
                if len(key) == 48:
                    if plain[16:18] != b"\x01\x01":
                        continue
                elif plain[:16] != b"SQLite format 3\x00":
                    continue
            target.seek((page_no - 1) * PAGE_SZ)
            target.write(plain)
            max_page = max(max_page, page_no)
        target.flush()
        target.seek(0)
        page1 = target.read(PAGE_SZ)
        if len(page1) == PAGE_SZ:
            header_pages = struct.unpack(">I", page1[28:32])[0]
            pages = committed_pages
            if pages != header_pages:
                target.seek(28)
                target.write(struct.pack(">I", pages))
            target.truncate(pages * PAGE_SZ)
    return last_commit + 1


def refresh_database(source: Path, destination: Path, key: bytes) -> bool:
    """Rebuild or incrementally merge one encrypted database and its WAL."""
    if not source.is_file():
        return False
    source_stat = source.stat()
    try:
        with source.open("rb") as source_file:
            db_salt = source_file.read(16)
    except OSError:
        return False
    wal_path = source.with_name(source.name + "-wal")
    wal = _wal_state(wal_path)
    destination.parent.mkdir(parents=True, exist_ok=True)
    stamp_path = destination.with_name(destination.name + ".stamp.json")
    try:
        stamp = json.loads(stamp_path.read_text("utf-8"))
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        stamp = {}

    same_main = (
        stamp.get("source_size") == int(source_stat.st_size)
        and stamp.get("source_mtime_ns") == int(source_stat.st_mtime_ns)
    )
    same_generation = (
        bool(wal.get("salt"))
        and stamp.get("wal_salt") == wal.get("salt")
        and int(stamp.get("wal_frames") or 0) <= int(wal.get("frames") or 0)
    )
    can_increment = (
        destination.is_file()
        and same_main
        and same_generation
        and int(wal.get("frames") or 0) >= int(stamp.get("applied_frames") or 0)
    )
    if can_increment and int(wal.get("frames") or 0) > int(stamp.get("applied_frames") or 0):
        incremental = destination.with_name(
            destination.name + f".{os.getpid()}.{time.time_ns()}.wal.tmp"
        )
        try:
            shutil.copy2(destination, incremental)
            committed = merge_wal(
                incremental,
                wal_path,
                key,
                from_frame=int(stamp.get("applied_frames") or 0),
                expected_salt=str(stamp.get("wal_salt") or ""),
                db_salt=db_salt,
            )
            if _quick_check(incremental):
                os.replace(incremental, destination)
                stamp.update({
                    "wal_size": int(wal.get("size") or 0),
                    "wal_mtime_ns": int(wal.get("mtime_ns") or 0),
                    "wal_frames": int(wal.get("frames") or 0),
                    "applied_frames": int(committed),
                })
                stamp_path.write_text(json.dumps(stamp, sort_keys=True), "utf-8")
                return True
        except (OSError, RuntimeError, sqlite3.Error):
            pass
        finally:
            try:
                incremental.unlink()
            except OSError:
                pass
    if can_increment and same_main and int(wal.get("frames") or 0) == int(stamp.get("applied_frames") or 0):
        return False

    temporary = destination.with_name(
        destination.name + f".{os.getpid()}.{time.time_ns()}.tmp"
    )
    try:
        decrypt_database(source, temporary, key)
        applied = merge_wal(
            temporary,
            wal_path,
            key,
            expected_salt=str(wal.get("salt") or ""),
            db_salt=db_salt,
        )
        if not _quick_check(temporary):
            raise RuntimeError("SQLCipher snapshot quick_check failed")
        os.replace(temporary, destination)
        stamp = {
            "source_size": int(source_stat.st_size),
            "source_mtime_ns": int(source_stat.st_mtime_ns),
            "wal_size": int(wal.get("size") or 0),
            "wal_mtime_ns": int(wal.get("mtime_ns") or 0),
            "wal_salt": str(wal.get("salt") or ""),
            "wal_frames": int(wal.get("frames") or 0),
            "applied_frames": applied,
        }
        stamp_path.write_text(json.dumps(stamp, sort_keys=True), "utf-8")
        return True
    finally:
        try:
            temporary.unlink()
        except OSError:
            pass


def refresh_account(account: Account, keys: dict[str, bytes], workdir: Path) -> int:
    changed = 0
    for rel, key in keys.items():
        if refresh_database(account.db_storage / rel, workdir / rel, key):
            changed += 1
    return changed


def decrypt_account(
    account: Account,
    keys: dict[str, bytes],
    *,
    cache_root: Path | str | None = None,
) -> Path:
    work = account_workspace(account, cache_root)
    refresh_account(account, keys, work)
    return work


def _decode_zstd(content: bytes) -> bytes | None:
    try:
        import zstandard
    except ImportError:
        return None
    limit = 4 * 1024 * 1024
    try:
        params = zstandard.get_frame_parameters(content)
        size = params.content_size
        if not 0 < size <= limit or params.window_size > limit:
            return None
        decoded = zstandard.ZstdDecompressor().decompress(
            content, max_output_size=limit, allow_extra_data=False,
        )
        return decoded if len(decoded) == size else None
    except (zstandard.ZstdError, TypeError, AttributeError):
        # 旧版系统包若不支持拒绝尾随数据，保留占位符，不能退回宽松解码。
        return None


def _friendly_text(content, mtype: str) -> str:
    if isinstance(content, bytes):
        if content.startswith(bytes.fromhex("28b52ffd")):
            content = _decode_zstd(content)
            if content is None:
                return f"[{mtype}]"
        try:
            text = content.decode("utf-8")
        except UnicodeDecodeError:
            text = ""
        if text:
            if b"\x01\x00" in content:
                text = text.split("\x01", 1)[0]
            return text.strip() or f"[{mtype}]"
        return f"[{mtype}]"
    text = str(content or "").strip()
    return text or f"[{mtype}]"


def read_sessions(workdir: Path, limit: int = 200, *, strict: bool = False) -> list[dict]:
    db = workdir / "session" / "session.db"
    if not db.is_file():
        return []
    conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute(
            "SELECT username, unread_count, summary, last_timestamp, "
            "last_msg_sender, last_sender_display_name "
            "FROM SessionTable WHERE is_hidden=0 "
            "ORDER BY sort_timestamp DESC LIMIT ?",
            (max(1, int(limit)),),
        ).fetchall()
    except sqlite3.Error:
        if strict:
            raise
        return []
    finally:
        conn.close()
    return [{
        "username": row["username"],
        "unread": int(row["unread_count"] or 0),
        "summary": str(row["summary"] or ""),
        "last_time": int(row["last_timestamp"] or 0),
        "last_sender": str(row["last_sender_display_name"] or row["last_msg_sender"] or ""),
    } for row in rows]


def read_messages(
    workdir: Path,
    user: str,
    limit: int = 100,
    *,
    strict: bool = False,
) -> list[dict]:
    # The suffix is an external WeChat schema identifier, not a security hash.
    table_digest = hashlib.new("MD5".lower(), user.encode("utf-8"), usedforsecurity=False)
    table = "Msg_" + table_digest.hexdigest()
    rows: list[dict] = []
    limit = max(1, int(limit))
    message_dir = workdir / "message"
    if not message_dir.is_dir():
        return rows
    type_names = {1: "文本", 3: "图片", 34: "语音", 43: "视频", 47: "动画表情", 48: "位置", 49: "文件/链接/卡片", 10000: "系统消息", 11000: "动画表情"}
    for db in sorted(message_dir.glob("message_*.db")):
        conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
        conn.row_factory = sqlite3.Row
        try:
            exists = conn.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",
                (table,),
            ).fetchone()
            if not exists:
                continue
            names = {}
            try:
                names = {int(r["rowid"]): str(r["user_name"] or "") for r in conn.execute("SELECT rowid, user_name FROM Name2Id")}
            except sqlite3.Error:
                pass
            selected = conn.execute(
                "SELECT local_id, local_type, real_sender_id, create_time, "
                "message_content, compress_content, sort_seq FROM " + table + " "
                "ORDER BY sort_seq DESC, local_id ASC LIMIT ?",
                (limit,),
            ).fetchall()
            for row in reversed(selected):
                mtype = type_names.get(int(row["local_type"] or 0), str(row["local_type"] or ""))
                sender_id = int(row["real_sender_id"] or 0)
                rows.append({
                    "username": user,
                    "local_id": int(row["local_id"]),
                    "msg_id": f"{user}:{db.name}:{int(row['local_id'])}",
                    "type": mtype,
                    "sender_id": sender_id,
                    "sender_username": names.get(sender_id, ""),
                    "create_time": int(row["create_time"] or 0),
                    "content": row["message_content"],
                    "compressed": row["compress_content"],
                    "sort_seq": int(row["sort_seq"] or 0),
                    "shard": db.name,
                })
            # 先按全局游标截取，避免每个分片分别解压最多 limit 个 4 MiB 帧。
            rows.sort(key=lambda item: (item["sort_seq"], item["local_id"]))
            del rows[:-limit]
        except sqlite3.Error:
            if strict:
                raise
            continue
        finally:
            conn.close()
    for item in rows:
        mtype = item["type"]
        compressed = item.pop("compressed")
        content = _friendly_text(item["content"], mtype)
        if content == f"[{mtype}]" and compressed:
            content = _friendly_text(compressed, mtype)
        item["content"] = content
    return rows


def decrypt_database(source: Path, destination: Path, key: bytes) -> None:
    with source.open("rb") as source_file:
        first = source_file.read(PAGE_SZ)
    if not verify_key(key, first):
        raise RuntimeError("SQLCipher 密钥与数据库不匹配")
    logical_pages = struct.unpack_from('>I', decrypt_page(key, first, 1), 28)[0]
    destination.parent.mkdir(parents=True, exist_ok=True)
    with source.open("rb") as src, destination.open("wb") as dst:
        page_no = 1
        while True:
            page = src.read(PAGE_SZ)
            if not page:
                break
            if len(page) < PAGE_SZ:
                page = page.ljust(PAGE_SZ, b"\x00")
            if logical_pages and page_no > logical_pages and not any(page):
                dst.write(page)
            else:
                dst.write(decrypt_page(key, page, page_no))
            page_no += 1


def open_readonly_copy(source: Path, key: bytes) -> sqlite3.Connection:
    digest = hashlib.sha256(str(source).encode("utf-8")).hexdigest()[:20]
    work = secure_dir(db_cache_root() / "adhoc" / digest)
    target = work / source.name
    refresh_database(source, target, key)
    conn = sqlite3.connect(f"file:{target}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    return conn


def clean_copy(conn: sqlite3.Connection) -> None:
    conn.close()
