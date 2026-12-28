"""Execute the real heartbeat loop with inert boundaries; never import GUI/engine."""
import ast
import os
from pathlib import Path
import sys
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]


class StopLoop(Exception):
    pass


def heartbeat(rounds=8, cached=None, ready=None, hook=None,
              account_verified=True, moments=False, sending=False, *, read=None,
              integrity=None, own_integrity=None, configure=None):
    """驱动真实 bridge_heartbeat。

    控件树、窗口归属、权限和心跳接收端均为假对象，不导入引擎或操作客户端。
    """
    count = [0]
    runtime = SimpleNamespace(gui_lock=threading.Lock(), UIA_CACHE={'u': None},
        ACCOUNT={'verified': account_verified, 'hwnd': 123, 'pid': 1234, 'why': 'fixture'},
        db=SimpleNamespace(account='fixture-account', wxid='fixture-id'), _self_nick='fixture',
        token='fixture-token', bot_url='http://fixture/webhook',
        foreground_is_moments=Mock(return_value=moments),
        selected_window_ready=Mock(return_value=True),
        try_confirm_account_window_passive=ready or Mock(return_value=account_verified),
        wechat_window_alive=Mock(return_value=True), ensure_uia_ready=Mock(return_value={'ok': False}),
        listener_alive=Mock(return_value=True), ffmpeg_available=Mock(return_value=False),
        wechat_window_state=Mock(return_value='visible'),
        verified_wechat_pid=Mock(return_value=1234 if account_verified else None))

    runtime.gui = SimpleNamespace(_uia=cached, _get_uia=Mock(return_value=None))
    runtime.new_window_driver = Mock(return_value=runtime.gui)

    def sleep(_seconds):
        count[0] += 1
        if hook:
            hook(runtime, count[0])
        if count[0] >= rounds:
            raise StopLoop()
    g = SimpleNamespace(time=SimpleNamespace(sleep=sleep, monotonic=lambda: count[0] * 20),
                        SEND_STATE={'active': sending},
                        uia_boot=SimpleNamespace(tree_state=read or Mock(return_value='shell')),
                        ACCOUNT_GUARD=True, LOCAL_HTTP=SimpleNamespace(post=Mock(return_value=SimpleNamespace(raise_for_status=lambda: None, json=lambda: {}))),
                        log=Mock(), log_warn=Mock())
    if configure:
        configure(runtime, g)
    tree = ast.parse((ROOT / 'bridge/loop_mixin.py').read_text(encoding='utf-8-sig'))
    node = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == 'bridge_heartbeat')
    scope = {'G': g}
    exec(compile(ast.Module(body=[node], type_ignores=[]), 'isolated-heartbeat', 'exec'), scope)
    permissions = SimpleNamespace(bridge_integrity=integrity or Mock(return_value={}),
                                  integrity=own_integrity or Mock(return_value='unknown'))
    with patch.dict(sys.modules, {'process_integrity': permissions, 'ctypes': SimpleNamespace()}), \
            patch.object(sys, 'path', [str(ROOT / 'bridge'), *sys.path]):
        try:
            scope['bridge_heartbeat'](runtime)
        except StopLoop:
            pass
    return runtime, g


def paused_warnings(g):
    return [call for call in g.log_warn.call_args_list if '暂停后台' in str(call)]


class HeartbeatPauseTests(unittest.TestCase):
    def test_healthy_tree_without_driver_reports_ready_and_never_activates(self):
        runtime, g = heartbeat(rounds=2, read=Mock(return_value='ok'),
                               configure=lambda r, _: setattr(r, 'gui', None))
        self.assertEqual([c.kwargs['json']['uia'] for c in g.LOCAL_HTTP.post.call_args_list], [True, True])
        g.uia_boot.tree_state.assert_called_with(123, timeout=0.6, account_window=True)
        self.assertEqual(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia_state'], 'ready')
        runtime.new_window_driver.assert_not_called()
        runtime.ensure_uia_ready.assert_not_called()
        runtime.selected_window_ready.assert_not_called()
        self.assertIsNone(runtime.UIA_CACHE['u'])

    def test_rejected_cached_driver_does_not_repopulate_send_cache(self):
        runtime, g = heartbeat(rounds=1, cached=object())
        self.assertFalse(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])
        self.assertIsNone(runtime.UIA_CACHE['u'])
        self.assertEqual(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia_state'], 'not_ready')
        runtime.gui._get_uia.assert_not_called()

    def test_three_failures_retry_without_restart(self):
        read = Mock(side_effect=['shell', 'shell', 'shell', 'ok'])
        runtime, g = heartbeat(rounds=9, read=read)
        self.assertTrue(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])
        self.assertEqual(read.call_count, 4)
        runtime.new_window_driver.assert_not_called()

    def test_missing_account_can_be_confirmed_after_warmup_and_backoff(self):
        def configure(r, _):
            r.gui = None
            r.ACCOUNT.update(hwnd=0, pid=0)

            def confirm():
                if r.try_confirm_account_window_passive.call_count < 4:
                    return False
                r.ACCOUNT.update(verified=True, hwnd=456, pid=9876)
                r.verified_wechat_pid.return_value = 9876
                return True
            r.try_confirm_account_window_passive.side_effect = confirm

        runtime, g = heartbeat(rounds=6, read=Mock(return_value='ok'), account_verified=False,
                               configure=configure)
        rows = [c.kwargs['json'] for c in g.LOCAL_HTTP.post.call_args_list]
        self.assertTrue(all(row['uia_state'] == 'account_pending' for row in rows[:5]))
        self.assertEqual(rows[-1]['uia_state'], 'ready')
        self.assertEqual(rows[-1]['wechat_pid'], 9876)
        self.assertTrue(all(c.args == (456,) for c in g.uia_boot.tree_state.call_args_list))
        runtime.new_window_driver.assert_not_called()
        runtime.selected_window_ready.assert_not_called()

    def test_failed_confirmation_survives_busy_or_timeout_until_new_evidence(self):
        for skipped in ('sending', 'moments', 'timeout'):
            with self.subTest(skipped=skipped):
                def configure(r, g):
                    r.test_engine = g
                    now = [0.0]
                    g.time.monotonic = lambda: now[0]

                    def confirm():
                        n = r.try_confirm_account_window_passive.call_count
                        if n == 3 and skipped == 'timeout':
                            now[0] += 0.8
                        return n != 2
                    r.try_confirm_account_window_passive.side_effect = confirm

                def next_round(r, n):
                    r.test_engine.SEND_STATE['active'] = skipped == 'sending' and n == 2
                    r.foreground_is_moments.return_value = skipped == 'moments' and n == 2

                _, g = heartbeat(rounds=4, configure=configure, hook=next_round, read=Mock(return_value='ok'))
                rows = [c.kwargs['json'] for c in g.LOCAL_HTTP.post.call_args_list]
                self.assertEqual([r['account_ok'] for r in rows], [True, False, False, True])
                self.assertEqual([r['wechat_pid'] for r in rows], [1234, None, None, 1234])
                self.assertEqual([r['uia_state'] for r in rows], ['ready', 'account_pending', 'account_pending', 'ready'])
                self.assertEqual(g.uia_boot.tree_state.call_count, 2)

    def test_low_bridge_integrity_without_verified_wechat_is_self_only(self):
        own = Mock(return_value='low')
        pair = Mock()
        _, g = heartbeat(rounds=4, account_verified=False, own_integrity=own, integrity=pair)
        rows = [c.kwargs['json'] for c in g.LOCAL_HTTP.post.call_args_list]
        self.assertTrue(all(row['bridge_integrity'] == 'low' for row in rows))
        self.assertTrue(all(row['wechat_integrity'] == 'unknown' and row['wechat_pid'] is None for row in rows))
        own.assert_called_once_with(os.getpid())
        pair.assert_not_called()
        g.uia_boot.tree_state.assert_not_called()

    def test_fresh_account_evidence_is_independent_of_tree_access(self):
        for failure in ('unreachable', OSError('synthetic')):
            with self.subTest(failure=failure):
                read = Mock(side_effect=[failure])
                _, g = heartbeat(rounds=2, ready=Mock(side_effect=[False, True]), read=read)
                rows = [c.kwargs['json'] for c in g.LOCAL_HTTP.post.call_args_list]
                self.assertEqual([r['account_ok'] for r in rows], [False, True])
                self.assertEqual([r['uia_state'] for r in rows], ['account_pending', 'probe_error'])
                self.assertIsNone(rows[1]['uia'])

    def test_confirmation_timeout_cannot_start_tree_read_or_reuse_stale_capabilities(self):
        def configure(r, g):
            now = [0.0]
            g.time.monotonic = lambda: now[0]

            def confirm():
                now[0] += 1.2
                return True
            r.try_confirm_account_window_passive.side_effect = confirm

        permissions = Mock()
        _, g = heartbeat(rounds=1, configure=configure, integrity=permissions)
        self.assertEqual(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia_state'], 'timeout')
        permissions.assert_not_called()
        g.uia_boot.tree_state.assert_not_called()

    def test_unconfirmed_or_wrong_pid_never_authorizes_probe_or_permissions(self):
        for change in ('pending', 'stale', 'unverified'):
            with self.subTest(change=change):
                def configure(r, _):
                    if change == 'pending':
                        r.try_confirm_account_window_passive.return_value = False
                    elif change == 'stale':
                        r.verified_wechat_pid.return_value = None
                    else:
                        r.ACCOUNT['verified'] = False

                permissions = Mock()
                _, g = heartbeat(rounds=1, configure=configure, integrity=permissions)
                payload = g.LOCAL_HTTP.post.call_args.kwargs['json']
                self.assertFalse(payload['account_ok'])
                self.assertIsNone(payload['wechat_pid'])
                self.assertNotEqual(payload['uia_state'], 'ready')
                permissions.assert_not_called()
                g.uia_boot.tree_state.assert_not_called()

    def test_permission_evidence_and_denied_permission_have_distinct_results(self):
        for mismatch in (False, True):
            with self.subTest(mismatch=mismatch):
                level = 'high' if mismatch else 'unknown'
                integrity = Mock(return_value={'bridge_integrity': 'medium', 'wechat_integrity': level,
                                               'permission_mismatch': mismatch})
                _, g = heartbeat(rounds=1, integrity=integrity, read=Mock(return_value='ok'))
                payload = g.LOCAL_HTTP.post.call_args.kwargs['json']
                integrity.assert_called_once_with(1234)
                self.assertEqual(payload['bridge_integrity'], 'medium')
                self.assertEqual(payload['wechat_integrity'], level)
                self.assertEqual(payload['uia_state'], 'permission_mismatch' if mismatch else 'ready')
                self.assertIs(payload['uia'], not mismatch)
                if mismatch:
                    g.uia_boot.tree_state.assert_not_called()

    def test_lost_window_is_dropped_without_waiting_for_gui_lock(self):
        for locked in (False, True):
            with self.subTest(locked=locked):
                def configure(r, _):
                    r.wechat_window_alive.return_value = False
                    r.UIA_CACHE['u'] = object()
                    if locked:
                        r.gui_lock.acquire()
                runtime, g = heartbeat(rounds=1, configure=configure)
                self.assertEqual(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia_state'], 'window_unavailable')
                g.uia_boot.tree_state.assert_not_called()
                if locked:
                    runtime.gui_lock.release()
                else:
                    self.assertIsNone(runtime.gui)
                    self.assertIsNone(runtime.UIA_CACHE['u'])

    def test_busy_or_unbound_account_is_not_permission_to_discard_active_driver(self):
        for moments, sending in [(True, False), (False, True), (False, False)]:
            with self.subTest(moments=moments, sending=sending):
                def configure(r, _):
                    r.ACCOUNT['pid'] = None
                    r.UIA_CACHE['u'] = r.gui._uia
                    r.try_confirm_account_window_passive.return_value = False
                driver = object()
                runtime, g = heartbeat(rounds=1, configure=configure, moments=moments,
                                       sending=sending, cached=driver)
                self.assertIs(runtime.UIA_CACHE['u'], driver)
                self.assertIsNot(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'], True)
                g.uia_boot.tree_state.assert_not_called()

    def test_target_or_send_state_changes_during_read_discard_positive_result(self):
        for change in ('account', 'hwnd', 'pid', 'sending'):
            with self.subTest(change=change):
                def configure(r, g):
                    def read(*args, **kwargs):
                        if change == 'account':
                            r.db.account = 'another-fixture'
                        elif change == 'hwnd':
                            r.ACCOUNT['hwnd'] = 234
                        elif change == 'pid':
                            r.verified_wechat_pid.return_value = None
                        else:
                            g.SEND_STATE['active'] = True
                        return 'ok'
                    g.uia_boot.tree_state.side_effect = read
                _, g = heartbeat(rounds=1, configure=configure)
                self.assertIsNot(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'], True)
                self.assertEqual(g.uia_boot.tree_state.call_count, 1)

    def test_target_change_does_not_inherit_retry_or_permission_result(self):
        def change(r, n):
            if n == 3:
                r.ACCOUNT.update(hwnd=456, pid=9876)
                r.verified_wechat_pid.return_value = 9876
        levels = Mock(side_effect=lambda pid: {'permission_mismatch': pid == 1234})
        _, g = heartbeat(rounds=4, hook=change, integrity=levels, read=Mock(return_value='ok'))
        rows = [c.kwargs['json']['uia_state'] for c in g.LOCAL_HTTP.post.call_args_list]
        self.assertEqual(rows, ['permission_mismatch'] * 3 + ['ready'])
        g.uia_boot.tree_state.assert_called_once_with(456, timeout=0.6, account_window=True)

    def test_replaced_process_does_not_wait_for_old_tree_backoff(self):
        def replace(r, n):
            if n != 3:
                return
            # 微信重启后 ACCOUNT 仍保留旧值，直到被动复核重新确认了新进程。
            r.verified_wechat_pid.return_value = None

            def confirm():
                r.ACCOUNT.update(hwnd=456, pid=9876)
                r.verified_wechat_pid.return_value = 9876
                return True
            r.try_confirm_account_window_passive.side_effect = confirm

        read = Mock(side_effect=['shell'] * 3 + ['ok'])
        _, g = heartbeat(rounds=4, read=read, hook=replace)
        row = g.LOCAL_HTTP.post.call_args.kwargs['json']
        self.assertEqual((row['uia_state'], row['wechat_pid']), ('ready', 9876))
        self.assertEqual([call.args[0] for call in read.call_args_list], [123, 123, 123, 456])

    def test_hung_native_call_does_not_block_heartbeats_or_spawn_more_probes(self):
        blocked = threading.Event()
        finished = threading.Event()

        def hang(*args, **kwargs):
            try:
                blocked.wait(5)
                return 'ok'
            finally:
                finished.set()

        read = Mock(side_effect=hang)
        try:
            start = time.monotonic()
            _, g = heartbeat(rounds=12, read=read)
            self.assertLess(time.monotonic() - start, 3)
            self.assertEqual(read.call_count, 1)
            self.assertEqual(g.LOCAL_HTTP.post.call_count, 12)
            for call in g.LOCAL_HTTP.post.call_args_list:
                self.assertEqual(call.kwargs['json']['uia_state'], 'timeout')
                self.assertIsNone(call.kwargs['json']['uia'])
        finally:
            blocked.set()
            self.assertTrue(finished.wait(2))

    def test_over_budget_success_is_discarded_then_same_worker_can_recover(self):
        workers = []

        def configure(r, g):
            now = [0.0]
            g.time.monotonic = lambda: now[0]

            def read(*args, **kwargs):
                workers.append(threading.current_thread())
                if len(workers) == 1:
                    now[0] += 0.61
                    return 'ok'
                return 'shell' if len(workers) == 2 else 'ok'
            g.uia_boot.tree_state.side_effect = read
        _, g = heartbeat(rounds=3, configure=configure)
        states = [c.kwargs['json']['uia_state'] for c in g.LOCAL_HTTP.post.call_args_list]
        self.assertEqual(states, ['timeout', 'not_ready', 'ready'])
        self.assertEqual(len(set(workers)), 1)
        self.assertTrue(workers[0].daemon)

    def test_heartbeat_reports_process_for_permission_check(self):
        _, g = heartbeat(rounds=1)
        payload = g.LOCAL_HTTP.post.call_args.kwargs['json']
        self.assertEqual(payload['wechat_pid'], 1234)
        self.assertIn('bridge_elevated', payload)

    def test_repeated_empty_cache_pauses_background_probe_without_rebuilding(self):
        runtime, g = heartbeat(cached=None)
        self.assertEqual(runtime.try_confirm_account_window_passive.call_count, 3)
        self.assertEqual(g.uia_boot.tree_state.call_count, 3)
        runtime.selected_window_ready.assert_not_called()
        runtime.ensure_uia_ready.assert_not_called()
        runtime.new_window_driver.assert_not_called()
        runtime.gui._get_uia.assert_not_called()
        self.assertEqual(g.LOCAL_HTTP.post.call_count, 8)
        self.assertEqual(len(paused_warnings(g)), 1)

    def test_probe_exceptions_are_bounded_and_heartbeats_continue(self):
        read = Mock(side_effect=ValueError('fixture invalid PID'))
        runtime, g = heartbeat(cached=None, read=read)
        self.assertEqual(read.call_count, 3)
        for call in g.LOCAL_HTTP.post.call_args_list:
            self.assertEqual(call.kwargs['json']['uia_state'], 'probe_error')
            self.assertIsNone(call.kwargs['json']['uia'])
        runtime.new_window_driver.assert_not_called()
        self.assertEqual(g.LOCAL_HTTP.post.call_count, 8)
        self.assertTrue(runtime.ACCOUNT['verified'])

    def test_repeated_account_probe_failure_also_stops_background_probing(self):
        ready = Mock(return_value=False)
        runtime, g = heartbeat(rounds=5, ready=ready, account_verified=False)
        self.assertEqual(ready.call_count, 3)
        runtime.ensure_uia_ready.assert_not_called()
        runtime.new_window_driver.assert_not_called()
        g.uia_boot.tree_state.assert_not_called()
        self.assertFalse(runtime.ACCOUNT['verified'])
        self.assertTrue(all(not call.kwargs['json']['account_ok'] for call in g.LOCAL_HTTP.post.call_args_list))

    def test_readable_tree_resets_misses_without_rebuilding(self):
        cached = object()
        read = Mock(side_effect=['shell', 'shell'] + ['ok'] * 6)
        runtime, g = heartbeat(cached=cached, read=read)
        runtime.new_window_driver.assert_not_called()
        self.assertIsNone(runtime.UIA_CACHE['u'])
        self.assertIs(runtime.gui._uia, cached)
        self.assertEqual(runtime.try_confirm_account_window_passive.call_count, 8)
        self.assertTrue(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])
        self.assertEqual(paused_warnings(g), [])

    def test_window_recovery_without_send_never_rebuilds_driver(self):
        # 窗口恢复后心跳不会替用户重建驱动；真正的恢复留给实际发送流程。
        ready = Mock(side_effect=[False, False] + [True] * 6)
        runtime, g = heartbeat(cached=None, ready=ready)
        self.assertEqual(ready.call_count, 3)
        self.assertEqual(g.uia_boot.tree_state.call_count, 1)
        runtime.ensure_uia_ready.assert_not_called()
        runtime.new_window_driver.assert_not_called()
        self.assertEqual(len(paused_warnings(g)), 1)

    def test_success_between_failures_resets_the_counter(self):
        read = Mock(side_effect=['shell', 'ok'] * 4)
        runtime, g = heartbeat(read=read)
        self.assertEqual(runtime.try_confirm_account_window_passive.call_count, 8)
        runtime.new_window_driver.assert_not_called()
        self.assertIsNone(runtime.UIA_CACHE['u'])
        self.assertTrue(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])
        self.assertEqual(paused_warnings(g), [])

    def test_pause_message_is_logged_once_and_account_guard_is_preserved(self):
        runtime, g = heartbeat()
        self.assertEqual(len(paused_warnings(g)), 1)
        for call in g.LOCAL_HTTP.post.call_args_list:
            self.assertTrue(call.kwargs['json']['account_guard'])
            self.assertEqual(call.kwargs['headers']['x-bot-token'], 'fixture-token')
        # 新桥接的心跳线程从正常巡检重新开始，不把暂停状态落到用户配置中。
        recovered, new_g = heartbeat(rounds=1, read=Mock(return_value='ok'))
        recovered.try_confirm_account_window_passive.assert_called_once()
        self.assertTrue(new_g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])

    def test_healthy_connection_and_busy_sends_are_unaffected(self):
        for moments, sending in [(False, False), (True, False), (False, True)]:
            with self.subTest(moments=moments, sending=sending):
                runtime, g = heartbeat(cached=object(), moments=moments, sending=sending,
                                       read=Mock(return_value='ok'))
                self.assertEqual(g.LOCAL_HTTP.post.call_count, 8)
                self.assertEqual(paused_warnings(g), [])
                runtime.new_window_driver.assert_not_called()
                runtime.gui._get_uia.assert_not_called()
                if moments or sending:
                    runtime.selected_window_ready.assert_not_called()
                    runtime.try_confirm_account_window_passive.assert_not_called()
                    g.uia_boot.tree_state.assert_not_called()
                    self.assertEqual(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia_state'], 'checking')
                    self.assertIsNone(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])

    def test_send_cache_survives_backoff_but_requires_tree_evidence(self):
        uia = object()
        def send_completed(runtime, round_number):
            if round_number == 4:
                runtime.UIA_CACHE['u'] = uia
        read = Mock(side_effect=['shell', 'shell', 'shell', 'ok'])
        runtime, g = heartbeat(rounds=5, cached=None, hook=send_completed, read=read)
        self.assertEqual(runtime.try_confirm_account_window_passive.call_count, 4)
        runtime.ensure_uia_ready.assert_not_called()
        self.assertFalse(any(c.kwargs['json']['uia'] for c in g.LOCAL_HTTP.post.call_args_list[:4]))
        self.assertTrue(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])
        self.assertIs(runtime.UIA_CACHE['u'], uia)


if __name__ == '__main__':
    unittest.main()
