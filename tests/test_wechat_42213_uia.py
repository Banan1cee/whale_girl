"""微信 4.2.2.13 的层级和控件类型。只保留结构，名称和消息均为测试数据。"""
from contextlib import nullcontext
import ctypes
import importlib
import logging
from pathlib import Path
import sys
from types import ModuleType, SimpleNamespace as Obj
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'bridge'))
from compat import uia_compat
import uia_boot

with patch.object(ctypes, 'WinDLL', create=True) if sys.platform != 'win32' else nullcontext():
    import bg_sender


class Control:
    def __init__(self, cls, aid='', name='', role='GroupControl', *children):
        self.ClassName, self.AutomationId, self.Name, self.ControlTypeName = cls, aid, name, role
        self.NativeWindowHandle, self.ProcessId = 0, 72
        self.IsOffscreen = False
        self.BoundingRectangle = Obj(left=10, top=10, right=210, bottom=50)
        self.children = list(children)
        self.sibling = None
        for i, child in enumerate(self.children):
            child.sibling = self.children[i + 1] if i + 1 < len(self.children) else None
            child.parent = self

    def GetChildren(self):
        return self.children

    def GetRuntimeId(self):
        return (id(self),)

    def GetFirstChildControl(self):
        return self.children[0] if self.children else None

    def GetNextSiblingControl(self):
        return self.sibling

    def GetParentControl(self):
        return getattr(self, 'parent', None)

    def GetValuePattern(self):
        return Obj(Value='')

    def EditControl(self, **kwargs):
        return Obj(Exists=lambda *_: False)


def layer(node, count):
    for _ in range(count):
        node = Control('QWidget', '', '', 'GroupControl', node)
    return node


def main_window(*parts):
    root = Control('mmui::MainWindow', '', '微信', 'WindowControl', *parts)
    root.NativeWindowHandle = 53
    return root


def cell(name):
    return Control('mmui::ChatSessionCell', '', name + '\n测试摘要', 'ListItemControl')


class WeChat42213Tests(unittest.TestCase):
    def setUp(self):
        self.rows = [cell('样例甲'), cell('文件传输助手'), cell('样例乙')]
        self.table = Control('mmui::XTableView', 'session_list', '会话', 'ListControl', *self.rows)
        self.wrapper = Control('mmui::ChatSessionList', '', '', 'GroupControl', self.table)
        self.edit = Control('mmui::ChatInputField', 'chat_input_field', '样例甲', 'EditControl')
        self.send = Control('mmui::XOutlineButton', '', '发送', 'ButtonControl')
        self.root = main_window(layer(self.wrapper, 12), layer(self.edit, 17), layer(self.send, 19))
        self.auto = Obj(ControlFromHandle=lambda _: self.root)
        self.pid = 72
        package = ModuleType('wechatauto')
        package.__path__ = [str(ROOT / 'vendor' / 'wechatauto')]
        package.rhythm = Mock()
        self.enterContext(patch.dict(sys.modules, {
            'wechatauto': package, 'wechatauto.logger': Obj(wxlog=logging.getLogger('fixture')),
            'wechatauto.param': Obj(WxParam=Obj(ENABLE_HOT_ACTIVATE=False)),
            'win32gui': Obj(IsWindow=lambda h: h == 53), 'win32process': Mock(),
            'win32api': Mock(), 'win32con': Mock(), 'uiautomation': self.auto,
            'uiautomation.uiautomation': None, 'numpy': Mock(),
        }))
        for module in ('wechatauto.uia_driver', 'wechatauto.accessibility'):
            sys.modules.pop(module, None)
        ud = importlib.import_module('wechatauto.uia_driver')
        self.enterContext(patch.object(ud.WeChatUIA, '_pid_from_hwnd', staticmethod(lambda _: self.pid)))
        self.enterContext(patch.object(uia_compat, '_APPLIED', False))
        self.enterContext(patch.object(uia_boot, '_ensure_com', return_value=True))
        self.assertTrue(uia_compat.apply(False))
        self.driver = ud.WeChatUIA(hwnd=53)
        self.driver._win = self.root

    def test_deep_session_view_and_named_table_are_not_rows(self):
        self.assertEqual(uia_boot.tree_state(53, account_window=True), 'ok')
        self.assertIs(self.driver._session_list(), self.table)
        self.assertEqual(self.driver._session_rows_of(self.root), list(zip(
            ['样例甲', '文件传输助手', '样例乙'], self.rows)))
        self.assertIs(self.driver._chat_input(), self.edit)

    def test_main_title_with_unread_counter_still_requires_a_whole_match(self):
        for title in ('微信 (2)', '微信（99+）', 'WeChat(12)', 'Weixin'):
            self.assertTrue(uia_boot.is_wechat_main_title(title))
        for title in ('登录微信', '微信 (2) 设置', '群聊 - 微信', '微信(1）'):
            self.assertFalse(uia_boot.is_wechat_main_title(title))

    def test_send_button_belongs_to_the_same_composer_even_while_a_dialog_is_open(self):
        other = Control('mmui::XOutlineButton', '', '发送', 'ButtonControl')
        panel = Control('mmui::ChatInputView', '', '', 'GroupControl', self.edit, layer(self.send, 4))
        self.root = main_window(other, panel)
        self.assertIs(bg_sender.read_ui(53)['send_button'], self.send)
        self.send.IsOffscreen = True
        self.assertIsNone(bg_sender.read_ui(53)['send_xy'])
        self.send.IsOffscreen = False
        self.root = main_window(other, self.edit, self.send)
        self.assertIsNone(bg_sender.read_ui(53)['send_xy'])

    def test_stale_composer_or_two_visible_editors_block_submission(self):
        title = Control('mmui::XTextView', 'page.current_chat_name_label', '样例乙', 'TextControl')
        self.root = main_window(self.edit, self.send, title)
        self.assertIsNone(bg_sender.read_ui(53)['send_xy'])
        title.Name = '样例甲'
        self.assertIsNotNone(bg_sender.read_ui(53)['send_xy'])
        stale = Control('mmui::ChatInputField', 'chat_input_field', '样例乙', 'EditControl')
        self.root = main_window(self.edit, stale, self.send)
        self.assertIsNone(bg_sender.read_ui(53)['edit'])
        stale.IsOffscreen = True
        self.assertIs(bg_sender.read_ui(53)['edit'], self.edit)

    def test_repeated_sibling_cannot_stall_session_detection(self):
        self.rows[-1].sibling = self.rows[0]
        self.assertEqual([c for _, c in self.driver._session_rows_of(self.root)], self.rows)

    def test_explicit_standalone_chat_allowed_but_history_has_no_input(self):
        self.root.ClassName = 'mmui::ChatSingleWindow'
        self.assertIs(self.driver._find_main(), self.root)
        self.assertIs(self.driver._chat_input(), self.edit)
        self.root.ClassName = 'mmui::SearchMsgUniqueChatWindow'
        self.assertIsNone(self.driver._chat_input())

    def test_background_without_findall_reaches_the_send_toolbar(self):
        info = bg_sender.read_ui(53)
        self.assertEqual([row for _, row in info['rows']], self.rows)
        self.assertIs(info['edit'], self.edit)
        self.assertIs(info['send_button'], self.send)
        self.assertEqual(info['value'], '')
        self.assertEqual(info['chat'], '样例甲')

    def test_dotted_session_id_survives_extra_layout_and_class_change(self):
        self.table.AutomationId = 'MainView.chat.session_list'
        self.root = self.driver._win = main_window(layer(self.table, 15))
        self.assertEqual(uia_boot.tree_state(53, account_window=True), 'ok')
        self.assertTrue(self.driver._has_chat_ui(self.root))
        self.assertIs(self.driver._session_list(), self.table)
        self.assertEqual(len(bg_sender.read_ui(53)['rows']), 3)

    def test_legacy_session_class_accepts_direct_rows_but_no_header(self):
        header = Control('mmui::XTextView', '', '会话', 'TextControl')
        self.root = self.driver._win = main_window(
            Control('mmui::ChatSessionList', '', '', 'GroupControl', header, *self.rows))
        self.assertEqual([c for _, c in self.driver._session_rows_of(self.root)], self.rows)
        self.assertEqual([c for _, c in bg_sender.read_ui(53)['rows']], self.rows)

    def test_login_other_handle_and_unrelated_table_are_rejected(self):
        self.root = main_window(Control('mmui::XTableView', 'not_session_list', '会话', 'ListControl'))
        self.assertEqual(uia_boot.tree_state(53, account_window=True), 'shell')
        self.assertEqual(uia_boot.tree_state(52, account_window=True), 'unreachable')
        self.root.ClassName = 'mmui::LoginWindow'
        self.assertEqual(uia_boot.tree_state(53, account_window=True), 'login')

    def test_reused_handle_and_wrong_root_never_rebind(self):
        self.assertIs(self.driver._find_main(), self.root)
        self.pid += 1
        self.assertIsNone(self.driver._find_main())
        self.pid -= 1
        self.root.NativeWindowHandle = 99
        self.assertIsNone(self.driver._find_main())

    def test_chat_input_does_not_fall_back_to_generic_editor_or_viewport(self):
        for editor in (Control('mmui::XValidatorTextEdit', '', '查找成员', 'EditControl'),
                       Control('QWidget', 'chat_input_field.qt_scrollarea_viewport')):
            with self.subTest(cls=editor.ClassName):
                self.root = self.driver._win = main_window(editor)
                self.assertIsNone(self.driver._chat_input())
                self.assertIsNone(bg_sender.read_ui(53)['edit'])

    def test_row_names_remain_distinct_and_duplicate_targets_are_refused(self):
        duplicate = cell('样例乙')
        self.root = self.driver._win = main_window(Control(
            'mmui::XTableView', 'session_list', '会话', 'ListControl', *self.rows, duplicate), self.edit)
        self.driver.ensure_window = Mock(return_value=True)
        self.driver._activate = Mock()
        self.driver._click_ctrl = Mock()
        with patch('uia_navigation.search', return_value=False) as search:
            self.assertFalse(self.driver.open_chat('样例乙'))
        self.driver._click_ctrl.assert_not_called()
        search.assert_not_called()


if __name__ == '__main__':
    unittest.main()
