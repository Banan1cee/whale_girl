"""朋友圈兼容层测试：补丁必须在 bridge/moment_compat.py，而不是改 vendor。"""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
# 这个测试直接从 vendor 导入，禁止生成 __pycache__（vendor 必须保持上游原样）
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'vendor'))
sys.path.insert(0, str(ROOT / 'bridge'))
sys.path.insert(0, str(ROOT / 'bridge' / 'compat'))

AVAILABLE = True
SKIP_REASON = ''
try:
    import moment_compat
    moment_compat.install()
    from wechatauto.moment import Moment, MomentActionMenu, MomentDB
    from wechatauto.param import WxResponse
except Exception as exc:  # CI 的纯 Python 环境可能没装 pywin32
    AVAILABLE = False
    SKIP_REASON = 'wechatauto runtime unavailable: %s' % exc


@unittest.skipUnless(AVAILABLE, SKIP_REASON)
class MomentCompatTest(unittest.TestCase):
    def test_partial_install_is_retryable_and_limits_only_affected_actions(self):
        def restored(self, content):
            return True

        with patch.object(Moment, '_type_comment', None):
            self.assertFalse(moment_compat.install())
            self.assertFalse(moment_compat.install('comment'))
            self.assertTrue(moment_compat.install('comments_reply'))
            self.assertTrue(moment_compat.install('like'))
            self.assertTrue(moment_compat.install('comment', background=True))
            Moment._type_comment = restored
            self.assertTrue(moment_compat.install())
            self.assertTrue(Moment._type_comment._whale_clear)
            repaired = Moment._type_comment
            self.assertTrue(moment_compat.install())
            self.assertIs(Moment._type_comment, repaired)

    def test_missing_no_right_click_guard_disables_foreground_like_and_comment(self):
        with patch.object(Moment, '_invoke_action_menu', None):
            self.assertFalse(moment_compat.install())
            self.assertFalse(moment_compat.install('like'))
            self.assertFalse(moment_compat.install('comment'))
            self.assertTrue(moment_compat.install('reply'))
            self.assertTrue(moment_compat.install('like', background=True))

    def test_contiguous_wrapper_delegates_only_the_roi_and_restores_coordinates(self):
        calls = []

        def upstream(self, screen, template, x, y, w, h, scales=None, min_ncc=0.65):
            calls.append((screen.shape, screen.flags.c_contiguous, template.flags.c_contiguous,
                          x, y, w, h, scales, min_ncc))
            return (0.95, 7, 9, 1.2) if min_ncc < .95 else None

        with patch.object(Moment, '_match_template_multi', upstream):
            self.assertTrue(moment_compat._install_contiguous_patch())
            pixels = np.zeros((40, 50, 3), dtype=np.uint8)[:, :, ::-1]
            template = pixels[5:16, 4:15]
            match = Moment._match_template_multi
            self.assertEqual(match(None, pixels, template, 13, 8, 24, 22, (1.2,), .85), (.95, 20, 17, 1.2))
            self.assertEqual(calls, [((22, 24, 3), True, True, 0, 0, 24, 22, (1.2,), .85)])
            self.assertIsNone(match(None, pixels, template, 13, 8, 24, 22, min_ncc=.99))

    def test_incompatible_template_signature_is_detected_at_install(self):
        with patch.object(Moment, '_match_template_multi', lambda self, screen: None):
            self.assertFalse(moment_compat.install())
            self.assertFalse(moment_compat.install('like', background=True))
            self.assertTrue(moment_compat.install('reply', background=True))

    def test_like_rechecks_after_upstream_button_lookup(self):
        moment = object.__new__(Moment)
        mouse, permission = Mock(), Mock(return_value=True)
        moment._locate_more_click = Mock(return_value=True)

        def lookup(*args, **kwargs):
            permission.return_value = False
            return SimpleNamespace(BoundingRectangle=SimpleNamespace(left=10, right=40, top=20, bottom=40))

        moment._find_float_button = lookup
        self.assertTrue(moment_compat.bind_permission(moment, 'like', permission))
        with patch.dict(sys.modules, pyautogui=mouse), patch('wechatauto.rhythm.gate'):
            self.assertFalse(moment.Like(Mock()))
        mouse.click.assert_not_called()

    def test_comment_revoked_during_ocr_neither_clicks_nor_presses_enter(self):
        moment = object.__new__(Moment)
        mouse, permission = Mock(), Mock(return_value=True)
        self.assertTrue(moment_compat.bind_permission(moment, 'comment', permission))

        def ocr(*args, **kwargs):
            permission.return_value = False
            return SimpleNamespace(returncode=0, stdout='[{"text":"发送","x":10,"y":10,"w":80,"h":20}]')

        with patch.object(Moment, '_click_comment_send', lambda self: WxResponse.failure('no match')), \
                patch.object(moment_compat, '_comment_region', return_value=(0, 0, 100, 100)), \
                patch.dict(sys.modules, pyautogui=mouse), patch('PIL.ImageGrab.grab', side_effect=OSError), \
                patch('subprocess.run', side_effect=ocr) as run:
            self.assertTrue(moment_compat.install('comment'))
            self.assertFalse(moment._click_comment_send())
        run.assert_called_once()
        mouse.click.assert_not_called()
        mouse.press.assert_not_called()

    def test_comment_clear_error_stops_before_pasting(self):
        moment = object.__new__(Moment)
        keyboard, paste = Mock(), Mock()
        keyboard.hotkey.side_effect = OSError
        with patch.object(Moment, '_type_comment', lambda self, content: paste(content)), \
                patch.dict(sys.modules, pyautogui=keyboard):
            self.assertTrue(moment_compat.install('comment'))
            self.assertFalse(moment._type_comment('new comment'))
        paste.assert_not_called()

    def test_publisher_and_keyword_must_both_match(self):
        posts = [
            {'nickname': 'Peer', 'text': 'winter'},
            {'nickname': 'Peer', 'text': 'spring'},
            {'nickname': 'Other', 'text': 'spring'},
        ]
        self.assertEqual(Moment._target_idx(None, posts, 'Peer', 'spring'), 1)
        self.assertEqual(Moment._target_idx(None, posts, 'Peer', 'winter'), 0)
        self.assertIsNone(Moment._target_idx(None, posts, 'Nobody', 'spring'))

        item = SimpleNamespace(
            publisher='Peer', text='spring',
            control=SimpleNamespace(Name='Peer spring'),
        )
        self.assertTrue(Moment._matches(None, item, 'Peer', 'spring'))
        self.assertFalse(Moment._matches(None, item, 'Peer', 'winter'))
        self.assertFalse(Moment._matches(None, item, None, None))

    def test_cancel_like_only_looks_for_cancel(self):
        menu = object.__new__(MomentActionMenu)
        menu._find_button = Mock(return_value=None)
        with patch('wechatauto.rhythm.gate'):
            result = MomentActionMenu.like(menu, True)
        self.assertIsInstance(result, WxResponse)
        self.assertEqual(result['data']['state'], 'unknown')
        menu._find_button.assert_called_once()
        self.assertEqual(menu._find_button.call_args.args[0], ['取消'])

    def test_like_fails_instead_of_right_clicking(self):
        moment = object.__new__(Moment)
        item = SimpleNamespace(control=Mock())
        with patch.object(Moment, '_locate_more_click', return_value=False):
            result = Moment.Like(moment, item, max_retry=1)
        self.assertIsInstance(result, WxResponse)
        self.assertFalse(result)
        item.control.RightClick.assert_not_called()
        item.control.Click.assert_not_called()

    def test_parse_feed_uses_database_tid(self):
        db = object.__new__(MomentDB)
        feed = MomentDB.parse_feed(db, '<id>42</id><username>wxid_peer</username>', 'wxid_fallback', 99)
        self.assertEqual(feed['id'], '42')
        self.assertEqual(feed['tid'], 99)

    def test_get_moments_passes_database_tid(self):
        class Conn:
            def execute(self, _sql, _params=()):
                return self
            def fetchall(self):
                return [{'tid': 99, 'user_name': 'wxid_peer',
                         'content': '<id>42</id><username>wxid_peer</username>'}]
            def close(self):
                pass

        db = object.__new__(MomentDB)
        db.db = SimpleNamespace(get_nickname=lambda _u: 'Peer')
        db._open_sns = lambda: Conn()
        feeds = MomentDB.get_moments(db, limit=1)
        self.assertEqual(feeds[0]['tid'], 99)

    def test_install_is_idempotent(self):
        before = Moment._target_idx
        moment_compat.install()
        self.assertIs(Moment._target_idx, before)

    def test_reply_handler_only_binds_current_authorized_instance(self):
        a, b = object.__new__(Moment), object.__new__(Moment)
        with patch('moments_reply.send_reply', return_value='reply_not_sent:cell_not_found') as send:
            self.assertTrue(moment_compat.bind_permission(a, 'comments_reply', lambda: True))
            self.assertFalse(moment_compat.bind_permission(b, 'comments_reply', lambda: False))
            self.assertNotIn('ReplyComment', b.__dict__)
            result = a.ReplyComment('item', reply_to='peer', content='draft', target_text='test')
            self.assertFalse(result)
            self.assertEqual(result['message'], 'reply_not_sent:cell_not_found')
            send.assert_called_once_with(a, 'item', 'peer', 'draft', 'test')

    def test_comment_assistant_patches_are_installed(self):
        self.assertTrue(getattr(Moment._click_comment_send, '_whale_green_send', False))
        self.assertTrue(getattr(Moment._comment_open, '_whale_right_of_like', False))
        self.assertTrue(getattr(Moment._type_comment, '_whale_clear', False))

    def test_comment_region_covers_timeline_bottom_and_skips_empty(self):
        moment = SimpleNamespace(_time_line_rect=lambda: (100, 200, 800, 700))
        box = moment_compat._comment_region(moment)
        self.assertEqual(box[:2], (100, 380))
        self.assertEqual(box[2], 800)
        self.assertGreater(box[3], 700)
        empty = SimpleNamespace(_time_line_rect=lambda: None,
                                _wx=SimpleNamespace(_gui=SimpleNamespace(main_hwnd=0)))
        self.assertIsNone(moment_compat._comment_region(empty))

    def test_multi_scale_template_match_accepts_bgr_screenshots(self):
        screen = np.zeros((40, 40, 3), dtype=np.uint8)
        template = (np.arange(8 * 8 * 3, dtype=np.uint8) % 251).reshape(8, 8, 3)
        screen[12:20, 15:23] = template
        hit = Moment._match_template_multi(
            None, screen, template, 0, 0, 40, 40, scales=(1.0,), min_ncc=0.9)
        self.assertIsNotNone(hit)
        score, x, y, scale = hit
        self.assertGreater(score, 0.99)
        self.assertEqual((x, y, scale), (19, 16, 1.0))


if __name__ == '__main__':
    unittest.main()
