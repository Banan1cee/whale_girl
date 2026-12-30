import unittest
import importlib.util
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
