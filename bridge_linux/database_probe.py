"""One-shot database verification using disposable anonymous memory files."""

from __future__ import annotations

import hashlib
import os
import sqlite3
import struct
from pathlib import Path

from .db import (PAGE_SZ, SEARCH_INDEX_DATABASES, _page_hmac_valid, decrypt_database,
                 decrypt_page, merge_wal, message_database_paths)


MAX_SNAPSHOT_BYTES = 256 * 1024 * 1024
FILEHELPER_TABLE = 'Msg_' + hashlib.md5(b'filehelper', usedforsecurity=False).hexdigest()


def verify_databases(account, keys: dict[str, bytes]) -> dict:
    result = {'ok': False, 'checked': 0, 'passed': 0, 'failures': [],
              'sessionRows': 0, 'filehelperRowsChecked': 0,
              'filehelperTextRows': 0, 'filehelperSendersResolved': 0,
              'unusedZeroTailPages': 0,
              'plaintextFilesSaved': False, 'bodyLogged': False,
              'snapshotStorage': 'anonymous-memory'}
    if not hasattr(os, 'memfd_create'):
        return {**result, 'reason': 'anonymous_memory_unavailable'}
    passed_paths = set()
    for relative, key in keys.items():
        descriptor = None
        connection = None
        result['checked'] += 1
        reason = 'snapshot_failed'
        page_number = None
        try:
            source = account.db_storage / relative
            wal = source.with_name(source.name + '-wal')
            total = source.stat().st_size + (wal.stat().st_size if wal.exists() else 0)
            if total > MAX_SNAPSHOT_BYTES:
                raise ValueError('snapshot_limit')
            reason = 'page_authentication_failed'
            with source.open('rb') as handle:
                first = handle.read(PAGE_SZ)
                salt = first[:16]
                if not _page_hmac_valid(first, 1, key, salt):
                    page_number = 1
                    raise RuntimeError('authentication')
                logical_pages = struct.unpack_from('>I', decrypt_page(key, first, 1), 28)[0]
                handle.seek(0)
                number = 1
                while page := handle.read(PAGE_SZ):
                    if logical_pages and number > logical_pages and len(page) == PAGE_SZ and not any(page):
                        result['unusedZeroTailPages'] += 1
                        number += 1
                        continue
                    if len(page) != PAGE_SZ or not _page_hmac_valid(page, number, key, salt):
                        page_number = number
                        raise RuntimeError('authentication')
                    number += 1
            descriptor = os.memfd_create('whale-db-verification', os.MFD_CLOEXEC)
            os.fchmod(descriptor, 0o600)
            destination = Path(f'/proc/self/fd/{descriptor}')
            reason = 'decrypt_or_wal_failed'
            decrypt_database(source, destination, key)
            merge_wal(destination, wal, key, db_salt=salt)
            size = os.fstat(descriptor).st_size
            if size > MAX_SNAPSHOT_BYTES:
                raise ValueError('snapshot_limit')
            payload = bytearray(os.pread(descriptor, size, 0))
            if len(payload) != size or payload[:16] != b'SQLite format 3\x00':
                raise RuntimeError('snapshot_header')
            # WAL is already applied to this private snapshot. deserialize()
            # must not try to open a WAL for an anonymous database.
            payload[18:20] = b'\x01\x01'
            connection = sqlite3.connect(':memory:')
            connection.deserialize(payload)
            connection.execute('PRAGMA trusted_schema=OFF')
            connection.execute('PRAGMA query_only=ON')
            reason = 'sqlite_integrity_failed'
            if connection.execute('PRAGMA quick_check').fetchall() != [('ok',)]:
                raise RuntimeError('integrity')
            reason = 'message_schema_failed'
            tables = {r[0] for r in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            session_rows = 0
            rows = []
            senders = set()
            if relative == 'session/session.db':
                session_rows = connection.execute('SELECT count(*) FROM SessionTable').fetchone()[0]
            if FILEHELPER_TABLE in tables:
                rows = connection.execute(
                    f'SELECT local_type, real_sender_id, message_content FROM {FILEHELPER_TABLE} '
                    'ORDER BY sort_seq DESC LIMIT 50'
                ).fetchall()
                senders = {r[0] for r in connection.execute('SELECT rowid FROM Name2Id WHERE user_name <> ?', ('',))}
            result['sessionRows'] += int(session_rows)
            result['filehelperRowsChecked'] += len(rows)
            result['filehelperTextRows'] += sum(int(r[0] or 0) == 1 and bool(r[2]) for r in rows)
            result['filehelperSendersResolved'] += sum(r[1] in senders for r in rows)
            result['passed'] += 1
            passed_paths.add(relative)
        except ValueError:
            result['failures'].append({'database': relative, 'reason': 'snapshot_limit'})
        except (OSError, RuntimeError, sqlite3.Error) as exc:
            failure = {'database': relative, 'reason': reason}
            if page_number is not None:
                failure['pageNumber'] = page_number
            if isinstance(exc, sqlite3.Error):
                failure['sqliteErrorName'] = getattr(exc, 'sqlite_errorname', 'unknown')
                detail = str(exc).casefold()
                if 'no such tokenizer' in detail:
                    failure['reason'] = 'fts_tokenizer_unavailable'
                elif 'no such module' in detail:
                    failure['reason'] = 'sqlite_module_unavailable'
                elif 'unsafe use' in detail:
                    failure['reason'] = 'sqlite_schema_restricted'
            result['failures'].append(failure)
        finally:
            if connection is not None:
                connection.close()
            if descriptor is not None:
                os.close(descriptor)
    result['ok'] = bool(keys) and result['passed'] == len(keys)
    shards = message_database_paths(keys)
    result['messageReadReady'] = (
        'session/session.db' in passed_paths and bool(shards) and shards <= passed_paths
    )
    result['filehelperReadVerified'] = (
        result['messageReadReady'] and result['filehelperTextRows'] > 0
        and result['filehelperRowsChecked'] == result['filehelperSendersResolved']
    )
    result['optionalSearchIndexIssues'] = [
        failure for failure in result['failures']
        if failure['database'] in SEARCH_INDEX_DATABASES
        and failure['reason'] in {'fts_tokenizer_unavailable', 'sqlite_module_unavailable'}
    ]
    result['reason'] = 'database_snapshots_verified' if result['ok'] else 'database_verification_failed'
    return result
