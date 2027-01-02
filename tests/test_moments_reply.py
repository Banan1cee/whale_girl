"""固定模拟控件树和合成图片；不操作真实桌面。"""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch

from PIL import Image, ImageOps

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
from moments_background import Unavailable
from moments_reply import find_comment, recognize_point, send_reply


def cell(name, top, bottom, kind='Content', left=10, right=310):
    return NS(Name=name, ClassName='mmui::Timeline' + kind + 'Cell',
              BoundingRectangle=NS(left=left, top=top, right=right, bottom=bottom))


class ReplyTests(unittest.TestCase):
    def setUp(self):
        self.feed = cell('list', 0, 500)
        self.post = cell('my post', 100, 250)
        self.area = cell('评论区', 250, 298, 'Comment')
        self.feed.GetChildren = Mock(return_value=[self.post, self.area])
        self.image = Image.new('RGB', (300, 48), 'white')
        self.image.paste('black', (20, 15, 170, 33))
        self.row = ('小明：123', 20, 15, 150, 18)

    def test_rebind_after_scroll(self):
        stale = cell('my post', 300, 495)
        self.feed.GetChildren.side_effect = [[stale], [self.post, self.area]]
        scroll = Mock()
        self.assertEqual(find_comment(self.feed, 'my post', scroll), (10, 250, 310, 298))
        scroll.assert_called_once()
        self.assertLess(scroll.call_args.args[0], 0)

    def test_ambiguous_or_recycled_cell_never_matches_next_post(self):
        for items in ([self.post, self.post, self.area],
                      [self.post, cell('other', 250, 300), self.area],
                      [cell('stale', 0, 0), self.area]):
            self.feed.GetChildren.return_value = items
            with self.assertRaises(Unavailable):
                find_comment(self.feed, 'my post', Mock())

    def test_short_line_scaled_coordinates(self):
        def ocr(image, **opts):
            if image.width == 300:
                return []
            offset = (image.width - 600) // 2
            return [('小明：123', 40 + offset, 30 + offset, 300, 36)]
        with patch('moments_ocr.MomentsOCR.recognize', side_effect=ocr) as call:
            x, y = recognize_point(self.image, '小明', '123')
            self.assertTrue(95 < x < 170)
            self.assertEqual(y, 24)
            self.assertEqual(call.call_count, 2)

    def test_never_guess_nickname_text_or_duplicate(self):
        for rows in ([self.row] * 2, [('小名：123', 2, 2, 40, 20)],
                     [('小明：1234', 2, 2, 40, 20)], []):
            with patch('moments_ocr.MomentsOCR.recognize', return_value=rows), self.assertRaises(Unavailable):
                recognize_point(self.image, '小明', '123')

    def test_short_text_uses_visible_uia_range_even_when_ocr_cannot_read(self):
        from moments_reply import locate_point
        self.area.ProcessId = 7
        body = Mock()
        body.GetBoundingRectangles.return_value = [NS(left=90, right=120, top=260, bottom=280)]
        line = Mock()
        line.FindText.return_value = body
        doc = Mock()
        doc.GetText.return_value = '小明：123\n小红：其他'
        doc.FindText.return_value = line
        self.area.GetPattern = Mock(return_value=NS(DocumentRange=doc))
        with patch.dict(sys.modules, uiautomation=NS(PatternId=NS(TextPattern=10014))), \
                patch('moments_ocr.MomentsOCR.recognize') as ocr, patch('time.sleep'):
            self.assertEqual(locate_point(self.area, 7, '小明', '123', lambda: self.image, Mock()), (105, 270))
            line.FindText.assert_called_with('123', True, False)
            for duplicate, beyond in ((True, False), (False, True)):
                doc.GetText.return_value = '小明：123\n小明：123' if duplicate else '小明：123'
                if beyond:
                    body.GetBoundingRectangles.return_value = [NS(left=90, right=120, top=250, bottom=301)]
                with self.assertRaises(Unavailable):
                    locate_point(self.area, 7, '小明', '123', lambda: self.image, Mock())
            doc.GetText.return_value = '小名：123'
            with self.assertRaises(Unavailable):
                locate_point(self.area, 7, '小明', '123', lambda: self.image, Mock())
            ocr.assert_not_called()

    def test_only_exact_text_can_replace_an_ocr_missing_colon(self):
        for line, name in [('小明123', '小明'), ('小明 回复 小红：123', '小明回复小红')]:
            with patch('moments_ocr.MomentsOCR.recognize', return_value=[(line, 20, 15, 160, 18)]):
                x, y = recognize_point(self.image, name, '123')
                self.assertGreater(x, 90)
                self.assertEqual(y, 24)
        for line in ('小明回复小红：123', '小明124', '小明1234', '小名123'):
            with patch('moments_ocr.MomentsOCR.recognize', return_value=[(line, 20, 15, 160, 18)]), \
                    self.assertRaises(Unavailable):
                recognize_point(self.image, '小明', '123')

    def test_117px_split_fragments_must_share_a_line_and_have_no_competing_target(self):
        image = Image.new('RGB', (884, 117))
        rows = [('昨天', 20, 5, 45, 18), ('小明：', 30, 40, 54, 18), ('123', 87, 41, 33, 18)]
        with patch('moments_ocr.MomentsOCR.recognize', return_value=rows):
            self.assertEqual(recognize_point(image, '小明', '123'), (103, 50))
        for invalid in (rows + [self.row], rows[:2] + [('123', 87, 63, 33, 18)],
                        rows[:2] + [('123', 500, 41, 33, 18)]):
            with patch('moments_ocr.MomentsOCR.recognize', return_value=invalid), self.assertRaises(Unavailable):
                recognize_point(image, '小明', '123')

    def test_single_digit_uses_its_own_ink_instead_of_average_character_width(self):
        image = Image.new('RGB', (884, 48), 'white')
        image.paste('black', (175, 15, 180, 24))
        rows = [('小明同学呀：1', 78, 14, 102, 16, (1, 175, 15, 5, 12))]
        with patch('moments_ocr.MomentsOCR.recognize', return_value=rows):
            self.assertEqual(recognize_point(image, '小明同学呀', '1'), (177, 19))

    def test_ocr_can_split_off_a_digit_and_lose_the_colon(self):
        rows = [('张小三', 78, 14, 45, 14), ('7', 138, 15, 8, 11)]
        with patch('moments_ocr.MomentsOCR.recognize', return_value=rows):
            self.assertEqual(recognize_point(self.image, '张小三', '7'), (142, 20))
        with patch('moments_ocr.MomentsOCR.recognize', return_value=rows+[('别的字', 124, 14, 12, 14)]), \
                self.assertRaises(Unavailable):
            recognize_point(self.image, '张小三', '7')

    def test_cropped_dark_strip_maps_back_to_body_after_two_misses(self):
        image = Image.new('RGB', (884, 48), '#252525')
        image.paste('white', (73, 10, 155, 30))
        def ocr(frame, **_):
            if frame.width >= 884:
                return []
            self.assertEqual(frame.getpixel((0, 0)), 255)
            x, y, r, b = ImageOps.invert(frame).getbbox()
            return [('小明：123', x, y, r-x, b-y)]
        with patch('moments_ocr.MomentsOCR.recognize', side_effect=ocr) as recognize:
            x, y = recognize_point(image, '小明', '123')
            self.assertTrue(128 < x < 155 and 10 <= y < 30)
            self.assertEqual(recognize.call_count, 3)

    def test_blank_frame_is_reacquired_once_then_stops_before_ocr(self):
        from moments_reply import locate_point
        blank = Image.new('RGB', self.image.size)
        with patch('time.sleep'), patch('moments_ocr.MomentsOCR.recognize', return_value=[self.row]) as ocr:
            with self.assertRaises(Unavailable):
                locate_point(self.area, 7, '小明', '123', lambda: blank, Mock())
            ocr.assert_not_called()
            grab = Mock(side_effect=[blank, self.image, self.image])
            point = locate_point(self.area, 7, '小明', '123', grab, Mock())
            self.assertEqual(point[1], 274)
            self.assertEqual(grab.call_count, 3)

    def test_ocr_wait_cannot_authorize_a_stale_click(self):
        for reason in ('revoked', 'moved', 'pixels'):
            permit = Mock(return_value=True)
            mouse = Mock()
            item = NS(control=NS(Name='my post', GetParentControl=lambda: self.feed))
            moment = NS(_wx=NS(_gui=NS(main_hwnd=42, pid=7)), _whale_permission_allowed=permit)
            def ocr(*_, **kwargs):
                if reason == 'revoked':
                    permit.return_value = False
                if reason == 'moved':
                    self.area.BoundingRectangle.top += 5
                return [self.row]
            check_image = Image.new('RGB', self.image.size, 'black') if reason == 'pixels' else self.image
            with patch.dict(sys.modules, pyautogui=mouse), \
                    patch('moments_reply._on_target', return_value=True), \
                    patch('moments_reply._dialogs', return_value=set()), \
                    patch('PIL.ImageGrab.grab', side_effect=[self.image, check_image]), \
                    patch('moments_ocr.MomentsOCR.recognize', side_effect=ocr) as run:
                result = send_reply(moment, item, '小明', 'ok', '123')
                run.assert_called()
                self.assertTrue(result.startswith('reply_not_sent:'))
                mouse.click.assert_not_called()
            self.area.BoundingRectangle.top = 250

    def test_popup_must_be_owned_empty_and_unique_before_sending_once(self):
        for state, expected, clicks in (
                ('ok', True, 2), ('draft', 'reply_not_sent:type_failed', 1),
                ('changed', 'reply_not_sent:type_failed', 1),
                ('foreign', 'reply_not_sent:window_unavailable', 1),
                ('two', 'reply_not_sent:window_unavailable', 1),
                ('unknown', 'reply_unknown:send_unconfirmed', 2)):
            with self.subTest(state=state):
                value = NS(Value='user' if state == 'draft' else '', IsReadOnly=False)
                value.SetValue = Mock(side_effect=lambda text: setattr(value, 'Value', text if state != 'changed' else 'other'))
                edit = cell('', 290, 340)
                edit.ControlTypeName, edit.ProcessId = 'EditControl', 7
                edit.GetValuePattern = lambda: value
                send = cell('发送', 350, 390, left=100, right=180)
                send.ControlTypeName, send.ProcessId = 'ButtonControl', 9 if state == 'foreign' else 7
                send.IsEnabled, send.IsOffscreen = True, False
                popup = NS(GetChildren=lambda: [edit, send] + ([send] if state == 'two' else []))
                mouse = Mock()
                if state == 'unknown':
                    mouse.click.side_effect = [None, OSError('lost')]
                win = NS(GetClassName=lambda hwnd: 'Qt51514QWindowToolSaveBits')
                item = NS(control=NS(Name='my post', GetParentControl=lambda: self.feed))
                moment = NS(_wx=NS(_gui=NS(main_hwnd=42, pid=7)), _whale_permission_allowed=lambda: True)
                with patch.dict(sys.modules, pyautogui=mouse, win32gui=win,
                                uiautomation=NS(ControlFromHandle=lambda hwnd: popup)), \
                        patch('moments_reply._on_target', return_value=True), \
                        patch('moments_reply._dialogs', side_effect=lambda _: {55} if mouse.click.called else set()), \
                        patch('PIL.ImageGrab.grab', return_value=self.image), patch('time.sleep'), \
                        patch('moments_ocr.MomentsOCR.recognize', return_value=[self.row]):
                    self.assertEqual(send_reply(moment, item, '小明', 'ok', '123'), expected)
                self.assertEqual(mouse.click.call_count, clicks)
                if clicks == 2:
                    self.assertEqual(mouse.click.call_args.args, (140, 370))
                if state in ('draft', 'foreign', 'two'):
                    value.SetValue.assert_not_called()

    def test_wheel_stops_if_focus_changes_when_mouse_enters_list(self):
        mouse = Mock()
        mouse.position.return_value = (160, 250)
        self.feed.GetChildren.return_value = [cell('my post', 300, 495)]
        item = NS(control=NS(Name='my post', GetParentControl=lambda: self.feed))
        moment = NS(_wx=NS(_gui=NS(main_hwnd=42, pid=7)), _whale_permission_allowed=lambda: True)
        with patch.dict(sys.modules, pyautogui=mouse), patch('time.sleep'), \
                patch('moments_reply._on_target', side_effect=[True, False]):
            self.assertTrue(send_reply(moment, item, '小明', 'ok', '123').startswith('reply_not_sent:'))
        mouse.moveTo.assert_called_once()
        mouse.scroll.assert_not_called()
        mouse.click.assert_not_called()

    def test_foreground_and_process_must_own_target_pixel(self):
        from moments_reply import _on_target
        win = Mock()
        win.GetForegroundWindow.return_value = 42
        win.WindowFromPoint.return_value = 42
        win.IsIconic.return_value = win.IsChild.return_value = False
        process = Mock()
        process.GetWindowThreadProcessId.return_value = (3, 7)
        gui = NS(main_hwnd=42, pid=7)
        with patch.dict(sys.modules, win32gui=win, win32process=process):
            self.assertTrue(_on_target(gui, (15, 80)))
            win.GetForegroundWindow.return_value = 41
            self.assertFalse(_on_target(gui, (15, 80)))
            win.GetForegroundWindow.return_value = 42
            win.WindowFromPoint.return_value = 45
            self.assertFalse(_on_target(gui, (15, 80)))
            win.WindowFromPoint.return_value = 42
            process.GetWindowThreadProcessId.return_value = (3, 9)
            self.assertFalse(_on_target(gui, (15, 80)))

    def test_leave_timeline_only_when_still_foreground(self):
        from moments_actions import _leave_moments
        win, driver = Mock(), Mock()
        with patch.dict(sys.modules, win32gui=win, keyboard_guard=NS(send_driver=lambda gui: driver)):
            moment = NS(_wx=NS(_gui=NS(main_hwnd=42)))
            win.GetForegroundWindow.side_effect = [50, 42, 50, 42, 42]
            _leave_moments(moment)
            _leave_moments(moment)
            driver.back_to_chat_tab.assert_not_called()
            _leave_moments(moment)
            driver.back_to_chat_tab.assert_called_once()
