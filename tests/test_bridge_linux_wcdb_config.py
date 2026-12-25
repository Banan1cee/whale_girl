import os
import struct
import unittest
from unittest import mock

from bridge_linux import wcdb_config
from bridge_linux.wcdb_config import ConfigProfile, CONFIG_MASK, scan_config_objects


class ConfigObjectTests(unittest.TestCase):
    def test_decodes_both_buffers_and_only_returns_verified_keys(self):
        key = os.urandom(32)
        plain = b"x'" + key.hex().encode() + b"'"
        encoded = bytes(v ^ CONFIG_MASK[i % 32] for i, v in enumerate(plain))
        profile = ConfigProfile(0x10004000)
        header = bytearray(0xb0)
        struct.pack_into('<Q', header, 0, profile.vtable)
        struct.pack_into('<QQ', header, 0x18, 0x20000000, len(encoded))
        struct.pack_into('<QQ', header, 0x98, 0x30000000, len(encoded))
        memory = {0x40000000: bytes(header), 0x20000000: encoded, 0x30000000: encoded}
        stats = {}
        verify = mock.Mock(side_effect=lambda blob: {'fixture.db': key} if blob == plain else {})
        result = scan_config_objects(bytes(header), 0x40000000, profile,
                                     lambda address, size: memory.get(address), verify, stats)
        self.assertEqual(result, {'fixture.db': key})
        self.assertEqual(stats['configObjects'], 1)
        self.assertEqual(stats['configBlobs'], 2)
        self.assertEqual(verify.call_count, 2)

    def test_bad_pointer_read_and_excessive_length_are_not_accepted(self):
        profile = ConfigProfile(0x10004000)
        header = bytearray(0xb0)
        struct.pack_into('<Q', header, 0, profile.vtable)
        struct.pack_into('<QQ', header, 0x18, 0x20000000, 8192)
        struct.pack_into('<QQ', header, 0x98, 0x30000000, 64)
        verify = mock.Mock()
        stats = {}
        result = scan_config_objects(bytes(header), 0x40000000, profile,
                                     lambda address, size: bytes(header) if address == 0x40000000 else None,
                                     verify, stats)
        self.assertEqual(result, {})
        self.assertEqual(stats['configReadErrors'], 1)
        verify.assert_not_called()

    def test_unknown_binary_hash_refuses_layout(self):
        fake_hash = mock.Mock()
        fake_hash.hexdigest.return_value = '0' * 64
        with mock.patch.object(wcdb_config.os, 'readlink', return_value='/fixture/wechat'), \
             mock.patch.object(wcdb_config.Path, 'open', mock.mock_open(read_data=b'fixture')), \
             mock.patch.object(wcdb_config.hashlib, 'file_digest', return_value=fake_hash):
            self.assertIsNone(wcdb_config.load_profile(123))
