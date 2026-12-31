"""双开窗口回归。全部使用模拟窗口和进程，不操作微信。"""
from pathlib import Path
import sys
import threading
import time
import unittest
from types import SimpleNamespace as Obj
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / 'bridge'), str(ROOT / 'tests')]
from bridge import uia_boot
from bridge_ast import load_function
from bridge.uia_status import PassiveUiaProbe


class RebindTests(unittest.TestCase):
    def test_preheat_rechecks_reused_handle(self):
        boot = Mock()
        boot.describe.return_value = "ready"
        boot.ensure.return_value = dict(ok=True, hwnd=10, pid=21)
        old = dict(ok=True, hwnd=10, pid=20)
        env = dict(ACCOUNT=dict(verified=True, hwnd=10, pid=21),
                   _UIA_READY=dict(ts=time.time(), ok=True, res=old),
                   foreground_is_moments=lambda: False, uia_boot=boot, log=Mock())
        ensure = load_function('ensure_uia_ready', env)
        self.assertEqual(ensure()['res']['pid'], 21)
        self.assertEqual(boot.ensure.call_args.kwargs['expected_pid'], 21)
        self.assertTrue(ensure()['ok'])
        boot.ensure.assert_called_once()

    def setUp(self):
        self.boot = Mock()
        self.boot.pick_window.return_value = dict(hwnd=10, pid=21, version='4.2.2.16')
        self.boot.tree_state.side_effect = ['shell', 'ok']
        self.boot.ensure.return_value = dict(ok=True, hwnd=10, pid=21)
        self.runtime = Obj(db=Obj(account='fixture', wxid='test'), acct='fixture',
            ACCOUNT=dict(verified=True, hwnd=10, pid=21, why='微信进程持有该账号数据库'),
            send_lock=threading.Lock(), UIA_CACHE={}, foreground_is_moments=lambda: False,
            try_confirm_account_window_passive=lambda: True,
            verified_wechat_pid=lambda: 21, wechat_window_alive=lambda: True,
            _UIA_READY=dict(res=dict(ok=True, hwnd=12, pid=20, version='4.2.2.16')))
        self.probe = PassiveUiaProbe(self.runtime, Obj(SEND_STATE={}, time=time,
                                     uia_boot=self.boot, log=Mock(), log_warn=Mock()))
        self.addCleanup(self.probe.close)

    def check_state(self, expected):
        with patch('bridge.uia_status._expanded', return_value=True), patch('bridge.uia_status._permissions', return_value={}):
            self.assertEqual(self.probe.sample().state, expected)

    def test_replaced_account_window(self):
        self.check_state('ready')
        self.boot.pick_window.assert_called_once_with(10, strict=True)
        self.boot.ensure.assert_called_once_with(prefer_hwnd=10, expected_pid=21,
                                                 strict=True, max_candidates=1, settle=0.35)

    def test_delayed_login(self):
        self.runtime._UIA_READY = dict(res=None)
        self.check_state('ready')

    def test_unconfirmed_owner(self):
        self.runtime.ACCOUNT['why'] = ''
        self.check_state('not_ready')
        self.boot.ensure.assert_not_called()

    def test_other_pid(self):
        self.boot.pick_window.return_value['pid'] = 20
        self.check_state('not_ready')
        self.boot.ensure.assert_not_called()

    def test_unknown_version(self):
        self.boot.pick_window.return_value['version'] = 'other'
        self.check_state('not_ready')
        self.boot.ensure.assert_not_called()

    def test_strict_preheat_skips_global_restore(self):
        win = dict(hwnd=10, pid=21, version='4.2.2.16')
        with patch.object(uia_boot, 'pick_window', return_value=win), \
                patch.object(uia_boot, 'tree_state', return_value='shell'), \
                patch.object(uia_boot, 'restore_wechat') as restore, \
                patch.object(uia_boot, '_open_process', return_value=(None, 5)) as opened:
            self.assertFalse(uia_boot.ensure(10, strict=True, expected_pid=20)['ok'])
            opened.assert_not_called()
            self.assertFalse(uia_boot.ensure(10, strict=True, expected_pid=21)['ok'])
            opened.assert_called_once_with(21)
            restore.assert_not_called()

    def test_preheated_window_still_requires_a_fresh_tree(self):
        self.runtime._UIA_READY['res'].update(hwnd=10, pid=21)
        self.boot.tree_state.side_effect = ['shell', 'shell']
        self.check_state('not_ready')
        self.boot.ensure.assert_called_once()
        self.assertEqual(self.boot.tree_state.call_count, 2)

    def test_hidden_window(self):
        with patch('bridge.uia_status._expanded', return_value=False), \
                patch('bridge.uia_status._permissions', return_value={}):
            self.assertEqual(self.probe.sample().state, 'not_ready')
        self.boot.ensure.assert_not_called()

    def test_busy(self):
        with self.runtime.send_lock:
            self.check_state('not_ready')
        self.boot.ensure.assert_not_called()


if __name__ == '__main__':
    unittest.main()
