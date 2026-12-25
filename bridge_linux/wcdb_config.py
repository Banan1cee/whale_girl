"""Read-only CipherConfig layout for one fingerprinted Linux client binary."""

from __future__ import annotations

import hashlib
import os
import struct
from dataclasses import dataclass
from pathlib import Path


CLIENT_SHA256 = 'a1ca2063839833af48b15f1f9042399c71425fa37a369a4b50d7010b70fe2018'
CONFIG_VTABLE_RVA = 0xaa13b40
CONFIG_MASK = bytes.fromhex('d2c7442458020000004889442450488b450048844c2448488944254048584c24')


@dataclass(frozen=True)
class ConfigProfile:
    vtable: int


def load_profile(pid: int) -> ConfigProfile | None:
    executable = Path(os.readlink(f'/proc/{pid}/exe'))
    with executable.open('rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != CLIENT_SHA256:
            return None
    for line in Path(f'/proc/{pid}/maps').read_text('utf-8').splitlines():
        fields = line.split(maxsplit=5)
        if len(fields) != 6 or int(fields[2], 16) != 0:
            continue
        if fields[5] != str(executable) or 'r' not in fields[1]:
            continue
        base = int(fields[0].split('-', 1)[0], 16)
        return ConfigProfile(base + CONFIG_VTABLE_RVA)
    return None


def scan_config_objects(buffer: bytes, start: int, profile: ConfigProfile,
                        read, verify_candidates, diagnostics: dict) -> dict:
    """Follow only verified-vtable objects; callers bound all remote reads."""
    for name in ('configObjects', 'configBlobs', 'configReadErrors', 'configBytesRead'):
        diagnostics.setdefault(name, 0)
    diagnostics.setdefault('configObjectLimitReached', False)
    found = {}
    needle = struct.pack('<Q', profile.vtable)
    offset = buffer.find(needle)
    while offset >= 0:
        address = start + offset
        if address % 8 == 0:
            if diagnostics['configObjects'] >= 256:
                diagnostics['configObjectLimitReached'] = True
                break
            diagnostics['configObjects'] += 1
            header = read(address, 0xb0)
            if header is None or len(header) != 0xb0 or header[:8] != needle:
                diagnostics['configReadErrors'] += 1
            else:
                # Constructor 0x87f3460 and accessors 0x87ba0a0/0x87b9d00:
                # two Data buffers at object+0x10 and object+0x90.
                for field in (0x10, 0x90):
                    pointer, length = struct.unpack_from('<QQ', header, field + 8)
                    if not 32 <= length <= 4096 or pointer < 0x10000:
                        continue
                    blob = read(pointer, length)
                    if blob is None or len(blob) != length:
                        diagnostics['configReadErrors'] += 1
                        continue
                    diagnostics['configBlobs'] += 1
                    diagnostics['configBytesRead'] += length
                    decoded = bytes(value ^ CONFIG_MASK[i % len(CONFIG_MASK)] for i, value in enumerate(blob))
                    found.update(verify_candidates(decoded))
        offset = buffer.find(needle, offset + 8)
    return found
