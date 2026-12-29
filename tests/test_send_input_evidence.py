"""回读完整值才允许发送，不能把未知值当成空输入框。"""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as Obj

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import send_input


class ComposerValueTest(unittest.TestCase):
    def test_legacy_only_editor_distinguishes_draft_and_missing(self):
        for value in ('', 'draft', None):
            with self.subTest(value=value):
                edit = Obj(GetValuePattern=lambda: None, GetLegacyIAccessiblePattern=lambda: Obj(Value=value))
                self.assertEqual(send_input.input_value(Obj(_chat_input=lambda: edit)), value)

    def test_complete_readback_handles_wechat_lines_and_inline_faces(self):
        expected = '会议 2\n下午三点[微笑]'
        for value in (expected, '会议 2\r\n下午三点\ufffc', '会议 2\u2029下午三点[微笑]\r\n'):
            self.assertTrue(send_input.matches_text(value, expected))
        for value in (None, '', expected[:5], expected + 'x', expected.replace(' ', ''), '会议 2\n下午三点[发呆]'):
            self.assertFalse(send_input.matches_text(value, expected))
        self.assertFalse(send_input.matches_text('12345', '1234567890'))
        self.assertFalse(send_input.matches_text(None, ''))
        self.assertFalse(send_input.matches_text('\ufffc', '[test-key]'))
        self.assertFalse(send_input.matches_text('时间\ufffc', '时间[星期一]'))


if __name__ == '__main__':
    unittest.main()
