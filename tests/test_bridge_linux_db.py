import hashlib
import hmac
import os
import sqlite3
import struct
import sys
import time
import unittest
from unittest import mock
from pathlib import Path

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

from bridge_linux.db import (
    PAGE_SZ,
    RESERVE_SZ,
    WAL_FRAME_SZ,
    WAL_HEADER_SZ,
    _quick_check,
    db_page_map,
    find_accounts,
    merge_wal,
    read_messages,
    refresh_database,
    scan_buffer,
    scan_hex_keys,
    scan_process_memory,
    scan_salt_keys,
)


ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / "artifacts" / "bridge-linux-tests"


def artifact_dir(name):
    path = ARTIFACTS / f"{name}-{time.time_ns()}"
    path.mkdir(parents=True, exist_ok=True)
    return path


def encrypt_page(key, page, page_no, salt):
    page = page.ljust(PAGE_SZ, b"\x00")[:PAGE_SZ]
    if page_no == 1:
        header = salt
        data = page[16:PAGE_SZ - RESERVE_SZ]
    else:
        header = page[:PAGE_SZ - RESERVE_SZ]
        data = header
    iv = os.urandom(16)
    encryptor = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    encrypted = encryptor.update(data) + encryptor.finalize()
    mac_salt = bytes(value ^ 0x3A for value in salt)
    mac_key = hashlib.pbkdf2_hmac("sha512", key, mac_salt, 2, dklen=32)
    mac_data = encrypted + iv
    digest = hmac.new(mac_key, mac_data, hashlib.sha512)
    digest.update(struct.pack("<I", page_no))
    ciphertext = encrypted + iv + digest.digest()
    return salt + ciphertext if page_no == 1 else ciphertext


def encrypt_database(source, destination, key, salt):
    payload = Path(source).read_bytes()
    output = bytearray()
    pages = (len(payload) + PAGE_SZ - 1) // PAGE_SZ
    for page_no in range(1, pages + 1):
        page = payload[(page_no - 1) * PAGE_SZ: page_no * PAGE_SZ]
        output.extend(encrypt_page(key, page, page_no, salt))
    Path(destination).write_bytes(output)


def encrypt_wal(source, destination, key, salt):
    payload = Path(source).read_bytes()
    header = bytearray(payload[:WAL_HEADER_SZ])
    header[16:24] = salt[:8]
    output = bytearray(header)
    frames = (len(payload) - WAL_HEADER_SZ) // WAL_FRAME_SZ
    for index in range(frames):
        start = WAL_HEADER_SZ + index * WAL_FRAME_SZ
        frame = bytearray(payload[start:start + WAL_FRAME_SZ])
        page_no = struct.unpack(">I", frame[:4])[0]
        frame[8:16] = salt[:8]
        frame[24:] = encrypt_page(key, frame[24:], page_no, salt)
        output.extend(frame)
    Path(destination).write_bytes(output)


def wal_checksum(data, left=0, right=0):
    for offset in range(0, len(data), 8):
        x = struct.unpack("<I", data[offset:offset + 4])[0]
        y = struct.unpack("<I", data[offset + 4:offset + 8])[0]
        left = (left + x + right) & 0xFFFFFFFF
        right = (right + y + left) & 0xFFFFFFFF
    return left, right


def header_only_database():
    page = bytearray(PAGE_SZ)
    page[:16] = b"SQLite format 3\x00"
    page[16:18] = struct.pack(">H", PAGE_SZ)
    page[18] = page[19] = 1
    page[20] = RESERVE_SZ
    page[21], page[22], page[23] = 64, 32, 32
    page[28:32] = struct.pack(">I", 1)
    page[44:48] = struct.pack(">I", 4)
    page[56:60] = struct.pack(">I", 1)
    page[100] = 0x0D
    page[105:107] = struct.pack(">H", PAGE_SZ - RESERVE_SZ)
    return page


def build_wal(pages, key, salt):
    header = bytearray(WAL_HEADER_SZ)
    header[:4] = struct.pack(">I", 0x377F0682)
    header[4:8] = struct.pack(">I", 3007000)
    header[8:12] = struct.pack(">I", PAGE_SZ)
    header[12:16] = struct.pack(">I", 1)
    header[16:24] = salt[:8]
    header[24:32] = struct.pack(">II", *wal_checksum(header[:24]))
    checksum = struct.unpack(">II", header[24:32])
    output = bytearray(header)
    for page_no, page, commit in pages:
        plain = bytearray(page).ljust(PAGE_SZ, b"\x00")[:PAGE_SZ]
        frame_header = bytearray(24)
        frame_header[:4] = struct.pack(">I", page_no)
        frame_header[4:8] = struct.pack(">I", commit)
        frame_header[8:16] = salt[:8]
        checksum = wal_checksum(frame_header[:8] + plain, *checksum)
        frame_header[16:24] = struct.pack(">II", *checksum)
        output.extend(frame_header)
        output.extend(encrypt_page(key, plain, page_no, salt))
    return bytes(output)


@unittest.skipUnless(sys.platform == "linux", "requires Linux process and anonymous file APIs")
class BridgeLinuxDbTests(unittest.TestCase):
    def test_snapshot_integrity_check_does_not_create_wal_sidecars(self):
        from bridge_linux.db import _quick_check
        work = artifact_dir('immutable-snapshot-check')
        database = work / 'fixture.db'
        connection = sqlite3.connect(database)
        connection.execute('PRAGMA journal_mode=WAL')
        connection.execute('CREATE TABLE fixture (value TEXT)')
        connection.close()
        self.assertTrue(_quick_check(database))
        self.assertFalse(database.with_name(database.name + '-wal').exists())
        self.assertFalse(database.with_name(database.name + '-shm').exists())

    def test_bridge_does_not_load_custom_tokenizer_indexes(self):
        from bridge_linux.db import bridge_snapshot_keys, message_database_paths
        keys = {
            'session/session.db': b'session', 'message/message_0.db': b'message',
            'contact/contact.db': b'contact', 'contact/contact_fts.db': b'contact-index',
            'favorite/favorite_fts.db': b'favorite-index', 'message/message_fts.db': b'message-index',
        }
        self.assertEqual(set(bridge_snapshot_keys(keys)), {
            'session/session.db', 'message/message_0.db', 'contact/contact.db',
        })
        self.assertEqual(message_database_paths(keys), {'message/message_0.db'})
        self.assertEqual(message_database_paths(['message/message_fts.db', 'message/message_0.db.bad']), set())

    def test_missing_fts_tokenizer_does_not_hide_verified_message_readiness(self):
        from bridge_linux import database_probe
        from bridge_linux.db import Account
        work = artifact_dir('message-readiness')
        storage = work / 'wxid_test_probe' / 'db_storage'
        key, salt = os.urandom(32), os.urandom(16)
        keys = {'session/session.db': key, 'message/message_0.db': key, 'favorite/favorite_fts.db': key}
        for rel in keys:
            path = storage / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(encrypt_page(key, header_only_database(), 1, salt))

        def fake_connection(kind):
            connection = mock.Mock()
            def execute(sql, *args):
                response = mock.Mock()
                if sql == 'PRAGMA quick_check':
                    if kind == 'fts':
                        raise sqlite3.OperationalError('no such tokenizer: fixture')
                    response.fetchall.return_value = [('ok',)]
                elif 'sqlite_master' in sql:
                    response.__iter__ = mock.Mock(return_value=iter(
                        [('SessionTable',)] if kind == 'session' else [(database_probe.FILEHELPER_TABLE,)]
                    ))
                elif 'count(*)' in sql:
                    response.fetchone.return_value = (7,)
                elif 'SELECT local_type' in sql:
                    response.fetchall.return_value = [(1, 1, 'fixture message')]
                elif 'SELECT rowid' in sql:
                    response.__iter__ = mock.Mock(return_value=iter([(1,)]))
                return response
            connection.execute.side_effect = execute
            return connection

        with mock.patch.object(database_probe.sqlite3, 'connect', side_effect=[
            fake_connection('session'), fake_connection('message'), fake_connection('fts'),
        ]):
            result = database_probe.verify_databases(Account(work, 'wxid_test_probe'), keys)
        self.assertFalse(result['ok'])
        self.assertTrue(result['messageReadReady'])
        self.assertTrue(result['filehelperReadVerified'])
        self.assertEqual(result['optionalSearchIndexIssues'][0]['database'], 'favorite/favorite_fts.db')
        self.assertEqual(result['sessionRows'], 7)

    def test_database_probe_accepts_unused_zero_tail_and_preserves_source(self):
        from bridge_linux.database_probe import verify_databases
        from bridge_linux.db import Account
        work = artifact_dir('zero-preallocation')
        storage = work / 'wxid_test_probe' / 'db_storage'
        storage.mkdir(parents=True)
        key, salt = os.urandom(32), os.urandom(16)
        payload = encrypt_page(key, header_only_database(), 1, salt) + bytes(PAGE_SZ * 3)
        source = storage / 'fixture.db'
        source.write_bytes(payload)
        result = verify_databases(Account(work, 'wxid_test_probe'), {'fixture.db': key})
        self.assertTrue(result['ok'], result)
        self.assertEqual(source.read_bytes(), payload)

    def test_wal_commit_page_count_does_not_expand_to_preallocated_file_size(self):
        work = artifact_dir('wal-preallocation')
        key, salt = os.urandom(32), os.urandom(16)
        destination = work / 'snapshot.db'
        destination.write_bytes(header_only_database() + bytes(PAGE_SZ * 7))
        wal = work / 'fixture.db-wal'
        wal.write_bytes(build_wal([(1, header_only_database(), 1)], key, salt))
        merge_wal(destination, wal, key, db_salt=salt)
        self.assertEqual(destination.stat().st_size, PAGE_SZ)
        self.assertEqual(struct.unpack_from('>I', destination.read_bytes(), 28)[0], 1)

    def test_database_probe_does_not_skip_zero_page_inside_logical_database(self):
        from bridge_linux.database_probe import verify_databases
        from bridge_linux.db import Account
        work = artifact_dir('zero-active-page')
        storage = work / 'wxid_test_probe' / 'db_storage'
        storage.mkdir(parents=True)
        key, salt = os.urandom(32), os.urandom(16)
        first = header_only_database()
        struct.pack_into('>I', first, 28, 2)
        (storage / 'fixture.db').write_bytes(encrypt_page(key, first, 1, salt) + bytes(PAGE_SZ))
        result = verify_databases(Account(work, 'wxid_test_probe'), {'fixture.db': key})
        self.assertFalse(result['ok'])
        self.assertEqual(result['failures'][0]['pageNumber'], 2)

    def test_database_probe_reports_missing_tokenizer_without_raw_error_text(self):
        from bridge_linux import database_probe
        from bridge_linux.db import Account
        work = artifact_dir('fts-probe')
        storage = work / 'wxid_test_probe' / 'db_storage'
        storage.mkdir(parents=True)
        key, salt = os.urandom(32), os.urandom(16)
        (storage / 'fixture.db').write_bytes(encrypt_page(key, header_only_database(), 1, salt))
        connection = mock.Mock()
        def execute(sql):
            if sql == 'PRAGMA quick_check':
                raise sqlite3.OperationalError('no such tokenizer: private-fixture-name')
            return mock.Mock()
        connection.execute.side_effect = execute
        with mock.patch.object(database_probe.sqlite3, 'connect', return_value=connection):
            result = database_probe.verify_databases(Account(work, 'wxid_test_probe'), {'fixture.db': key})
        self.assertEqual(result['failures'][0]['reason'], 'fts_tokenizer_unavailable')
        self.assertNotIn('private-fixture-name', str(result))

    def test_database_probe_verifies_encrypted_page_without_plaintext_files(self):
        from bridge_linux.database_probe import verify_databases
        from bridge_linux.db import Account
        work = artifact_dir('anonymous-db-probe')
        storage = work / 'wxid_test_probe' / 'db_storage'
        storage.mkdir(parents=True)
        key, salt = os.urandom(32), os.urandom(16)
        source = storage / 'fixture.db'
        source.write_bytes(encrypt_page(key, header_only_database(), 1, salt))
        original = source.read_bytes()
        result = verify_databases(Account(work, 'wxid_test_probe'), {'fixture.db': key})
        self.assertTrue(result['ok'], result)
        self.assertEqual(result['passed'], 1)
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(list(storage.iterdir()), [source])
        self.assertFalse(result['plaintextFilesSaved'])

    def test_database_probe_rejects_tampered_later_pages(self):
        from bridge_linux.database_probe import verify_databases
        from bridge_linux.db import Account
        work = artifact_dir('anonymous-db-probe-tampered')
        storage = work / 'wxid_test_probe' / 'db_storage'
        storage.mkdir(parents=True)
        key, salt = os.urandom(32), os.urandom(16)
        first = encrypt_page(key, header_only_database(), 1, salt)
        second = bytearray(encrypt_page(key, bytes(PAGE_SZ), 2, salt))
        second[100] ^= 1
        (storage / 'fixture.db').write_bytes(first + second)
        result = verify_databases(Account(work, 'wxid_test_probe'), {'fixture.db': key})
        self.assertFalse(result['ok'])
        self.assertEqual(result['failures'], [{'database': 'fixture.db', 'reason': 'page_authentication_failed', 'pageNumber': 2}])

    def test_encoded_linux_config_key_passes_real_page_hmac(self):
        from bridge_linux.wcdb_config import ConfigProfile, CONFIG_MASK, scan_config_objects
        key, salt = os.urandom(32), os.urandom(16)
        page = encrypt_page(key, header_only_database(), 1, salt)
        plain = b"x'" + (key + salt).hex().encode() + b"'"
        encoded = bytes(v ^ CONFIG_MASK[i % len(CONFIG_MASK)] for i, v in enumerate(plain))
        profile = ConfigProfile(0x10004000)
        header = bytearray(0xb0)
        struct.pack_into('<Q', header, 0, profile.vtable)
        struct.pack_into('<QQ', header, 0x18, 0x20000000, len(encoded))
        memory = {0x40000000: bytes(header), 0x20000000: encoded}
        stats = {}
        result = scan_config_objects(bytes(header), 0x40000000, profile,
                                     lambda address, size: memory.get(address),
                                     lambda decoded: scan_hex_keys(decoded, {'fixture.db': page}), stats)
        self.assertEqual(result, {'fixture.db': key})
        self.assertEqual(scan_hex_keys(encoded, {'fixture.db': page}), {})

    def test_salt_nearby_binary_key_is_verified_without_alignment(self):
        key, salt = os.urandom(32), os.urandom(16)
        page = encrypt_page(key, header_only_database(), 1, salt)
        stats = {}
        payload = b'odd' + key + salt + bytes(20)
        self.assertEqual(scan_salt_keys(payload, {'message.db': page}, stats), {'message.db': key})
        self.assertGreater(stats['saltHits'], 0)
        self.assertGreater(stats['saltCandidates'], 0)

    def test_salt_nearby_wrong_key_is_rejected(self):
        key, salt = os.urandom(32), os.urandom(16)
        page = encrypt_page(key, header_only_database(), 1, salt)
        self.assertEqual(scan_salt_keys(salt + os.urandom(64), {'message.db': page}, {}), {})

    def test_salt_candidate_limit_is_explicit(self):
        key, salt = os.urandom(32), os.urandom(16)
        page = encrypt_page(key, header_only_database(), 1, salt)
        stats = {'saltCandidates': 32768}
        self.assertEqual(scan_salt_keys(salt + key, {'message.db': page}, stats), {})
        self.assertTrue(stats['saltCandidateLimitReached'])

    def test_vvar_mappings_are_excluded_but_vdso_is_read(self):
        from bridge_linux import db
        maps = '\n'.join([
            '1000-2000 r--p 00000000 00:00 0 [vvar]',
            '2000-3000 r--p 00000000 00:00 0 [vvar_vclock]',
            '3000-4000 r-xp 00000000 00:00 0 [vdso]',
        ])
        with mock.patch.object(db.Path, 'read_text', return_value=maps):
            self.assertEqual(db._readable_regions(123), [(0x3000, 0x4000)])

    def test_heap_and_anonymous_writable_maps_precede_file_images(self):
        from bridge_linux import db
        maps = '\n'.join([
            '1000-9000 r-xp 00000000 08:01 1 /opt/wechat/wechat',
            'a000-b000 rw-p 00000000 00:00 0',
            'c000-e000 rw-p 00000000 00:00 0 [heap]',
            'f000-10000 rw-p 00000000 08:01 1 /opt/wechat/wechat',
            '11000-12000 ---p 00000000 00:00 0',
        ])
        with mock.patch.object(db.Path, 'read_text', return_value=maps):
            self.assertEqual(db._readable_regions(123), [
                (0xc000, 0xe000), (0xa000, 0xb000),
                (0xf000, 0x10000), (0x1000, 0x9000),
            ])

    def test_memory_region_tail_does_not_consume_budget_repeatedly(self):
        from bridge_linux import db
        stats = {}
        with mock.patch.object(db, 'db_page_map', return_value={'fixture.db': bytes(PAGE_SZ)}), \
             mock.patch.object(db, '_readable_regions', return_value=[(100, 200), (300, 400)]), \
             mock.patch.object(db.os, 'open', return_value=42), \
             mock.patch.object(db.os, 'close'), \
             mock.patch.object(db.os, 'pread', side_effect=lambda fd, size, offset: bytes(size)) as read, \
             mock.patch.object(db, 'scan_hex_keys', return_value={}):
            scan_process_memory(123, object(), max_bytes=200, diagnostics=stats)
        self.assertEqual(read.call_count, 2)
        self.assertEqual(stats['bytesRead'], 200)
        self.assertEqual(stats['regionsVisited'], 2)
        self.assertTrue(stats['scanComplete'])

    def test_unreadable_region_does_not_abort_remaining_regions(self):
        from bridge_linux import db
        stats = {}
        with mock.patch.object(db, 'db_page_map', return_value={'fixture.db': bytes(PAGE_SZ)}), \
             mock.patch.object(db, '_readable_regions', return_value=[(100, 200), (300, 400)]), \
             mock.patch.object(db.os, 'open', return_value=42), \
             mock.patch.object(db.os, 'close'), \
             mock.patch.object(db.os, 'pread', side_effect=[OSError(5, 'unreadable'), bytes(100)]), \
             mock.patch.object(db, 'scan_hex_keys', return_value={}):
            scan_process_memory(123, object(), max_bytes=200, diagnostics=stats)
        self.assertEqual(stats['readErrors'], 1)
        self.assertEqual(stats['bytesRead'], 100)
        self.assertEqual(stats['regionsVisited'], 2)
        self.assertFalse(stats['scanComplete'])

    def test_budget_limit_is_reported_as_incomplete(self):
        from bridge_linux import db
        stats = {}
        with mock.patch.object(db, 'db_page_map', return_value={'fixture.db': bytes(PAGE_SZ)}), \
             mock.patch.object(db, '_readable_regions', return_value=[(100, 200), (300, 400)]), \
             mock.patch.object(db.os, 'open', return_value=42), \
             mock.patch.object(db.os, 'close'), \
             mock.patch.object(db.os, 'pread', side_effect=lambda fd, size, offset: bytes(size)), \
             mock.patch.object(db, 'scan_hex_keys', return_value={}):
            scan_process_memory(123, object(), max_bytes=100, diagnostics=stats)
        self.assertEqual(stats['regionsVisited'], 1)
        self.assertTrue(stats['budgetExhausted'])
        self.assertFalse(stats['scanComplete'])

    def test_hex_key_with_explicit_salt_is_verified_and_normalized(self):
        key, salt = os.urandom(32), os.urandom(16)
        page = encrypt_page(key, header_only_database(), 1, salt)
        payload = b"odd" + b"x'" + (key + salt).hex().encode() + b"'"
        self.assertEqual(scan_hex_keys(payload, {'message/message_0.db': page}),
                         {'message/message_0.db': key})
        self.assertEqual(scan_buffer(payload, {'message/message_0.db': page}),
                         {'message/message_0.db': key})

    def test_bare_hex_key_is_cross_verified_and_wrong_key_rejected(self):
        key, salt = os.urandom(32), os.urandom(16)
        page = encrypt_page(key, header_only_database(), 1, salt)
        payload = b"wrong='" + os.urandom(32).hex().encode() + b"';key='" + key.hex().upper().encode() + b"'"
        self.assertEqual(scan_hex_keys(payload, {'message.db': page}), {'message.db': key})
        self.assertEqual(scan_hex_keys(os.urandom(32).hex().encode(), {'message.db': page}), {})

    def test_find_accounts_supports_all_four_layouts(self):
        work = artifact_dir("account-layouts")

        standard = work / "standard"
        (standard / "wxid_test_standard_abcd" / "db_storage").mkdir(parents=True)
        nested = work / "nested"
        (nested / "xwechat_files" / "wxid_test_nested_efgh" / "db_storage").mkdir(parents=True)
        account_dir = work / "wxid_test_direct_ijkl"
        (account_dir / "db_storage").mkdir(parents=True)
        storage_dir = work / "wxid_test_storage_mnop" / "db_storage"
        storage_dir.mkdir(parents=True)

        self.assertEqual([a.account for a in find_accounts(standard)], ["wxid_test_standard_abcd"])
        self.assertEqual([a.account for a in find_accounts(nested)], ["wxid_test_nested_efgh"])
        self.assertEqual([a.account for a in find_accounts(account_dir)], ["wxid_test_direct_ijkl"])
        self.assertEqual([a.account for a in find_accounts(storage_dir)], ["wxid_test_storage_mnop"])

    def test_encrypted_wal_commit_overflow_and_uncommitted_tail(self):
        work = artifact_dir("wal")
        key = bytes(range(32))
        salt = bytes(range(16))
        destination = work / "decrypted.db"
        destination.write_bytes(header_only_database())

        overflow = bytearray(PAGE_SZ)
        overflow[0] = 0
        overflow[10:14] = b"ovfl"
        committed = bytearray(PAGE_SZ)
        committed[10:14] = b"done"
        uncommitted = bytearray(PAGE_SZ)
        uncommitted[10:14] = b"nope"
        wal = build_wal([
            (2, overflow, 0),
            (3, committed, 3),
            (4, uncommitted, 0),
        ], key, salt)
        wal_path = work / "fixture.db-wal"
        wal_path.write_bytes(wal)
        applied = merge_wal(
            destination,
            wal_path,
            key,
            expected_salt=salt[:8].hex(),
            db_salt=salt,
        )
        self.assertEqual(applied, 2)
        merged = destination.read_bytes()
        self.assertEqual(merged[PAGE_SZ + 10:PAGE_SZ + 14], b"ovfl")
        self.assertEqual(merged[2 * PAGE_SZ + 10:2 * PAGE_SZ + 14], b"done")
        self.assertNotEqual(merged[3 * PAGE_SZ + 10:3 * PAGE_SZ + 14], b"nope")

        damaged = bytearray(wal)
        damaged[-10] ^= 0x01
        wal_path.write_bytes(damaged)
        with self.assertRaises(RuntimeError):
            merge_wal(destination, wal_path, key, db_salt=salt)

    def test_failed_refresh_keeps_previous_valid_snapshot(self):
        work = artifact_dir("wal-preserve")
        key = bytes(range(32))
        salt = bytes(range(16))
        plain = work / "plain.db"
        plain.write_bytes(header_only_database())
        encrypted = work / "source.db"
        encrypt_database(plain, encrypted, key, salt)
        destination = work / "decrypted.db"
        self.assertTrue(refresh_database(encrypted, destination, key))
        previous = destination.read_bytes()
        self.assertTrue(_quick_check(destination))

        invalid = bytearray(PAGE_SZ)
        invalid[10:14] = b"bad!"
        encrypted.with_name(encrypted.name + "-wal").write_bytes(
            build_wal([(2, invalid, 2)], key, salt)
        )
        with self.assertRaises(RuntimeError):
            refresh_database(encrypted, destination, key)
        self.assertEqual(destination.read_bytes(), previous)
        self.assertTrue(_quick_check(destination))

    def test_db_page_map_reads_only_the_header_page(self):
        work = artifact_dir("page-map")
        account = work / "wxid_test"
        storage = account / "db_storage"
        storage.mkdir(parents=True)
        database = storage / "message.db"
        database.write_bytes(b"x" * (3 * PAGE_SZ))
        from bridge_linux.db import Account

        pages = db_page_map(Account(work, "wxid_test"))
        self.assertEqual(pages["message.db"], b"x" * PAGE_SZ)

    def test_cross_shard_local_ids_get_unique_message_ids(self):
        work = artifact_dir("message-ids")
        message_dir = work / "message"
        message_dir.mkdir()
        user = "peer@chatroom"
        table = "Msg_" + hashlib.new("MD5".lower(), user.encode("utf-8"), usedforsecurity=False).hexdigest()
        for shard, sort_seq, content in (("message_0.db", 10, "a"), ("message_1.db", 11, "b")):
            conn = sqlite3.connect(message_dir / shard)
            try:
                conn.execute("CREATE TABLE Name2Id(user_name TEXT)")
                conn.execute("INSERT INTO Name2Id(user_name) VALUES ('sender')")
                conn.execute(
                    f"CREATE TABLE {table}(local_id INTEGER, local_type INTEGER, "
                    "real_sender_id INTEGER, create_time INTEGER, message_content TEXT, "
                    "compress_content TEXT, sort_seq INTEGER)"
                )
                conn.execute(
                    f"INSERT INTO {table} VALUES (7, 1, 1, 100, ?, NULL, ?)",
                    (content, sort_seq),
                )
                conn.commit()
            finally:
                conn.close()
        rows = read_messages(work, user, limit=10)
        self.assertEqual(len(rows), 2)
        self.assertEqual(len({row["msg_id"] for row in rows}), 2)
        self.assertTrue(all(row['username'] == user for row in rows))
        self.assertTrue(all(row["shard"] in {"message_0.db", "message_1.db"} for row in rows))


if __name__ == "__main__":
    unittest.main()
