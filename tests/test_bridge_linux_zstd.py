import hashlib
import importlib.util
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux import db
from bridge_linux.db import _friendly_text

class ZstdMessageTests(unittest.TestCase):
    @unittest.skipIf(importlib.util.find_spec("zstandard") is None, "zstandard unavailable")
    def test_zstd_frame_decoded(self):
        text = "压缩消息测试，完整正文。"
        body = text.encode("utf-8")
        frame = bytes.fromhex("28b52ffd20") + bytes([len(body)]) + ((len(body)<<3)|1).to_bytes(3,"little") + body
        self.assertEqual(_friendly_text(frame,"文本"),text)
    def test_corrupt_zstd_stays_placeholder(self):
        self.assertEqual(_friendly_text(bytes.fromhex("28b52ffd"),"文本"),"[文本]")
    def test_uncompressed_utf8(self):
        self.assertEqual(_friendly_text("普通文本".encode(),"文本"),"普通文本")

    @unittest.skipIf(importlib.util.find_spec("zstandard") is None, "zstandard unavailable")
    def test_oversized_frame_stays_placeholder(self):
        import zstandard
        frame = zstandard.ZstdCompressor().compress(b"a" * (4 * 1024 * 1024 + 1))
        self.assertEqual(_friendly_text(frame, "文本"), "[文本]")

    @unittest.skipIf(importlib.util.find_spec("zstandard") is None, "zstandard unavailable")
    def test_trailing_data_stays_placeholder(self):
        import zstandard
        frame = zstandard.ZstdCompressor().compress(b"synthetic fixture") + b"extra"
        self.assertEqual(_friendly_text(frame, "文本"), "[文本]")

    def test_missing_or_older_decoder_does_not_break_the_database_poll(self):
        frame = bytes.fromhex("28b52ffd200109000061")
        old = mock.Mock(ZstdError=ValueError)
        old.get_frame_parameters.return_value = mock.Mock(content_size=1, window_size=1)
        old.ZstdDecompressor.return_value.decompress.side_effect = TypeError("unsupported allow_extra_data")
        for module in (None, old):
            with self.subTest(decoder=module), mock.patch.dict(sys.modules, {"zstandard": module}):
                self.assertEqual(_friendly_text(frame, "文本"), "[文本]")
        old.ZstdDecompressor.return_value.decompress.assert_called_once()

    @unittest.skipIf(importlib.util.find_spec("zstandard") is None, "zstandard unavailable")
    def test_unknown_size_and_large_window_are_rejected_before_decompressing(self):
        import zstandard
        unknown = zstandard.ZstdCompressor(write_content_size=False).compress(b"fixture")
        # 256 字节原文，窗口为 8 MiB。只验证输出长度会漏掉这个边界。
        wide = bytes.fromhex("28b52ffd40680000010800") + b"a" * 256
        params = zstandard.get_frame_parameters(wide)
        self.assertEqual((params.content_size, params.window_size), (256, 8 * 1024 * 1024))
        with mock.patch.object(zstandard, "ZstdDecompressor") as decoder:
            for frame in (unknown, wide):
                self.assertEqual(_friendly_text(frame, "文本"), "[文本]")
            decoder.assert_not_called()

    @unittest.skipIf(importlib.util.find_spec("zstandard") is None, "zstandard unavailable")
    def test_exact_limit_checksum_and_concatenated_frames(self):
        import zstandard
        compressor = zstandard.ZstdCompressor(write_checksum=True)
        frame = compressor.compress(b"a" * (4 * 1024 * 1024))
        self.assertEqual(len(_friendly_text(frame, "文本")), 4 * 1024 * 1024)
        for invalid in (frame[:10], frame[:-1], frame + frame, compressor.compress(b"\xff\xff")):
            self.assertEqual(_friendly_text(invalid, "文本"), "[文本]")

    @unittest.skipIf(importlib.util.find_spec("zstandard") is None, "zstandard unavailable")
    def test_shard_limit_applies_before_decompression_and_preserves_fallback(self):
        import zstandard
        user = 'fixture'
        table = 'Msg_' + hashlib.new('MD5'.lower(), user.encode(), usedforsecurity=False).hexdigest()
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            (work / 'message').mkdir()
            for index, text in enumerate(('old', 'new', 'latest')):
                frame = zstandard.ZstdCompressor().compress(text.encode())
                connection = sqlite3.connect(work / 'message' / f'message_{index}.db')
                try:
                    connection.execute(f'CREATE TABLE {table}(local_id, local_type, real_sender_id, '
                                       'create_time, message_content, compress_content, sort_seq)')
                    main, alternate = (None, frame) if index == 1 else (frame, None)
                    connection.execute(f'INSERT INTO {table} VALUES(1, 1, 1, 100, ?, ?, ?)', (main, alternate, index))
                    connection.commit()
                finally:
                    connection.close()
            with mock.patch.object(db, '_decode_zstd', wraps=db._decode_zstd) as decode:
                rows = db.read_messages(work, user, limit=2, strict=True)
            self.assertEqual([row['content'] for row in rows], ['new', 'latest'])
            self.assertEqual(decode.call_count, 2)
