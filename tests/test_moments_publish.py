import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch, call

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'bridge'))
sys.path.insert(0, str(ROOT / 'bridge' / 'compat'))
from moments_publish import WeChatPostScreen, find_camera_icon, publish_flow, menu_action


def frame(*labels, hwnd=100, cls='mmui::MainWindow'):
    return SimpleNamespace(hwnd=hwnd, cls=cls, rect=(0, 0, 800, 600), lines=[(x, 20, 12 * i, 20, 12)
                                                     for i, x in enumerate(labels)])


class PublishFlowTest(unittest.TestCase):
    def screen(self, frames):
        capture = Mock(side_effect=frames)
        screen = SimpleNamespace(capture=capture, capture_menu=capture, click=Mock(), camera=Mock(return_value=(200, 30)),
                               select_image=Mock(return_value=True), menu_action=lambda f, image: menu_action(f.lines, image),
                               picker_closed=Mock(return_value=True),
                               cancel_pending=Mock(), find_editor=Mock(return_value=True), fill_empty=Mock(return_value=True),
                               publish_button=Mock(return_value=(400, 450)), editor_closed=Mock(return_value=True),
                               return_to_chat=Mock(), remember_existing_inputs=Mock(),
                               text_matches=Mock(return_value=True), image_visible=Mock(return_value=True),
                               allowed=Mock(return_value=True))
        screen.submit = lambda ready, point, text: screen.click(ready, point)
        return screen


    def test_native_menu_uses_verified_uia_when_windows_ocr_is_unavailable(self):
        from moments_ocr import MomentsOCRError
        from PIL import Image
        screen = WeChatPostScreen.__new__(WeChatPostScreen)
        screen.pid, screen.before_menu_windows = 42, {100}
        rects = {100: (0, 0, 800, 600), 200: (500, 20, 702, 112)}
        screen.win = SimpleNamespace(GetForegroundWindow=lambda: 100,
                                     GetWindowRect=lambda hwnd: rects[hwnd],
                                     GetClassName=lambda hwnd: 'QtPopup' if hwnd == 200 else 'mmui::MainWindow')
        screen.process = SimpleNamespace(GetWindowThreadProcessId=lambda hwnd: (1, 42))
        screen.visible_windows = lambda: [100, 200]
        screen.verify = Mock()
        screen.grab = Mock(return_value=Image.new('RGB', (202, 92)))
        screen.ocr = SimpleNamespace(recognize=Mock(side_effect=MomentsOCRError('language unavailable')))
        root = SimpleNamespace(ProcessId=42)
        item = SimpleNamespace(ControlTypeName='MenuItemControl', IsOffscreen=False,
                               Name='选照片或视频', BoundingRectangle=SimpleNamespace(
                                   left=510, top=25, right=690, bottom=55))
        screen.uia = SimpleNamespace(ControlFromHandle=Mock(return_value=root))
        screen._controls = lambda node: [item]
        menu = screen.capture_menu()
        self.assertEqual(screen.menu_action(menu, True), (100, 20))
        root.ProcessId = 99
        with self.assertRaises(MomentsOCRError):
            screen.menu_action(menu, True)
        root.ProcessId = 42
        screen._controls = lambda node: [item, item]
        with self.assertRaises(MomentsOCRError):
            screen.menu_action(menu, True)


    def test_verified_window_without_cached_pid_can_reach_timeline(self):
        from moments_publish import publish
        runtime = SimpleNamespace(ACCOUNT={'hwnd': 100, 'verified': True},
                                  force_foreground=Mock(return_value=True))
        moment = SimpleNamespace(_wx=SimpleNamespace(SwitchToMoments=Mock(return_value=False)),
                                 _find_sns_window=Mock(return_value=None))
        modules = {
            'sticker_transport': SimpleNamespace(validate_path=Mock()),
            'moments': SimpleNamespace(collect=Mock()),
            'win32gui': SimpleNamespace(IsWindow=lambda hwnd: True, GetForegroundWindow=lambda: 100,
                                       IsWindowVisible=lambda hwnd: True, IsIconic=lambda hwnd: False),
            'win32process': SimpleNamespace(GetWindowThreadProcessId=lambda hwnd: (1, 42)),
        }
        with patch.dict(sys.modules, modules):
            self.assertEqual(publish(runtime, moment, {'text': '这是一条有效的朋友圈文案'}, lambda: True),
                             ('failed', 'timeline_not_recognized'))
            moment._wx.SwitchToMoments.assert_called_once()
            moment._find_sns_window.assert_called_once()
            moment._wx.SwitchToMoments.reset_mock()
            runtime.ACCOUNT['pid'] = 999
            self.assertEqual(publish(runtime, moment, {'text': '这是一条有效的朋友圈文案'}, lambda: True),
                             ('failed', 'account_not_verified'))
            moment._wx.SwitchToMoments.assert_not_called()
            runtime.ACCOUNT.pop('pid')
            self.assertEqual(publish(runtime, moment, {'text': '这是一条有效的朋友圈文案'}, lambda: False),
                             ('failed', 'account_not_verified'))
            moment._wx.SwitchToMoments.assert_not_called()


    def test_separate_window_must_pass_upstream_timeline_and_owner_checks(self):
        from moments_publish import publish
        runtime = SimpleNamespace(ACCOUNT={'hwnd': 100, 'pid': 42}, gui=Mock(), force_foreground=Mock())
        moment = SimpleNamespace(_wx=Mock(), _find_sns_window=Mock())
        window = SimpleNamespace(NativeWindowHandle=200, ProcessId=42)
        window.GetTopLevelControl = lambda: window
        auto = SimpleNamespace(ControlFromHandle=Mock(return_value=window))
        modules = {
            'sticker_transport': SimpleNamespace(validate_path=Mock()),
            'moments': SimpleNamespace(collect=Mock()),
            'moments_window': SimpleNamespace(activate_for_publish=Mock(return_value=True)),
            'win32gui': SimpleNamespace(IsWindow=lambda _: True, GetForegroundWindow=lambda: 200,
                                       GetClassName=lambda _: 'mmui::SNSWindow'),
            'win32process': SimpleNamespace(GetWindowThreadProcessId=lambda hwnd: (1, 42)),
            'uiautomation': auto,
        }
        with patch.dict(sys.modules, modules), patch('moments_publish.WeChatPostScreen') as screen, \
                patch('moments_publish.publish_flow', return_value=('submitted', '')) as flow:
            def post():
                return publish(runtime, moment, {'text': '这是一条有效的朋友圈文案'}, lambda: True)

            moment._find_sns_window.return_value = None
            self.assertEqual(post(), ('failed', 'timeline_not_recognized'))
            moment._find_sns_window.assert_called_once()
            auto.ControlFromHandle.assert_not_called()
            moment._find_sns_window.return_value = window
            for pid, handle in [(99, 200), (42, 201)]:
                window.ProcessId, window.NativeWindowHandle = pid, handle
                self.assertEqual(post(), ('failed', 'timeline_not_recognized'))
            screen.assert_not_called()
            window.NativeWindowHandle = 200
            self.assertEqual(post(), ('submitted', ''))
            flow.assert_called_once()


    def test_camera_uses_header_above_upstream_sns_list_and_rejects_other_process(self):
        screen = WeChatPostScreen.__new__(WeChatPostScreen)
        screen.pid, screen.gui = 42, Mock()
        screen.gui._input._user32.GetDpiForWindow.return_value = 96
        header = SimpleNamespace(ClassName='mmui::SNSContentView', ProcessId=42,
                                 BoundingRectangle=SimpleNamespace(left=0, top=0, right=720, bottom=580))
        screen.timeline = SimpleNamespace(
            ProcessId=42, ClassName='mmui::XTableView', AutomationId='MainView.sns_list',
            GetParentControl=lambda: header, GetTopLevelControl=lambda: SimpleNamespace(NativeWindowHandle=100))
        screen.camera_uia = Mock(return_value=(30, 40))
        view = frame()
        self.assertEqual(screen.camera(view), (30, 40))
        header.ProcessId = 99
        self.assertIsNone(screen.camera(view))
        screen.camera_uia.assert_called_once_with(view, header)

    def test_image_flow_checks_selection_preview_text_then_publish_and_chat(self):
        screen = self.screen([frame(), frame('选择图片或视频'), frame(hwnd=200, cls='#32770'),
                              frame(), frame(), frame('发表')])
        actions = Mock()
        for name in ('select_image', 'find_editor', 'image_visible', 'fill_empty',
                     'text_matches', 'publish_button', 'click', 'return_to_chat'):
            actions.attach_mock(getattr(screen, name), name)
        self.assertEqual(publish_flow(screen, '完整流程文案', 'C:/图片/预设.png', pause=lambda _: None),
                         ('unconfirmed', ''))
        self.assertEqual([call[0] for call in actions.mock_calls],
                         ['click', 'click', 'select_image', 'find_editor', 'image_visible',
                          'fill_empty', 'text_matches', 'publish_button', 'image_visible',
                          'click', 'return_to_chat'])

    def picker(self):
        def control(kind='PaneControl', identifier='', name=''):
            return SimpleNamespace(ControlTypeName=kind, AutomationId=identifier, Name=name,
                                   IsOffscreen=False, IsEnabled=True, GetChildren=lambda: [],
                                   GetParentControl=lambda: None)
        root = control()
        root.ProcessId = 42
        host = control(identifier='1148')
        field = control('EditControl', '1001')
        field.GetParentControl = lambda: host
        field.HasKeyboardFocus = False
        def focus():
            field.HasKeyboardFocus = True
        field.SetFocus = Mock(side_effect=focus)
        value = SimpleNamespace(Value='')
        value.SetValue = Mock(side_effect=lambda text: setattr(value, 'Value', text))
        field.GetValuePattern = lambda: value
        host.GetChildren = lambda: [field]
        search = control('EditControl', 'SearchBox', '搜索')
        button = control('ButtonControl', '1', '打开(O)')
        invoke = Mock()
        button.GetInvokePattern = lambda: SimpleNamespace(Invoke=invoke)
        root.GetChildren = lambda: [search, host, button]
        screen = WeChatPostScreen.__new__(WeChatPostScreen)
        screen.pid = 42
        screen.verify = Mock()
        screen.allowed = Mock(return_value=True)
        screen.capture = Mock(return_value=frame(hwnd=200, cls='#32770'))
        screen.click = Mock(side_effect=AssertionError('选图不应走坐标点击'))
        screen.uia = SimpleNamespace(ControlFromHandle=lambda hwnd: root)
        screen.gui = SimpleNamespace(set_clipboard=Mock(return_value=True), _input=SimpleNamespace(key=Mock()))
        return screen, field, value, invoke


    def test_uia_picker_does_not_open_when_value_readback_is_wrong(self):
        screen, field, value, invoke = self.picker()
        value.SetValue.side_effect = lambda text: None
        self.assertFalse(screen.select_image(frame(hwnd=200, cls='#32770'), None, 'fixture.png'))
        invoke.assert_not_called()


    def test_picker_rechecks_current_geometry_after_setting_filename(self):
        screen, field, value, invoke = self.picker()
        state = {'rect': (0, 0, 800, 600)}
        def current_frame(**options):
            candidate = frame(hwnd=200, cls='#32770')
            candidate.rect = state['rect']
            return candidate
        def verify(candidate):
            if candidate.rect != state['rect']:
                raise RuntimeError('geometry changed')
        def set_value(text):
            value.Value = text
            state['rect'] = (20, 30, 920, 730)
        screen.capture.side_effect = current_frame
        screen.verify.side_effect = verify
        value.SetValue.side_effect = set_value
        self.assertTrue(screen.select_image(frame(hwnd=200, cls='#32770'), None, 'fixture.png'))
        invoke.assert_called_once()

    def test_picker_aborts_when_fresh_capture_is_a_different_dialog(self):
        screen, field, value, invoke = self.picker()
        screen.capture.return_value = frame(hwnd=201, cls='#32770')
        self.assertFalse(screen.select_image(frame(hwnd=200, cls='#32770'), None, 'fixture.png'))
        value.SetValue.assert_not_called()
        invoke.assert_not_called()


    def test_uia_picker_refuses_ambiguous_fields_and_wrong_process(self):
        screen, field, value, invoke = self.picker()
        screen.pid = 999
        self.assertFalse(screen.select_image(frame(hwnd=200, cls='#32770'), None, 'fixture.png'))
        value.SetValue.assert_not_called()
        invoke.assert_not_called()
        screen.pid = 42
        screen._picker_controls = lambda root: [field, field]
        self.assertFalse(screen.select_image(frame(hwnd=200, cls='#32770'), None, 'fixture.png'))
        value.SetValue.assert_not_called()
        invoke.assert_not_called()


    def test_file_picker_must_close_before_editor_is_touched(self):
        screen = self.screen([frame(), frame('选照片或视频'), frame(hwnd=200, cls='#32770')])
        screen.picker_closed.return_value = False
        self.assertEqual(publish_flow(screen, '测试发图文案', 'fixture.png', pause=lambda _: None),
                         ('failed', 'image_picker_still_open'))
        screen.find_editor.assert_not_called()
        screen.fill_empty.assert_not_called()


    def test_missing_image_preview_never_publishes(self):
        screen = self.screen([frame(), frame('发表图片'), frame('文件名', '打开', hwnd=200, cls='#32770'), frame('发表')])
        screen.image_visible.return_value = False
        screen.capture.side_effect = [frame(), frame('发表图片'), frame(hwnd=200, cls='#32770'), frame('发表')] + [frame('发表')] * 8
        self.assertEqual(publish_flow(screen, '测试文案', 'fixture.jpg', pause=lambda _: None),
                         ('failed', 'image_preview_not_recognized'))
        self.assertEqual(screen.click.call_count, 2)
        screen.fill_empty.assert_not_called()

    def test_disabled_or_focus_changed_never_publishes(self):
        for changed in (True, False):
            screen = self.screen([frame('朋友圈'), frame('发表文字'), frame('发表'),
                                  frame('发表', hwnd=101 if changed else 100)])
            screen.allowed.side_effect = [True, True, False]
            self.assertEqual(publish_flow(screen, '测试文案', pause=lambda _: None)[0], 'failed')
            self.assertEqual(screen.click.call_count, 2)
            screen.return_to_chat.assert_not_called()


    def test_publish_clicks_verified_button_once_and_refuses_changed_draft(self):
        screen = WeChatPostScreen.__new__(WeChatPostScreen)
        screen.verify = Mock()
        screen.allowed = Mock(return_value=True)
        screen.text_matches = Mock(return_value=True)
        screen._point = lambda frame, target: (400, 450)
        invoke = Mock()
        screen.publish_target = SimpleNamespace(ControlTypeName='ButtonControl', Name='发表', IsOffscreen=False,
            IsEnabled=True, GetInvokePattern=lambda: SimpleNamespace(Invoke=invoke))
        screen.click = Mock()
        screen.submit(frame(), (400, 450), '完整文案')
        invoke.assert_not_called()
        screen.click.assert_called_once()
        screen.text_matches.return_value = False
        with self.assertRaises(RuntimeError):
            screen.submit(frame(), (400, 450), '完整文案')
        invoke.assert_not_called()
        screen.click.assert_called_once()


    def test_fill_preserves_user_input_arriving_during_gate_check(self):
        screen = WeChatPostScreen.__new__(WeChatPostScreen)
        value = SimpleNamespace(Value='')
        value.SetValue = Mock(side_effect=lambda text: setattr(value, 'Value', text))
        screen.edit = SimpleNamespace(GetValuePattern=lambda: value)
        screen.verify = Mock()
        def user_types():
            value.Value = '用户正在手动编辑'
            return True
        screen.allowed = user_types
        self.assertFalse(screen.fill_empty(frame(), '自动生成的文案'))
        value.SetValue.assert_not_called()
        self.assertEqual(value.Value, '用户正在手动编辑')


    def test_does_not_leave_composer_that_stays_open_after_click(self):
        screen = self.screen([frame(), frame('发表文字'), frame(), frame('发表')])
        screen.editor_closed.return_value = False
        self.assertEqual(publish_flow(screen, '测试文案', pause=lambda _: None), ('unconfirmed', 'submit_not_observed'))
        screen.return_to_chat.assert_not_called()
        self.assertEqual(screen.click.call_count, 3)
        self.assertEqual(screen.editor_closed.call_count, 20)


if __name__ == '__main__':
    unittest.main()
