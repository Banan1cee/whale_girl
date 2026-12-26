"""Exercise the compatibility entry against thread-affine controls, without WeChat."""
import os
import sys
import threading
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path[:0] = [ROOT, os.path.join(ROOT, 'bridge')]
from bridge.compat import uia_compat
from bridge import bg_sender
from send_attempt import logical_operation
import uia_navigation as navigation


class ForegroundWatchTests(unittest.TestCase):
    def test_transient_activation_then_typing_in_other_app_is_not_takeover(self):
        watch = bg_sender._ForegroundWatch(100)
        watch.started_input = 123
        with patch.object(bg_sender, '_foreground_hwnd', return_value=100), \
                patch.object(bg_sender, '_last_input_tick', return_value=123):
            self.assertFalse(watch.user_takeover)
        with patch.object(bg_sender, '_foreground_hwnd', return_value=200), \
                patch.object(bg_sender, '_last_input_tick', return_value=124):
            self.assertFalse(watch.user_takeover)
        # The tick already observed in another app must not become a later WeChat input.
        with patch.object(bg_sender, '_foreground_hwnd', return_value=100), \
                patch.object(bg_sender, '_last_input_tick', return_value=124):
            self.assertFalse(watch.user_takeover)

    def test_actual_wechat_input_remains_latched_after_focus_leaves(self):
        watch = bg_sender._ForegroundWatch(100)
        watch.started_input = 123
        with patch.object(bg_sender, '_foreground_hwnd', return_value=100), \
                patch.object(bg_sender, '_last_input_tick', return_value=124):
            self.assertTrue(watch.user_takeover)
        with patch.object(bg_sender, '_foreground_hwnd', return_value=200):
            self.assertTrue(watch.user_takeover)


class SearchThreadTests(unittest.TestCase):
    def install(self, search):
        class Driver:
            current_pid = 10
            def __init__(self, timeout=15, search_timeout=2, hwnd=123):
                self.hwnd = hwnd
                self._bound_pid = self.current_pid
                self._win = SimpleNamespace(NativeWindowHandle=hwnd, ClassName='mmui::MainWindow',
                                            creator=threading.get_ident())

            def ensure_window(self):
                return True

            def current_chat(self):
                return None

            def _chat_input(self):
                return object()

            def _click_ctrl(self, control):
                clicks.append(control)
                return True

            def open_chat(self, *args):
                return search(self)

        clicks = []
        package = SimpleNamespace(uia_driver=SimpleNamespace(WeChatUIA=Driver,
            _title_is_main=lambda _: True, _find_by=lambda *a, **k: None))
        modules = {'wechatauto': package, 'uiautomation': SimpleNamespace(
            UIAutomationInitializerInThread=lambda: Initializer())}
        initialized = threading.local()

        class Initializer:
            def __enter__(self):
                initialized.ok = True

            def __exit__(self, *_):
                initialized.ok = False

        self.enterContext(patch.dict(sys.modules, modules))
        self.enterContext(patch.object(uia_compat, '_APPLIED', False))
        self.assertTrue(uia_compat.apply(False))
        return Driver, clicks, initialized

    def test_search_initializes_com_and_constructs_controls_in_own_thread(self):
        observations = []

        def search(driver):
            observations.append((threading.get_ident(), driver._win.creator,
                                 getattr(initialized, 'ok', False)))
            return False

        Driver, _, initialized = self.install(search)
        self.assertFalse(Driver().open_chat('fixture-target'))
        self.assertEqual(len(observations), 1)
        caller, creator, com_ready = observations[0]
        self.assertEqual(caller, creator)
        self.assertTrue(com_ready)

    def test_search_never_rebinds_to_reused_window_in_another_process(self):
        search = Mock(return_value=False)
        Driver, _, _ = self.install(search)
        parent = Driver()
        Driver.current_pid = 20
        with logical_operation() as operation:
            self.assertFalse(parent.open_chat('fixture-target'))
            search.assert_not_called()
            self.assertEqual(operation.result.status, 'cancelled')
            self.assertEqual(operation.result.reason, 'uia_search_window_process_changed')

    def test_timeout_stops_retry_and_late_click(self):
        release, done = threading.Event(), threading.Event()
        calls = []

        def search(driver):
            calls.append(1)
            try:
                release.wait(2)
                driver._click_ctrl('late-result')
            finally:
                done.set()
            return True

        Driver, clicks, _ = self.install(search)
        join = threading.Thread.join
        try:
            with logical_operation() as operation, patch.object(threading.Thread, 'join',
                    lambda thread, timeout=None: join(thread, min(timeout or 1, .02))):
                self.assertFalse(Driver().open_chat('fixture-target'))
                self.assertFalse(operation.can_continue())
                self.assertFalse(Driver().open_chat('fixture-target'))
                self.assertEqual(len(calls), 1)
                with logical_operation():
                    self.assertTrue(navigation.busy(123))
        finally:
            release.set()
            self.assertTrue(done.wait(2))
        self.assertEqual(clicks, [])

    def test_busy_window_blocks_a_new_operation_but_not_another_window(self):
        release, entered = threading.Event(), threading.Event()
        def search(driver):
            entered.set()
            release.wait(2)
            return False
        self.install(search)
        join = threading.Thread.join
        try:
            with logical_operation() as operation, patch.object(threading.Thread, 'join',
                    lambda thread, timeout=None: join(thread, .02)):
                self.assertFalse(navigation.search(456, object, search, operation))
            self.assertTrue(entered.is_set())
            with logical_operation() as operation:
                create = Mock()
                self.assertFalse(navigation.search(456, create, search, operation))
                create.assert_not_called()
                self.assertEqual(operation.result.reason, 'uia_search_busy')
            with logical_operation() as operation:
                self.assertTrue(navigation.search(789, object, lambda _: True, operation))
                self.assertTrue(operation.can_continue())
        finally:
            release.set()

    def test_search_value_failure_never_pastes_into_unverified_focus(self):
        def search(driver):
            driver._paste_into(object(), 'fixture-search')
            return True
        Driver, _, _ = self.install(search)
        Driver._set_text = Mock(return_value=False)
        with logical_operation() as operation:
            self.assertFalse(Driver().open_chat('fixture-target'))
            self.assertFalse(operation.can_continue())
            self.assertEqual(operation.result.reason, 'uia_search_value_unavailable')

    def test_expired_budget_never_constructs_worker_driver(self):
        self.install(lambda _: True)
        with logical_operation() as operation:
            operation.started -= operation.budget
            create = Mock()
            self.assertFalse(navigation.search(987, create, lambda _: True, operation))
            create.assert_not_called()


if __name__ == '__main__':
    unittest.main()
