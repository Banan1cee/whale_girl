"""真实随包 UIA 驱动加桥接补丁，仅替换 Windows、控件和输入边界。"""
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
import uia_navigation
import window_activation


class UiaBoundaryTests(unittest.TestCase):
    def setUp(self):
        package = ModuleType('wechatauto')
        package.__path__ = [str(ROOT / 'vendor' / 'wechatauto')]
        package.rhythm = Mock()
        self.win = Obj(IsWindow=lambda h: h == 123, GetClassName=lambda h: 'Qt51514QWindowIcon',
                       GetWindowText=lambda h: self.title, IsIconic=lambda h: False,
                       IsWindowVisible=lambda h: False, GetWindowRect=lambda h: (0, 0, 860, 720),
                       EnumWindows=lambda cb, arg: cb(123, arg))
        self.title, self.pid = 'Weixin', 11
        self.process = Obj(GetWindowThreadProcessId=lambda h: (1, self.pid))
        self.root = Obj(NativeWindowHandle=123, ClassName='mmui::MainWindow', ProcessId=self.pid)
        self.auto = Mock()
        self.auto.ControlFromHandle.return_value = self.root
        self.enterContext(patch.dict(sys.modules, {
            'wechatauto': package, 'wechatauto.logger': Obj(wxlog=logging.getLogger('fixture')),
            'wechatauto.param': Obj(WxParam=Obj(ENABLE_HOT_ACTIVATE=False, BACKGROUND_SEND=False)),
            'wechatauto._uia_send': Obj(send=Mock(return_value=None)),
            'wechatauto.guia': Obj(WeChatGUI=type('GUI', (), {})),
            'win32gui': self.win, 'win32process': self.process, 'win32api': Mock(),
            'win32con': Mock(), 'uiautomation': self.auto, 'uiautomation.uiautomation': None,
            'numpy': Mock(),
        }))
        for module in ('wechatauto.uia_driver', 'wechatauto.accessibility'):
            sys.modules.pop(module, None)
        self.driver = importlib.import_module('wechatauto.uia_driver').WeChatUIA
        self.enterContext(patch.object(self.driver, '_pid_from_hwnd', staticmethod(lambda h: self.pid)))
        self.enterContext(patch.object(uia_compat, '_APPLIED', False))
        self.enterContext(patch.object(uia_boot, '_UIA_THREADS', set()))
        self.activate = self.enterContext(patch.object(window_activation, 'activate', return_value=True))

    def install(self, reverse=False):
        if not reverse:
            window_activation.install()
        self.assertTrue(uia_compat.apply(False))
        if reverse:
            window_activation.install()

    def test_bound_driver_never_inputs_after_pid_reuse_or_wrong_root(self):
        self.install()
        for pid, handle in ((11, 123), (22, 123), (None, 123), (11, 999)):
            with self.subTest(pid=pid, handle=handle):
                self.pid = 11
                driver = self.driver(hwnd=123)
                driver._paste_into = Mock()
                driver._paste_landed = Mock(return_value=(True, '', 1))
                driver._chat_input = Mock(return_value=Mock())
                self.pid, self.root.NativeWindowHandle = pid, handle
                expected = pid == 11 and handle == 123
                self.assertEqual(driver.send_text('fixture'), expected)
                self.assertEqual(driver._paste_into.call_count, int(expected))
                self.assertEqual(driver._chat_input.return_value.SendKeys.call_count, int(expected))

    def test_explicit_root_from_different_uia_process_is_rejected(self):
        self.install()
        self.root.ProcessId = self.pid + 1
        driver = self.driver(hwnd=123)
        self.assertFalse(driver.ensure_window(wake=False))
        self.activate.assert_not_called()

    def test_separate_windows_use_upstream_identity_without_main_window_navigation(self):
        self.install()
        self.root.Name = 'fixture-room'
        self.root.AutomationId = 'ChatSingleWindowfixture@chatroom'
        for kind in ('mmui::ChatSingleWindow', 'mmui::SearchMsgUniqueChatWindow'):
            with self.subTest(kind=kind), patch.object(uia_navigation, 'search', return_value=False) as search:
                self.root.ClassName = kind
                driver = self.driver(hwnd=123)
                driver.ensure_chat_page = Mock(return_value=True)
                self.assertFalse(driver.open_chat('other'))
                self.assertEqual(driver.open_chat(['fixture@chatroom', 'fixture-room']),
                                 kind == 'mmui::ChatSingleWindow')
                self.assertEqual(driver.open_chat('fixture@chatroom'), kind == 'mmui::ChatSingleWindow')
                driver.ensure_chat_page.assert_not_called()
                search.assert_not_called()

    def test_pid_is_checked_again_after_anchoring_qt_window(self):
        self.install()
        driver = self.driver(hwnd=123)
        self.root.ClassName = 'Qt51514QWindowIcon'
        self.root.GetChildren = lambda: [Obj(ClassName='mmui::ChatSessionList')]

        def anchor(hwnd):
            self.pid = 22
            return self.root
        driver._anchor = anchor
        self.assertFalse(driver.ensure_window(wake=False))
        self.activate.assert_not_called()

    def test_activation_order_preserves_quiet_and_cancel(self):
        self.install(reverse=True)
        driver = self.driver(hwnd=123)
        driver.quiet_mode = True
        self.assertTrue(driver.ensure_window(wake=False))
        self.activate.assert_not_called()
        driver.quiet_mode = False
        self.assertTrue(driver.ensure_window(wake=False))
        self.activate.assert_called_once_with(123)
        with patch.object(uia_navigation, 'check', side_effect=uia_navigation.NavigationStopped):
            with self.assertRaises(uia_navigation.NavigationStopped):
                driver._activate(self.root)
            with self.assertRaises(uia_navigation.NavigationStopped):
                driver._force_foreground(123)
        self.activate.assert_called_once_with(123)

    def test_host_activation_order_suppresses_quiet_and_keeps_foreground_path(self):
        self.install()
        driver = self.driver(hwnd=123)
        driver.quiet_mode = True
        self.assertTrue(driver.ensure_window(wake=False))
        self.activate.assert_not_called()
        driver.quiet_mode = False
        self.assertTrue(driver.ensure_window(wake=False))
        self.activate.assert_called_once_with(123)

    def test_driver_creation_does_not_steal_foreground_before_snapshot(self):
        from keyboard_guard import send_driver
        self.install()
        def build(refresh=False):
            driver = self.driver(hwnd=123)
            self.assertTrue(driver.ensure_window(wake=False))
            return driver
        for cached in (None, Obj(_whale_thread=object())):
            driver = send_driver(Obj(_get_uia=build, _uia=cached))
            self.activate.assert_not_called()
        self.assertTrue(driver.ensure_window(wake=False))
        self.activate.assert_called_once_with(123)

    def test_hidden_main_windows_allow_only_recognized_unread_suffixes(self):
        self.install()
        for title, accepted in (('Weixin (2)', True), ('微信（99+）', True), ('WeChat', True),
                                ('WeChat Settings', False), ('昵称', False), ('微信(设置)', False)):
            with self.subTest(title=title):
                self.title = title
                hwnds = self.driver()._wechat_hwnds()
                self.assertEqual(uia_boot.account_window_candidates(self.win, self.process, hwnds),
                                 [(123, 11)] if accepted else [])

    def test_qt_root_accepts_session_class_but_not_an_arbitrary_table(self):
        self.install()
        self.root.ClassName = 'Qt51514QWindowIcon'
        table = Obj(ClassName='mmui::XTableView', AutomationId='', GetChildren=lambda: [])
        self.root.GetChildren = lambda: [table]
        for hwnd in (123, None):
            with self.subTest(hwnd=hwnd):
                driver = self.driver(hwnd=hwnd)
                table.ClassName = 'mmui::XTableView'
                self.assertFalse(driver.ensure_window(wake=False))
                table.ClassName = 'mmui::ChatSessionList'
                self.assertTrue(driver.ensure_window(wake=False))
                self.assertIs(driver._session_list(self.root), table)

    def test_explicit_zero_never_falls_back_to_pinned_window(self):
        self.install()
        with patch.dict(uia_compat._PIN, hwnd=123):
            self.assertFalse(self.driver(hwnd=0).ensure_window(wake=False))
        self.activate.assert_not_called()

    def test_background_navigation_and_rows_use_bounded_sibling_reads(self):
        import ctypes
        with patch.object(ctypes, 'WinDLL', create=True):
            import bg_sender

        def node(cls, aid='', name=''):
            return Obj(ClassName=cls, Name=name, AutomationId=aid, GetChildren=Mock(return_value=[]),
                       GetFirstChildControl=lambda: None, GetNextSiblingControl=lambda: None)
        tabs = node('mmui::MainTabBar')
        tab = node('mmui::XTabBarItem', name='微信')
        sessions = node('mmui::ChatSessionList')
        row = node('mmui::ChatSessionCell', name='test-room')
        tabs.GetNextSiblingControl = lambda: sessions
        tabs.GetFirstChildControl = lambda: tab
        sessions.GetFirstChildControl = lambda: row
        row.GetNextSiblingControl = lambda: row
        self.root.GetChildren = Mock(return_value=[])
        self.root.GetFirstChildControl = lambda: tabs
        info = bg_sender.read_ui(123)
        self.root.GetChildren.assert_not_called()
        tabs.GetChildren.assert_not_called()
        sessions.GetChildren.assert_not_called()
        self.assertEqual(info['tabs'], [('微信', tab)])
        self.assertEqual(info['rows'], [('test-room', row)])

    def test_session_id_needs_exact_segment_and_correct_window(self):
        self.install()
        row = Obj(ClassName='mmui::XTableView', GetChildren=lambda: [])
        row.GetFirstChildControl = row.GetNextSiblingControl = lambda: None
        self.root.GetChildren = lambda: [row]
        self.root.GetFirstChildControl = lambda: row
        for aid, expected in (('MainView.session_list', 'ok'), ('session_list', 'ok'),
                              ('fake_session_list', 'shell'), ('', 'shell')):
            with self.subTest(aid=aid):
                row.AutomationId = aid
                self.assertEqual(self.driver()._session_list(self.root) is row, expected == 'ok')
                self.assertEqual(uia_boot.tree_state(123, account_window=True), expected)
                self.assertEqual(uia_boot.tree_state(999, account_window=True), 'unreachable')

    def test_session_probe_does_not_materialize_unbounded_sibling_lists(self):
        self.install()
        child = Obj(ClassName='mmui::XTableView', AutomationId='session_list',
                    GetRuntimeId=lambda: (42,), GetFirstChildControl=lambda: None)
        child.GetNextSiblingControl = Mock(return_value=child)
        self.root.GetFirstChildControl = lambda: child
        self.root.GetChildren = Mock(return_value=[child] * 25)
        self.assertEqual(uia_boot.tree_state(123, max_nodes=1, account_window=True), 'ok')
        self.root.GetChildren.assert_not_called()
        child.GetNextSiblingControl.assert_not_called()
        self.assertTrue(self.driver()._has_chat_ui(self.root))
        child.GetChildren = Mock(return_value=[])
        child.GetFirstChildControl = lambda: entry
        entry = Obj(Name='fixture', GetRuntimeId=lambda: (77,))
        entry.GetNextSiblingControl = Mock(return_value=entry)
        self.assertEqual(self.driver()._session_rows_of(self.root), [('fixture', entry)])
        child.GetChildren.assert_not_called()
        self.assertEqual(entry.GetNextSiblingControl.call_count, 1)


if __name__ == '__main__':
    unittest.main()
