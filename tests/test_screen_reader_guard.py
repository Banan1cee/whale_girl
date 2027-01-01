"""只运行宿主代码。Win32 与依赖入口在导入前就换成内存替身。"""
import atexit
from concurrent.futures import ThreadPoolExecutor
import ctypes
from ctypes import wintypes
import importlib.util
from pathlib import Path
import sys
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]


def host_module(name):
    spec = importlib.util.spec_from_file_location('bridge.fixture_' + name, ROOT / 'bridge' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    with patch.object(sys, 'path', [str(ROOT), *sys.path]), \
            patch.object(ctypes, 'WinDLL', create=True), patch.object(ctypes, 'windll', create=True), \
            patch.object(atexit, 'register'), patch.dict(sys.modules, wechatauto=None):
        spec.loader.exec_module(module)
    return module


class ReaderTests(unittest.TestCase):
    def setUp(self):
        self.bg = host_module('bg_sender')
        self.reader = self.bg._ScreenReader
        self.state = False
        self.actions = []
        self.faults = {}
        self.enterContext(patch.object(ctypes, 'get_last_error', return_value=5, create=True))
        self.bg.user32.SystemParametersInfoW.side_effect = self.spi

    @property
    def writes(self):
        return [ui for action, ui in self.actions if action == 0x0047]

    def spi(self, action, ui, value, flags):
        self.actions.append((action, ui))
        fault = self.faults.get(len(self.actions))
        if fault == 'exception':
            raise OSError('inert fixture')
        if action == 0x0046:
            self.assertEqual((ui, flags), (0, 0))
            self.assertIsNotNone(value)
            # 失败时指针内容无效，即使碰巧与期望相同也不能采信。
            if fault != 'missing':
                ctypes.cast(value, ctypes.POINTER(wintypes.BOOL))[0] = int(self.state)
        else:
            self.assertEqual(action, 0x0047)
            self.assertIn(ui, (0, 1))
            self.assertIsNone(value)
            self.assertEqual(flags, 0x02)
            if fault != 'unchanged':
                self.state = bool(ui)
        return fault != 'failed'

    def test_passive_probe_never_requests_activation_or_input(self):
        info = dict(nodes=[], edit=None, chat=None, value=None, send_xy=None, rows=[])
        self.bg.user32.GetForegroundWindow.return_value = 9
        with patch.object(self.bg, 'read_ui', return_value=info) as read, \
                patch.object(self.bg, '_ensure_tree', return_value=info) as activate, \
                patch.object(self.bg, 'send') as send:
            result = self.bg.probe(hwnd=42, log=Mock())
        read.assert_called_once_with(42)
        activate.assert_not_called()
        send.assert_not_called()
        self.bg.user32.ShowWindow.assert_not_called()
        self.assertIs(result['screen_reader'], False)
        self.bg.shutdown()
        self.assertEqual(self.actions, [(0x0046, 0)])

    def test_existing_true_is_never_changed_even_when_user_later_switches_off(self):
        self.state = True
        self.assertTrue(self.reader.enable())
        self.state = False
        self.assertFalse(self.reader.enable())
        self.bg.shutdown()
        self.assertEqual(self.writes, [])

    def test_unknown_initial_state_never_writes(self):
        self.faults[1] = 'failed'
        self.assertFalse(self.reader.enable())
        self.assertTrue(self.reader._last_error)
        self.bg.shutdown()
        self.assertEqual(self.writes, [])

    def test_uninitialized_bool_is_not_evidence_of_a_disabled_flag(self):
        self.faults[1] = 'missing'
        self.assertFalse(self.reader.enable())
        self.bg.shutdown()
        self.assertEqual(self.writes, [])

    def test_user_turns_off_an_existing_flag_after_passive_observation(self):
        self.state = True
        self.assertTrue(self.reader.enabled())
        self.state = False
        self.assertFalse(self.reader.enable())
        self.bg.shutdown()
        self.assertEqual(self.writes, [])

    def test_failed_passive_read_is_unknown(self):
        self.faults[1] = 'exception'
        self.assertIsNone(self.reader.enabled())
        self.assertEqual(self.writes, [])

    def test_failed_set_cannot_be_confirmed_by_matching_state(self):
        self.faults[2] = 'failed'
        self.assertFalse(self.reader.enable())
        self.bg.shutdown()
        self.assertEqual(self.writes, [1])

    def test_failed_readback_never_claims_or_restores_a_change(self):
        self.faults[3] = 'failed'
        self.assertFalse(self.reader.enable())
        self.bg.shutdown()
        self.assertEqual(self.writes, [1])

    def test_inconsistent_readback_does_not_claim_user_change(self):
        self.faults[2] = 'unchanged'
        self.assertFalse(self.reader.enable())
        self.state = True
        self.bg.shutdown()
        self.assertEqual(self.writes, [1])
        self.assertTrue(self.state)

    def test_observed_manual_change_relinquishes_ownership(self):
        self.assertTrue(self.reader.enable())
        self.state = False
        self.assertFalse(self.reader.enabled())
        self.state = True
        self.bg.shutdown()
        self.assertTrue(self.state)
        self.assertEqual(self.writes, [1])

    def test_manual_off_is_not_overwritten_on_exit(self):
        self.assertTrue(self.reader.enable())
        self.state = False
        self.bg.shutdown()
        self.assertEqual(self.writes, [1])

    def test_unreadable_exit_cannot_clear_the_flag(self):
        self.assertTrue(self.reader.enable())
        self.faults[4] = 'exception'
        self.assertFalse(self.reader.restore())
        self.bg.shutdown()
        self.assertEqual(self.writes, [1])

    def test_failed_restore_readback_is_not_success_or_reason_to_retry(self):
        self.assertTrue(self.reader.enable())
        self.faults[6] = 'failed'
        self.assertFalse(self.reader.restore())
        self.state = True
        self.bg.shutdown()
        self.assertEqual(self.writes, [1, 0])
        self.assertTrue(self.state)

    def test_failed_restore_set_is_never_retried(self):
        self.assertTrue(self.reader.enable())
        self.faults[5] = 'failed'
        self.assertIs(self.reader.restore(), False)
        self.assertIs(self.reader.restore(), False)
        self.assertEqual(self.writes, [1, 0])

    def test_shutdown_during_enable_waits_for_the_original_readback(self):
        setting, release, closing = threading.Event(), threading.Event(), threading.Event()

        def block(action, ui, value, flags):
            if action == 0x0047 and ui == 1:
                setting.set()
                if not release.wait(5):
                    raise TimeoutError('fixture stalled')
            return self.spi(action, ui, value, flags)

        def shutdown():
            closing.set()
            return self.bg.shutdown()

        self.bg.user32.SystemParametersInfoW.side_effect = block
        with ThreadPoolExecutor(max_workers=2) as pool:
            setup = pool.submit(self.reader.enable)
            try:
                self.assertTrue(setting.wait(5))
                cleanup = pool.submit(shutdown)
                self.assertTrue(closing.wait(5))
                self.assertFalse(cleanup.done())
            finally:
                release.set()
            self.assertTrue(setup.result(timeout=5))
            self.assertTrue(cleanup.result(timeout=5))
        self.assertEqual(self.actions, [(70, 0), (71, 1), (70, 0), (70, 0), (71, 0), (70, 0)])
        self.assertFalse(self.state)

    def test_concurrent_lifecycle_and_duplicate_shutdown(self):
        with ThreadPoolExecutor(max_workers=6) as pool:
            self.assertTrue(all(pool.map(lambda _: self.reader.enable(), range(20))))
            list(pool.map(lambda _: self.bg.shutdown(), range(20)))
        self.assertEqual(self.writes, [1, 0])
        self.assertFalse(self.state)
        self.assertFalse(self.reader.enable())
        self.assertEqual(self.writes, [1, 0])


class DependencyIsolationTests(unittest.TestCase):
    def setUp(self):
        self.host = host_module('window_activation')
        self.original = Mock(return_value=True)
        self.access = SimpleNamespace(SPI_GETSCREENREADER=0x1046, SPI_SETSCREENREADER=0x1047,
                                      _spi_screen_reader=self.original)
        self.driver = type('Driver', (), {})
        self.enterContext(patch.dict(sys.modules, {'wechatauto.accessibility': self.access}))

    def test_install_blocks_only_wrong_api_and_cached_caller_never_reports_success(self):
        cached_caller = lambda enabled: self.access._spi_screen_reader(enabled)
        self.host.install_uia(self.driver)
        guard = self.access._spi_screen_reader
        self.host.install_uia(self.driver)
        self.assertIs(self.access._spi_screen_reader, guard)
        self.assertFalse(cached_caller(True))
        self.assertFalse(cached_caller(False))
        self.original.assert_not_called()
        self.host.uninstall_screen_reader_guard()
        self.host.uninstall_screen_reader_guard()
        self.assertIs(self.access._spi_screen_reader, self.original)
        self.host.install_uia(self.driver)
        self.assertFalse(cached_caller(True))

    def test_uninstall_preserves_a_later_external_replacement(self):
        self.host.install_uia(self.driver)
        replacement = self.access._spi_screen_reader = Mock()
        self.host.uninstall_screen_reader_guard()
        self.assertIs(self.access._spi_screen_reader, replacement)

    def test_other_api_versions_are_untouched(self):
        self.access.SPI_GETSCREENREADER = 0x0046
        self.access.SPI_SETSCREENREADER = 0x0047
        self.host.install_uia(self.driver)
        self.assertIs(self.access._spi_screen_reader, self.original)


if __name__ == '__main__':
    unittest.main()
