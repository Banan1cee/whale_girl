"""构造微信帧，不使用聊天样本或外部转写服务。"""
import io
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
from voice_decode import decode_voice

HEADER = b'#!OPUS_RAW_V1\x02\x01\x00'
SILENCE = b'\x03\x00\xf8\xff\xfe'  # 单个 20 ms Opus 静音包


class VoiceDecodeTests(unittest.TestCase):
    def test_truncation_and_unsupported_headers(self):
        for body in (b'', b'unknown', HEADER, HEADER[:-1], HEADER + b'\x01',
                     HEADER + b'\x10\x00ab', HEADER + b'\0\0', HEADER[:-2] + b'\3\0' + SILENCE):
            with self.subTest(size=len(body)), self.assertRaises(ValueError):
                decode_voice(io.BytesIO(body), 16000, 120)

    @unittest.skipUnless(sys.platform == 'win32', 'Windows x64 随包解码器')
    def test_bundled_decoder_sample_rate_and_duration_limit(self):
        for prefix in (b'', b'\x02'):
            audio = prefix + HEADER + SILENCE * 50
            self.assertEqual(len(decode_voice(io.BytesIO(audio), 16000, 1)), 32000)
            with self.assertRaises(ValueError):
                decode_voice(io.BytesIO(audio + SILENCE), 16000, 1)
        with self.assertRaises(ValueError):
            decode_voice(io.BytesIO(HEADER + b'\x01\x00\xff'), 16000, 1)
