"""前台恢复期间的状态变化。使用真实 WindowMixin 方法和模拟的窗口与时钟。"""
import ast
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

BRIDGE = Path(__file__).resolve().parents[1] / 'bridge'
sys.path.insert(0, str(BRIDGE))
from send_attempt import logical_operation  # noqa: E402


class TextForegroundTests(unittest.TestCase):
    def setUp(self):
        self.elapsed = 0
        self.fg = 22
        self.pid = 41
        self.iconic = False
        self.visible = True
        self.change = lambda: None
        self.account = {'hwnd': 11, 'pid': 41, 'verified': True}
        self.gui = SimpleNamespace(
            IsWindow=lambda hwnd: hwnd == 11,
            GetForegroundWindow=lambda: self.fg,
            IsIconic=lambda _: self.iconic,
            IsWindowVisible=lambda _: self.visible,
            GetWindowLong=Mock(return_value=0), SetWindowPos=Mock(),
            SetForegroundWindow=Mock())
        self.enterContext(patch.dict(sys.modules, {
            'win32gui': self.gui,
            'win32process': SimpleNamespace(GetWindowThreadProcessId=lambda _: (1, self.pid)),
            'win32con': SimpleNamespace(GWL_EXSTYLE=-20, HWND_TOPMOST=-1, HWND_NOTOPMOST=-2,
                                        WS_EX_TOPMOST=8, SWP_NOMOVE=2, SWP_NOSIZE=1),
        }))
        self.g = SimpleNamespace(time=SimpleNamespace(sleep=self.sleep), log=Mock(),
                                 log_window_problem=Mock(), BACKGROUND_SEND=False)
        tree = ast.parse((BRIDGE / 'window_mixin.py').read_text(encoding='utf-8-sig'))
        cls = next(node for node in tree.body if isinstance(node, ast.ClassDef) and node.name == 'WindowMixin')
        scope = {'G': self.g}
        exec(compile(ast.Module(body=[cls], type_ignores=[]), 'window_mixin.py', 'exec'), scope)
        self.runtime = scope['WindowMixin']()
        self.runtime.ACCOUNT = self.account
        self.runtime.force_foreground = Mock(return_value=False)
        self.runtime.normalize_window = Mock()
        self.send = Mock(return_value=True)

    def sleep(self, duration):
        self.elapsed = round(self.elapsed + duration, 4)
        self.assertLessEqual(self.elapsed, 1.3)
        self.change()

    def test_delayed_activation_enters_adapter_exactly_once(self):
        def transition():
            if self.elapsed >= 0.45:
                self.fg = 11
        self.change = transition
        self.assertTrue(self.runtime.force_send_foreground(self.send, require_foreground=True))
        self.send.assert_called_once_with()
        self.assertLessEqual(self.runtime.force_foreground.call_count, 2)

    def test_minimized_restore_needs_a_second_activation_after_show(self):
        self.iconic = True
        def transition():
            if self.elapsed >= 0.30:
                self.iconic = False
        self.change = transition
        def activate(hwnd):
            if not self.iconic:
                self.fg = hwnd
        self.runtime.force_foreground.side_effect = activate
        self.assertTrue(self.runtime.force_send_foreground(self.send, require_foreground=True))
        self.assertEqual(self.runtime.force_foreground.call_count, 2)
        self.send.assert_called_once()

    def test_user_switch_or_rebound_window_cancels_without_input(self):
        for reason in ('other_window', 'reused_hwnd', 'changed_account'):
            with self.subTest(reason=reason), logical_operation(1) as op:
                self.fg, self.pid, self.elapsed = 22, 41, 0
                self.runtime.ACCOUNT = dict(self.account)
                def transition():
                    self.fg = 77 if reason == 'other_window' else 11
                    if reason == 'reused_hwnd':
                        self.pid = 43
                    if reason == 'changed_account':
                        self.runtime.ACCOUNT['hwnd'] = 77
                self.change = transition
                self.assertFalse(self.runtime.force_send_foreground(self.send, require_foreground=True))
                self.assertFalse(op.can_continue())
                self.assertFalse(op.effect_started)
                self.send.assert_not_called()

    def test_focus_refused_exits_with_actionable_reason_not_keyboard_fallback(self):
        with logical_operation(5) as op:
            self.assertFalse(self.runtime.with_window_on_top(self.send))
            self.assertEqual(op.result.reason, 'foreground_timeout')
            self.assertFalse(op.can_continue())
            self.assertLessEqual(self.runtime.force_foreground.call_count, 2)
            self.send.assert_not_called()

    def test_ready_window_does_not_wait_or_reactivate(self):
        self.fg = 11
        self.assertTrue(self.runtime.force_send_foreground(self.send, require_foreground=True))
        self.assertEqual(self.elapsed, 0)
        self.runtime.force_foreground.assert_not_called()
        self.send.assert_called_once()

    def test_normalization_can_lose_focus_before_input(self):
        self.fg = 11
        self.runtime.normalize_window.side_effect = lambda _: setattr(self, 'fg', 77)
        with logical_operation() as op:
            self.assertFalse(self.runtime.force_send_foreground(self.send, require_foreground=True))
            self.assertEqual(op.result.status, 'cancelled')
            self.send.assert_not_called()
