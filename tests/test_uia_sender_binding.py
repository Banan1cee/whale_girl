"""串起桥接和随包驱动的真实方法，窗口、输入框和按键全用替身。"""
import sys
import unittest
from types import MethodType, SimpleNamespace
from typing import Optional
from unittest.mock import Mock, patch

from keyboard_fixture import KeyboardFixture
from test_refactor_t14_attempts import SafeFixture, load


class SenderBindingTests(SafeFixture):
    def setUp(self):
        super().setUp()
        runtime, g, driver, methods = self.runtime(native_composer=True)
        self.desktop = KeyboardFixture(self, runtime, driver)
        self.enterContext(patch.dict(sys.modules, {'wechatauto': SimpleNamespace(rhythm=Mock())}))
        self.bot, self.driver = runtime, driver
        self.send = lambda: methods['send_text'](runtime, 'fixture text', 'fixture-room', 'fixture-peer')
        self.pid = 456
        self.enterContext(patch.dict(sys.modules, {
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
        driver._win.ClassName = 'mmui::MainWindow'
        self.edit = self.desktop.composer
        self.edit.GetValuePattern = Mock(return_value=SimpleNamespace(Value=''))
        scope = dict(Optional=Optional, CHAT_WINDOW_CLASSES=(), _clean_chat_name=str)
        driver.current_chat = MethodType(load('vendor/wechatauto/uia_driver.py', 'current_chat', scope), driver)

    def assert_no_input(self):
        self.assertFalse(self.send())
        self.assertEqual(self.desktop.keys, [])
        self.assertEqual(self.desktop.clip, 'fixture-old-clipboard')
        self.driver.send_text.assert_not_called()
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

    def test_delayed_empty_composer_never_replays_enter(self):
        from send_attempt import last_result
        for delayed in (False, True):
            with self.subTest(expired=delayed):
                desktop = self.desktop
                desktop.keys.clear()
                pending = True

                def read():
                    nonlocal pending
                    if 13 not in desktop.keys:
                        return SimpleNamespace(Value=self.edit.value)
                    if pending:
                        pending = False
                        return SimpleNamespace(Value='fixture text')
                    if delayed:
                        self.mono[0] += 41
                    return SimpleNamespace(Value='')

                self.edit.GetValuePattern.side_effect = read
                self.assertTrue(self.send())
                self.assertEqual(desktop.keys, [86, 13])
                self.driver.send_text.assert_not_called()
                self.assertEqual(last_result().status, 'uncertain' if delayed else 'submitted')
                self.bot.recover_uia.assert_not_called()


if __name__ == '__main__':
    unittest.main()
