"""串起桥接和随包驱动的真实方法，窗口、输入框和按键全用替身。"""
import sys
import unittest
from types import MethodType, SimpleNamespace
from typing import Optional
from unittest.mock import Mock, patch

from test_refactor_t14_attempts import SafeFixture, load


class SenderBindingTests(SafeFixture):
    def setUp(self):
        super().setUp()
        runtime, g, driver, methods = self.runtime()
        self.bot, self.driver = runtime, driver
        self.send = lambda: methods['send_text'](runtime, 'fixture text', 'fixture-room', 'fixture-peer')
        self.pid = 456
        self.enterContext(patch.dict(sys.modules, {
            'win32gui': SimpleNamespace(IsWindow=lambda h: h == 123),
            'win32process': SimpleNamespace(GetWindowThreadProcessId=lambda _: (1, self.pid)),
        }))
        runtime.db = SimpleNamespace(account='fixture-account', wxid='fixture-self')
        runtime.ACCOUNT.update(verified=True, hwnd=123, pid=self.pid)
        runtime.configured_account_dir = lambda: 'fixture-account'
        runtime._compat_mod = lambda: None
        for name in ('account_send_allowed', 'ensure_account_window'):
            method = load('bridge/account_mixin.py', name, {'G': g})
            setattr(runtime, name, MethodType(method, runtime))
        check_pid = load('bridge/window_mixin.py', 'verified_wechat_pid', {'G': g})
        runtime.verified_wechat_pid = MethodType(check_pid, runtime)

        # 复现同一 HWND 的驱动缓存命中，避免用固定 True 替代发送结果。
        gui = runtime.gui
        gui.main_hwnd, gui._uia, gui._uia_check_ts = 123, driver, self.wall[0]
        gui._get_uia = MethodType(load('vendor/wechatauto/guia.py', '_get_uia', {'time': g.time}), gui)
        driver.hwnd, driver._bound_pid = 123, self.pid
        driver._win = SimpleNamespace(NativeWindowHandle=123, ClassName='mmui::MainWindow')
        self.edit = SimpleNamespace(Name='fixture-room', SendKeys=Mock(),
                                    GetValuePattern=Mock(return_value=SimpleNamespace(Value='')))
        driver._chat_input.return_value = self.edit
        driver.timeout, driver._activate, driver._paste_into = 1, Mock(), Mock()
        driver._anchor = Mock(return_value=driver._win)
        compat = dict(ud=SimpleNamespace(), main_classes=(driver._win.ClassName,))
        driver._find_main = MethodType(load('bridge/compat/uia_compat.py', '_find_main', compat), driver)
        driver._paste_landed = Mock(return_value=(True, '', 1))
        scope = dict(Optional=Optional, CHAT_WINDOW_CLASSES=(), _clean_chat_name=str, rhythm=Mock())
        for name in ('current_chat', 'ensure_window', 'send_text'):
            setattr(driver, name, MethodType(load('vendor/wechatauto/uia_driver.py', name, scope), driver))

    def assert_no_input(self):
        self.assertFalse(self.send())
        self.driver._paste_into.assert_not_called()
        self.edit.SendKeys.assert_not_called()
        self.bot.recover_uia.assert_not_called()

    def test_cached_driver_for_another_pid_cannot_paste(self):
        self.driver._bound_pid = 789
        self.assert_no_input()

    def test_reused_handle_while_reading_composer_cannot_paste(self):
        def read():
            self.pid = 789
            return SimpleNamespace(Value='')
        self.edit.GetValuePattern.side_effect = read
        self.assert_no_input()

    def test_chat_switch_while_reading_composer_cannot_paste(self):
        def read():
            self.edit.Name = 'other-room'
            return SimpleNamespace(Value='')
        self.edit.GetValuePattern.side_effect = read
        self.assert_no_input()

    def test_similar_prefix_is_not_enough_to_press_enter_or_clear_a_draft(self):
        from send_attempt import last_result
        self.driver._paste_into.side_effect = lambda *a, **kw: setattr(
            self.edit.GetValuePattern.return_value, 'Value', 'fixture tex')
        self.send()
        self.edit.SendKeys.assert_not_called()
        self.driver._paste_into.assert_called_once()
        self.assertEqual(last_result().status, 'uncertain')
        self.bot.recover_uia.assert_not_called()

    def test_delayed_empty_composer_never_replays_enter(self):
        from send_attempt import last_result
        for delayed in (False, True):
            with self.subTest(expired=delayed):
                def values():
                    yield SimpleNamespace(Value='')
                    yield SimpleNamespace(Value='fixture text')
                    yield SimpleNamespace(Value='fixture text')
                    if delayed:
                        self.mono[0] += 41
                    yield SimpleNamespace(Value='')
                self.edit.SendKeys.reset_mock()
                self.edit.GetValuePattern.side_effect = values()
                self.assertTrue(self.send())
                self.edit.SendKeys.assert_called_once_with('{Enter}', waitTime=0.05)
                self.assertEqual(last_result().status, 'uncertain' if delayed else 'submitted')
                self.bot.recover_uia.assert_not_called()


if __name__ == '__main__':
    unittest.main()
