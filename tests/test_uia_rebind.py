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
                   verified_wechat_pid=lambda: 21,
                   foreground_is_moments=lambda: False, uia_boot=boot, log=Mock())
        ensure = load_function('ensure_uia_ready', env)
        self.assertEqual(ensure()['res']['pid'], 21)
        self.assertEqual(boot.ensure.call_args.kwargs['expected_pid'], 21)
        self.assertTrue(ensure()['ok'])
        boot.ensure.assert_called_once()

    def test_stale_preheat_never_authorizes_reused_handle(self):
        boot = Mock()
        old = dict(ok=True, hwnd=10, pid=21)
        env = dict(ACCOUNT=dict(verified=True, hwnd=10, pid=21),
                   _UIA_READY=dict(ts=time.time(), ok=True, res=old),
                   verified_wechat_pid=lambda: 22,
                   foreground_is_moments=lambda: False, uia_boot=boot, log=Mock())
        ensure = load_function('ensure_uia_ready', env)
        self.assertFalse(ensure()['ok'])
        boot.ensure.assert_not_called()

    def test_lost_binding_does_not_repeat_global_preheat_inside_cooldown(self):
        boot = Mock()
        boot.describe.return_value = 'ready'
        boot.ensure.return_value = dict(ok=True, hwnd=11, pid=22)
        old = dict(ok=True, hwnd=10, pid=21)
        env = dict(ACCOUNT=dict(verified=False), _UIA_READY=dict(ts=time.time(), ok=True, res=old),
                   foreground_is_moments=lambda: False, uia_boot=boot, log=Mock())
        ensure = load_function('ensure_uia_ready', env)
        self.assertFalse(ensure()['ok'])
        boot.ensure.assert_not_called()

    def test_preheat_rechecks_pid_after_native_read_before_caching(self):
        boot = Mock()
        boot.describe.return_value = 'ready'
        old = dict(ok=True, hwnd=10, pid=20)
        boot.ensure.return_value = dict(ok=True, hwnd=10, pid=21)
        env = dict(ACCOUNT=dict(verified=True, hwnd=10, pid=21),
                   _UIA_READY=dict(ts=time.time(), ok=True, res=old),
                   verified_wechat_pid=lambda: 22 if boot.ensure.called else 21,
                   foreground_is_moments=lambda: False, uia_boot=boot, log=Mock())
        ensure = load_function('ensure_uia_ready', env)
        self.assertFalse(ensure()['ok'])
        self.assertIs(env['_UIA_READY']['res'], old)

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
        self.boot.ensure.assert_not_called()
        self.boot.tree_state.assert_called_with(10, timeout=0.3, account_window=True, expected_pid=21)

    def test_second_native_read_does_not_hold_the_send_lock(self):
        locked = []

        def read(*args, **kwargs):
            locked.append(self.runtime.send_lock.locked())
            return 'ok' if len(locked) == 2 else 'shell'

        self.boot.tree_state.side_effect = read
        self.check_state('ready')
        self.assertEqual(locked, [False, False])
        self.boot.ensure.assert_not_called()

    def test_second_read_never_outlives_probe_budget(self):
        now = [0.0]
        self.probe.engine.time = Obj(monotonic=lambda: now[0])

        def read(*args, **kwargs):
            now[0] = 0.48
            return 'shell'

        self.boot.tree_state.side_effect = read
        self.check_state('not_ready')
        self.boot.tree_state.assert_called_once()
        self.boot.ensure.assert_not_called()

    def test_recheck_rejects_a_minimized_window_after_the_read(self):
        visible = [True]

        def read(*args, **kwargs):
            if self.boot.tree_state.call_count == 1:
                return 'shell'
            visible[0] = False
            return 'ok'

        self.boot.tree_state.side_effect = read
        with patch('bridge.uia_status._expanded', side_effect=lambda _: visible[0]), \
                patch('bridge.uia_status._permissions', return_value={}):
            self.assertEqual(self.probe.sample().state, 'not_ready')
        self.probe.engine.log.assert_not_called()

    def test_pid_change_during_version_check_stops_second_read(self):
        self.runtime.verified_wechat_pid = lambda: 22 if self.boot.pick_window.called else 21
        self.check_state('checking')
        self.boot.tree_state.assert_called_once()
        self.boot.ensure.assert_not_called()

    def test_probe_closed_during_version_check_never_starts_recovery(self):
        def pick(*args, **kwargs):
            self.probe.close()
            return dict(hwnd=10, pid=21, version='4.2.2.16')

        self.boot.pick_window.side_effect = pick
        self.check_state('not_ready')
        self.boot.tree_state.assert_called_once()
        self.boot.ensure.assert_not_called()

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
            self.assertEqual(uia_boot.ensure(10, strict=True, expected_pid=21)['reason'], 'asleep')
            opened.assert_not_called()
            restore.assert_not_called()

    def test_strict_preheat_recognizes_bound_qt_session_but_rejects_wrong_process(self):
        row = Obj(ClassName='mmui::ChatSessionList', ProcessId=21, AutomationId='',
                  GetFirstChildControl=lambda: None, GetNextSiblingControl=lambda: None)
        root = Obj(NativeWindowHandle=10, ClassName='Qt51514QWindowIcon', ProcessId=21,
                   GetFirstChildControl=lambda: row)
        win = dict(hwnd=10, pid=21, version='4.2.2.16')
        with patch.object(uia_boot, 'pick_window', return_value=win), \
                patch.object(uia_boot, '_ensure_com', return_value=True), \
                patch.dict(sys.modules, uiautomation=Obj(ControlFromHandle=lambda _: root)), \
                patch.object(uia_boot, 'restore_wechat') as restore, \
                patch.object(uia_boot, '_open_process', return_value=(None, 5)) as opened:
            for parent, child, valid in ((21, 21, True), (22, 21, False), (21, 22, False)):
                with self.subTest(parent=parent, child=child):
                    root.ProcessId, row.ProcessId = parent, child
                    self.assertEqual(uia_boot.ensure(10, strict=True, expected_pid=21)['ok'], valid)
            opened.assert_not_called()
            restore.assert_not_called()

    def test_preheated_window_still_requires_a_fresh_tree(self):
        self.runtime._UIA_READY['res'].update(hwnd=10, pid=21)
        self.boot.tree_state.side_effect = ['shell', 'shell']
        self.check_state('not_ready')
        self.boot.ensure.assert_not_called()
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
