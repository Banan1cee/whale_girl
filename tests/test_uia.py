"""Windows 微信 UIA 离线回归。运行 python -B tests/test_uia.py，无需登录微信。"""
from contextlib import nullcontext
import ctypes
import importlib
import logging
import os
from pathlib import Path
import sys
import threading
import time
from types import ModuleType, SimpleNamespace as Obj
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / 'bridge'), str(ROOT / 'tests')]
from bridge_ast import load_function as _load_function
from bridge import uia_boot as boot
from bridge.compat import uia_compat
from send_attempt import logical_operation
import uia_navigation as navigation
from test_refactor_t14_attempts import SafeFixture

with patch.object(ctypes, 'WinDLL', create=True) if sys.platform != 'win32' else nullcontext():
    from bridge import bg_sender
    from test_bg_live_encoding import BackgroundWindowFixture
    import bg_media


def load_function(name, environment):
    environment.setdefault('foreground_is_moments', lambda: False)
    return _load_function(name, environment)


class BootTests(unittest.TestCase):
    def test_pick_window_skips_pid_without_dll(self):
        wins = [dict(hwnd=h, pid=h, title='微信', cls='Qt51514QWindowIcon',
                     area=100, foreground=h == 1) for h in (1, 2)]
        dlls = {2: (1, 2, str(Path('Weixin', '4.2.0.9', 'Weixin.dll')))}
        gate = Obj(_weixin_dll_module=dlls.get)
        with patch.dict(sys.modules, {'wechatauto.accessibility': Obj(AccessibilityGate=gate)}), \
                patch.object(boot, '_iter_windows', return_value=wins):
            for prefer in (0, 1, 2):
                win = boot.pick_window(prefer_hwnd=prefer)
                self.assertEqual((win['hwnd'], win['version']), (2, '4.2.0.9'))
            dlls.clear()
            self.assertIsNone(boot.pick_window())

    def test_candidate_rvas_dedupe_and_order(self):
        gate = Obj(_qaccessible_candidate_rvas=lambda _: [10, 20, 10])
        api = Obj(AccessibilityGate=gate, QACCESSIBLE_ACTIVE_RVA_BY_VERSION={})
        with patch.dict(sys.modules, {'wechatauto.accessibility': api}), \
                patch.dict(boot.KNOWN_GATE_RVA, {}, clear=True):
            self.assertEqual(boot.candidate_rvas('test.dll', '4.2.0.9'), [10, 20])
            boot.KNOWN_GATE_RVA['4.2.0.9'] = 20
            self.assertEqual(boot.candidate_rvas('test.dll', '4.2.0.9'), [20, 10])

    def test_describe_explains_diagnostic_results(self):
        for reason, label in [('already', 'UIA 可用'), ('activated', '已物化'), ('no_window', '没找到微信主窗'),
                              ('denied', '管理员'), ('no_candidates', '4.2.0.9'), ('not_materialized', '微信 4.2.0.9')]:
            msg = boot.describe(dict(ok=reason in ('already', 'activated'), reason=reason, version='4.2.0.9', rva=10))
            self.assertIn(label, msg)
            if reason == 'not_materialized':
                self.assertNotIn('空壳', msg)


class RecoveryTests(unittest.TestCase):
    def test_tree_markers_accept_moments_page_without_session_list(self):
        # 4.2.x 的「发现/朋友圈」页没有会话列表；只认会话列表会把正常控件树判成空壳。
        for marker in ('mmui::MainView', 'mmui::MainTabBar'):
            self.assertIn(marker, boot.TREE_MARKERS)

    def test_unknown_process_owner_can_warm_uia_before_account_confirmation(self):
        for owns, same_chat, expected in [(None, True, True), (None, False, False), (False, True, False)]:
            with self.subTest(owns=owns, same_chat=same_chat):
                activated = set()
                probe = Mock()
                probe._wechat_hwnds.return_value = [222]
                probe._hot_activate_accessibility.side_effect = lambda h: activated.add(h)
                probe._anchor.return_value = Obj(ClassName='Qt51514QWindowIcon')
                names = ['recent-one', 'recent-two'] if same_chat else ['other-one', 'other-two']
                probe._session_rows_of.side_effect = lambda _c: [(n, None) for n in names] if activated else []
                probe._row_score = None
                gui = Obj(GetWindowThreadProcessId=None)
                process = Obj(GetWindowThreadProcessId=lambda _h: (1, 333))
                env = dict(acct='selected-account', WINDOW_HWND=0, ACCOUNT={'verified': False},
                           db=Obj(account='selected-account'),
                           _window_account_matches=Mock(return_value=owns),
                           _account_recent_names=lambda: ['recent-one', 'recent-two'],
                           _explain_unverified=lambda fallback: fallback, rebind_uia=Mock(), _compat_mod=lambda: None,
                           log=Mock(), uia_boot=Obj(account_window_candidates=lambda *_: [(222, 333)]))
                env['_probe_wechat_windows'] = load_function('_probe_wechat_windows', env)
                with patch.dict(sys.modules, {'win32gui': gui, 'win32process': process,
                                              'wechatauto.uia_driver': Obj(WeChatUIA=lambda: probe)}):
                    result = load_function('pick_account_window', env)()
                self.assertEqual(result, expected)
                self.assertEqual(env['ACCOUNT'].get('verified', False), expected)
                if owns is False:
                    probe._hot_activate_accessibility.assert_not_called()
                else:
                    probe._hot_activate_accessibility.assert_called_once_with(222)

    def setUp(self):
        boot._LAST_RESTORE[0] = 0

    def test_warmup_keeps_shell_out_of_ready_cache(self):
        for prerequisite, state, hwnd in [(False, 'ok', 123), (True, 'shell', 123),
                                             (True, 'ok', 456), (True, 'ok', 123)]:
            with self.subTest(prerequisite=prerequisite, state=state, hwnd=hwnd):
                uia = Obj(hwnd=hwnd, is_materialized=Mock(return_value=True))
                gui = Obj(_get_uia=Mock(return_value=uia))
                probe = Mock(return_value=state)
                env = dict(selected_window_ready=Mock(return_value=True), gui_lock=nullcontext(),
                           ensure_uia_ready=Mock(return_value={'ok': prerequisite, 'res': {'hwnd': 123}}),
                           gui=gui, UIA_CACHE={'u': object()}, time=Obj(sleep=Mock()),
                           pick_account_window=Mock(return_value=True), ACCOUNT={'hwnd': 0},
                           uia_boot=Obj(tree_state=probe),
                           log=Mock(), safe_name=Mock(), explain_uia_failure=Mock())
                env['uia_driver_ready'] = load_function('uia_driver_ready', env)
                load_function('warmup', env)()
                success = prerequisite and state == 'ok' and hwnd == 123
                self.assertIs(env['UIA_CACHE']['u'], uia if success else None)
                self.assertEqual(gui._get_uia.call_count, int(prerequisite))
                if prerequisite and hwnd == 123:
                    probe.assert_called_once_with(123, timeout=0.6, account_window=True)
                else:
                    probe.assert_not_called()

    def test_compat_installs_chat_page_detection_on_driver(self):
        class Driver:
            _win = Obj(ClassName='fixture-main')
            _chat_input = Mock(return_value=None)
            _chat_page_ready = Mock(return_value=True)
            back_to_chat_tab = Mock()
            open_chat = Mock()

        package = Obj(uia_driver=Obj(WeChatUIA=Driver, _title_is_main=Mock()))
        navigate = Driver.back_to_chat_tab
        with patch.dict(sys.modules, {'wechatauto': package}), patch.object(uia_compat, '_APPLIED', False):
            self.assertTrue(uia_compat.apply(verbose=False))
            self.assertTrue(Driver().ensure_chat_page())
            navigate.assert_not_called()

    def test_recovery_requires_materialized_driver(self):
        uia = Obj(hwnd=123, is_materialized=Mock(return_value=True))
        probe = Mock(side_effect=['shell', 'ok'])
        env = dict(gui=Obj(_get_uia=Mock(return_value=uia)), gui_lock=nullcontext(),
                   wechat_window_alive=Mock(return_value=True), UIA_CACHE={'u': object()},
                   ACCOUNT={'verified': True, 'hwnd': 456}, uia_boot=Obj(tree_state=probe),
                   log=Mock(), log_warn=Mock())
        env['uia_driver_ready'] = load_function('uia_driver_ready', env)
        recover = load_function('recover_uia', env)
        self.assertFalse(recover())
        probe.assert_not_called()
        self.assertIsNone(env['UIA_CACHE']['u'])
        env['ACCOUNT']['hwnd'] = 123
        self.assertFalse(recover())
        self.assertIsNone(env['UIA_CACHE']['u'])
        self.assertTrue(recover())
        self.assertIs(env['UIA_CACHE']['u'], uia)

    def test_repeated_checks_without_main_window_never_launch_wechat(self):
        with patch.object(boot, 'pick_window', return_value=None), \
                patch.object(boot, 'launch_wechat') as launch, \
                patch.object(boot.subprocess, 'Popen') as popen:
            for _ in range(4):
                self.assertEqual(boot.ensure()['reason'], 'no_window')
            launch.assert_not_called()
            popen.assert_not_called()

    def test_restore_never_launches_or_forces_foreground(self):
        for visible in (False, True):
            gui = Mock(IsWindowVisible=lambda _: visible, IsIconic=lambda _: False)
            with self.subTest(visible=visible), patch.dict(sys.modules, win32gui=gui, win32con=Obj(SW_SHOWNOACTIVATE=4)), \
                    patch.object(boot, '_LAST_RESTORE', [0.0]), patch.object(boot, 'tree_state', return_value='shell'), \
                    patch.object(boot, 'click_tray_icon', return_value=False), \
                    patch.object(boot, 'wake_by_hotkey', return_value=not visible) as wake, \
                    patch.object(boot.subprocess, 'Popen') as start:
                self.assertEqual(boot.restore_wechat(dict(hwnd=123, pid=456, version='4.2.0.9')), not visible)
                if not visible:
                    wake.assert_called_once_with(123, log=None)
                gui.ShowWindow.assert_not_called()
                gui.SetForegroundWindow.assert_not_called()
                start.assert_not_called()

    def test_only_visible_wrong_account_is_not_implicitly_selected(self):
        candidate = (111, None, ['共同会话', '另一个账号的会话'])
        env = dict(acct='selected-account', WINDOW_HWND=0, ACCOUNT={'verified': False},
                   db=Obj(account='selected-account'),
                   _probe_wechat_windows=lambda: (None, [candidate], []),
                   _account_recent_names=lambda: ['共同会话', '所选账号的会话'],
                   _explain_unverified=lambda fallback: fallback,
                   log=Mock())
        self.assertFalse(load_function('pick_account_window', env)())
        self.assertFalse(env['ACCOUNT']['verified'])
        self.assertEqual(env['ACCOUNT']['hwnd'], 0)

    def test_window_ownership_requires_a_unique_target(self):
        for windows, resolved, selected in [
            ([(222, 333)], None, (222, 333)),
            ([(222, 333), (444, 555)], (444, 555), (444, 555)),
            ([(111, 333), (222, 444)], None, None),
            ([(111, 333), (222, 333)], None, None),
        ]:
            with self.subTest(windows=windows):
                resolve = Mock(return_value=(resolved, []))
                env = dict(acct='selected-account', WINDOW_HWND=0, ACCOUNT={'verified': False}, log=Mock(),
                           _probe_wechat_windows=lambda: (None, [], windows), rebind_uia=Mock(),
                           uia_boot=Obj(resolve_account_windows=resolve))
                self.assertEqual(load_function('pick_account_window', env)(), bool(selected))
                self.assertEqual(env['ACCOUNT']['verified'], bool(selected))
                if len(windows) == 1:
                    resolve.assert_not_called()
                if selected:
                    self.assertEqual((env['ACCOUNT']['hwnd'], env['ACCOUNT']['pid']), selected)
                    env['rebind_uia'].assert_called_once_with(selected[0])
                else:
                    env['rebind_uia'].assert_not_called()

    def test_account_probe_does_not_inspect_or_activate_other_windows_when_owner_is_known(self):
        windows = {
            111: ('mmui::MainWindow', '微信'),
            222: ('mmui::MainWindow', 'WeChat'),
            333: ('Qt51514QWindowIcon', 'WeChat Settings'),
            444: ('mmui::LoginWindow', 'WeChat'),
            555: ('Qt51514QWindowIcon', 'Weixin'),
        }
        win32gui = Obj(GetClassName=lambda hwnd: windows[hwnd][0],
                                   GetWindowText=lambda hwnd: windows[hwnd][1],
                                   IsIconic=lambda hwnd: hwnd == 222,
                                   GetWindowPlacement=lambda hwnd: (0, 2, (), (), (0, 0, 722, 601)),
                                   GetWindowRect=lambda hwnd: (0, 0, 175, 197) if hwnd == 555 else (0, 0, 722, 601))
        win32process = Obj(GetWindowThreadProcessId=lambda hwnd: (1, 223 if hwnd == 555 else hwnd + 1))
        probe = Mock()
        probe._wechat_hwnds.return_value = list(windows)
        driver = Obj(WeChatUIA=lambda: probe)
        owner = Mock(side_effect=lambda pid: pid == 223)
        env = dict(acct='selected-account', ACCOUNT={'verified': False},
                   _window_account_matches=owner, ensure_uia_ready=Mock())
        with patch.dict(sys.modules, {'win32gui': win32gui, 'win32process': win32process,
                                      'wechatauto.uia_driver': driver}):
            self.assertEqual(load_function('_probe_wechat_windows', env)()[1:], ([], [(222, 223)]))
            self.assertEqual(load_function('wechat_main_window_count', env)(), 2)
        env['ensure_uia_ready'].assert_not_called()
        probe._hot_activate_accessibility.assert_not_called()
        probe._anchor.assert_not_called()
        self.assertEqual([c.args[0] for c in owner.call_args_list], [112, 223])

    def test_account_tree_needs_session_controls_on_the_exact_hwnd(self):
        root = Obj(NativeWindowHandle=222, ClassName='Qt51514QWindowIcon', GetChildren=Mock())
        child = Obj(ClassName='mmui::XTableView', GetChildren=lambda: [])
        root.GetChildren.return_value = [child]
        auto = Obj(ControlFromHandle=lambda _h: root)
        with patch.dict(sys.modules, {'uiautomation': auto}), patch.object(boot, '_ensure_com', return_value=True):
            self.assertEqual(boot.tree_state(222), 'ok')
            self.assertEqual(boot.tree_state(222, account_window=True), 'shell')
            child.ClassName = 'mmui::ChatSessionList'
            self.assertEqual(boot.tree_state(222, account_window=True), 'ok')
            self.assertEqual(boot.tree_state(111, account_window=True), 'unreachable')
            root.ClassName = 'mmui::LoginWindow'
            self.assertEqual(boot.tree_state(222, account_window=True), 'login')

    def test_resolve_main_window_requires_process_and_chat_evidence(self):
        windows = [(111, 333), (222, 333)]
        gui = Obj(IsIconic=lambda _: False, IsWindowVisible=lambda _: True,
                  GetClassName=lambda _: 'Qt51514QWindowIcon', GetAncestor=lambda h, _: h,
                  GetWindowRect=lambda _: (0, 0, 900, 531))
        process = Obj(GetWindowThreadProcessId=lambda _: (1, 333))
        self.enterContext(patch.dict(sys.modules, win32gui=gui, win32process=process))
        read = self.enterContext(patch.object(boot, 'tree_state', side_effect=['shell', 'ok', 'ok', 'ok']))
        picked, evidence = boot.resolve_account_windows(windows)
        self.assertEqual(picked, (222, 333))
        self.assertEqual([row['size'] for row in evidence], [(900, 531)] * 2)
        self.assertIsNone(boot.resolve_account_windows(windows)[0])
        self.assertTrue(all(call.kwargs['account_window'] for call in read.call_args_list))

        # 同进程的隐藏辅助窗口可以排除。可见同尺寸窗口或跨进程窗口不能合并。
        read.side_effect, read.return_value = None, 'shell'
        gui.GetClassName = lambda h: 'mmui::MainWindow' if h == 222 else 'Qt51514QWindowIcon'
        self.assertIsNone(boot.resolve_account_windows(windows)[0])
        gui.IsWindowVisible = lambda h: h == 222
        for small in (False, True):
            with self.subTest(small=small):
                if small:
                    gui.GetClassName = lambda _: 'Qt51514QWindowIcon'
                    gui.GetWindowRect = lambda h: (0, 0, 262, 296) if h == 111 else (0, 0, 1120, 689)
                process.GetWindowThreadProcessId = lambda _: (1, 333)
                picked, evidence = boot.resolve_account_windows(windows)
                self.assertEqual(picked, (222, 333))
                if small:
                    self.assertEqual([row['picked'] for row in evidence if 'picked' in row], ['largest_in_single_pid'])
                process.GetWindowThreadProcessId = lambda h: (1, 444 if h == 111 else 333)
                self.assertIsNone(boot.resolve_account_windows(windows)[0])

    def test_prefer_main_windows_drops_small_same_pid_helper_only(self):
        sizes = {1: (1120, 689), 2: (262, 296), 3: (262, 296)}
        gui = Obj(IsIconic=lambda _: False, GetWindowRect=lambda h: (0, 0) + sizes[h])
        with patch.dict(sys.modules, win32gui=gui):
            self.assertEqual(boot.prefer_main_windows([(1, 9), (2, 9), (3, 8)]), [(1, 9), (3, 8)])

    def test_wake_by_hotkey_presses_twice_until_tree_recovers(self):
        with patch.object(boot, '_send_hotkey', return_value=True) as hotkey, \
                patch.object(boot.time, 'sleep', lambda _s: None):
            def tree(*_a, **_k):
                # 第一次热键可能只是把开关拨回托盘；第二次才真正打开。
                return 'ok' if hotkey.call_count >= 2 else 'shell'
            with patch.object(boot, 'tree_state', side_effect=tree):
                self.assertTrue(boot.wake_by_hotkey(123, wait=0.01))
            self.assertEqual(hotkey.call_count, 2)

    def test_wake_by_hotkey_does_nothing_when_tree_is_healthy(self):
        with patch.object(boot, 'tree_state', return_value='ok'), \
                patch.object(boot, '_send_hotkey') as hotkey:
            self.assertTrue(boot.wake_by_hotkey(123))
            hotkey.assert_not_called()

    def test_ensure_without_wake_never_opens_a_hidden_window(self):
        win = dict(hwnd=123, pid=456, version='4.2.0.9')
        with patch.object(boot, 'pick_window', return_value=win), \
                patch.object(boot, 'tree_state', return_value='shell'), \
                patch.object(boot, 'restore_wechat') as restore:
            res = boot.ensure(wake=False)
            self.assertEqual(res['reason'], 'asleep')
            restore.assert_not_called()

    def test_ensure_pulses_gate_when_byte_is_already_one(self):
        win = dict(hwnd=123, pid=456, version='4.2.0.9', dll=r'C:\Weixin.dll', base=0x140000000)
        writes = []
        with patch.object(boot, 'pick_window', return_value=win), \
                patch.object(boot, 'tree_state', side_effect=['shell', 'ok']), \
                patch.object(boot, 'restore_wechat', return_value=False), \
                patch.object(boot, '_open_process', return_value=(999, 0)), \
                patch.object(boot, 'candidate_rvas', return_value=[0xB4F7C08]), \
                patch.object(boot, '_read_byte', return_value=1), \
                patch.object(boot, '_write_byte', side_effect=lambda _h, _a, value: writes.append(value) or True), \
                patch.object(boot, '_remember'), \
                patch.object(boot, '_close'):
            res = boot.ensure(settle=0.1)
        self.assertEqual(res['reason'], 'activated')
        self.assertEqual(writes, [0, 1])

    def test_stray_login_window_filter_keeps_wide_or_tall_main_windows(self):
        windows = [
            dict(hwnd=100, pid=1, title='微信'),
            dict(hwnd=200, pid=1, title='微信'),   # 同进程 442x581 登录小窗：关
            dict(hwnd=300, pid=1, title='微信'),   # 1000x400：宽够，保留
            dict(hwnd=400, pid=1, title='微信'),   # 500x700：高够，保留
            dict(hwnd=500, pid=2, title='微信'),   # 另一个账号的小窗也不能关
        ]
        sizes = {100: (1120, 689), 200: (442, 581), 300: (1000, 400), 400: (500, 700),
                 500: (442, 581)}
        gui = Obj(GetWindowRect=lambda h: (0, 0) + sizes[h],
                              PostMessage=Mock())
        process = Obj(GetWindowThreadProcessId=lambda _h: (1, 1))
        with patch.dict(sys.modules, {'win32gui': gui, 'win32process': process}), \
                patch.object(boot, '_iter_windows', return_value=windows), \
                patch.object(boot, 'tree_state', return_value='shell'):
            boot.close_stray_login_windows(100)
        self.assertEqual([c.args[0] for c in gui.PostMessage.call_args_list], [200])

    def test_stray_login_cleanup_requires_confirmed_process(self):
        for owner in [None, Obj(GetWindowThreadProcessId=Mock(side_effect=OSError)),
                      Obj(GetWindowThreadProcessId=lambda _h: (1, 0))]:
            with self.subTest(owner=owner):
                gui = Obj(GetWindowRect=lambda _h: (0, 0, 442, 581),
                                      PostMessage=Mock())
                with patch.dict(sys.modules, {'win32gui': gui, 'win32process': owner}), \
                        patch.object(boot, '_iter_windows', return_value=[
                            dict(hwnd=200, pid=2, title='微信')]), \
                        patch.object(boot, 'tree_state', return_value='shell'):
                    boot.close_stray_login_windows(100)
                gui.PostMessage.assert_not_called()

    def test_wechat_title_has_priority_over_a_large_detached_chat(self):
        windows = [
            dict(hwnd=111, pid=1, title='Detached chat', cls='QtQWindowIcon', area=900000, foreground=True),
            dict(hwnd=222, pid=2, title='WeChat', cls='QtQWindowIcon', area=100000, foreground=False),
            dict(hwnd=333, pid=3, title='WeChat', cls='mmui::LoginWindow', area=200000, foreground=True),
        ]
        gate = Obj(_weixin_dll_module=Mock(return_value=(1, 2, 'Weixin.dll')))
        accessibility = Obj(AccessibilityGate=gate)
        with patch.dict(sys.modules, {'wechatauto.accessibility': accessibility}), \
                patch.object(boot, '_iter_windows', return_value=windows):
            self.assertEqual(boot.pick_window()['hwnd'], 222)

    def test_known_window_is_used_for_probe_and_driver_without_generic_fallback(self):
        requested = 222
        uia = Obj(ensure=Mock(return_value={'ok': False, 'reason': 'no_window'}),
                              describe=lambda _: '所选窗口暂不可用')
        gui = Mock()
        env = dict(acct='selected-account', ACCOUNT={'verified': False}, uia_boot=uia, WeChatGUI=gui,
                   _UIA_READY={'ts': 0}, log=Mock())
        ensure = load_function('ensure_uia_ready', env)
        new_driver = load_function('new_window_driver', env)
        # 账号未确认时仍然要允许 UIA 物化，否则「等账号确认」和「等控件树」互相死锁。
        self.assertFalse(ensure(force=True)['ok'])
        uia.ensure.assert_called_once_with(prefer_hwnd=0, log=env['log'],
                                           strict=False, wake=True)
        with self.assertRaises(RuntimeError):
            new_driver()
        gui.assert_not_called()
        uia.ensure.reset_mock()
        env['ACCOUNT'].update(hwnd=requested, verified=True)
        self.assertFalse(ensure(force=True)['ok'])
        uia.ensure.assert_called_once_with(prefer_hwnd=requested, log=env['log'],
                                           strict=True, wake=True)
        new_driver()
        gui.assert_called_once_with(hwnd=requested)

    def test_heartbeat_can_keep_wechat_asleep(self):
        uia = Obj(ensure=Mock(return_value={'ok': False, 'reason': 'asleep'}),
                              describe=lambda _: 'UIA 待命')
        env = dict(acct='', ACCOUNT={'verified': False}, uia_boot=uia,
                   _UIA_READY={'ts': 0}, log=Mock())
        ensure = load_function('ensure_uia_ready', env)
        self.assertFalse(ensure(force=True, wake=False)['ok'])
        uia.ensure.assert_called_once_with(prefer_hwnd=0, log=env['log'],
                                           strict=False, wake=False)

    def test_strict_probe_will_not_wake_another_wechat_window(self):
        gate = Obj(_weixin_dll_module=Mock(return_value=(1, 2, 'Weixin.dll')))
        accessibility = Obj(AccessibilityGate=gate)
        with patch.dict(sys.modules, {'wechatauto.accessibility': accessibility}), \
                patch.object(boot, '_iter_windows', return_value=[{'hwnd': 111, 'pid': 1, 'cls': 'mmui::MainWindow'}]), \
                patch.object(boot, 'restore_wechat') as restore:
            self.assertEqual(boot.ensure(prefer_hwnd=222, strict=True)['reason'], 'no_window')
            restore.assert_not_called()
            gate._weixin_dll_module.assert_not_called()


class StopLoop(Exception):
    pass


def heartbeat(rounds=8, cached=None, ready=None, hook=None,
              account_verified=True, moments=False, sending=False, *, read=None,
              integrity=None, own_integrity=None, configure=None):
    """驱动真实 bridge_heartbeat。

    控件树、窗口归属、权限和心跳接收端均为假对象，不导入引擎或操作客户端。
    """
    count = [0]
    runtime = Obj(gui_lock=threading.Lock(), UIA_CACHE={'u': None},
        ACCOUNT={'verified': account_verified, 'hwnd': 123, 'pid': 1234, 'why': 'fixture'},
        db=Obj(account='fixture-account', wxid='fixture-id'), _self_nick='fixture',
        token='fixture-token', bot_url='http://fixture/webhook',
        foreground_is_moments=Mock(return_value=moments),
        selected_window_ready=Mock(return_value=True),
        try_confirm_account_window_passive=ready or Mock(return_value=account_verified),
        wechat_window_alive=Mock(return_value=True), ensure_uia_ready=Mock(return_value={'ok': False}),
        listener_alive=Mock(return_value=True), ffmpeg_available=Mock(return_value=False),
        wechat_window_state=Mock(return_value='visible'),
        verified_wechat_pid=Mock(return_value=1234 if account_verified else None))

    runtime.gui = Obj(_uia=cached, _get_uia=Mock(return_value=None))
    runtime.new_window_driver = Mock(return_value=runtime.gui)

    def sleep(_seconds):
        count[0] += 1
        if hook:
            hook(runtime, count[0])
        if count[0] >= rounds:
            raise StopLoop()
    g = Obj(time=Obj(sleep=sleep, monotonic=lambda: count[0] * 20),
                        SEND_STATE={'active': sending},
                        uia_boot=Obj(tree_state=read or Mock(return_value='shell')),
                        ACCOUNT_GUARD=True, LOCAL_HTTP=Obj(post=Mock(return_value=Obj(raise_for_status=lambda: None, json=lambda: {}))),
                        log=Mock(), log_warn=Mock())
    if configure:
        configure(runtime, g)
    permissions = Obj(bridge_integrity=integrity or Mock(return_value={}),
                                  integrity=own_integrity or Mock(return_value='unknown'))
    with patch.dict(sys.modules, {'process_integrity': permissions, 'ctypes': Obj()}), \
            patch.object(sys, 'path', [str(ROOT / 'bridge'), *sys.path]):
        try:
            load_function('bridge_heartbeat', {'self': runtime, 'G': g})()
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

    def test_restored_window_rechecks_the_tree_on_the_next_heartbeat(self):
        gui = Obj(IsWindowVisible=lambda h: h == 123, IsIconic=Mock(side_effect=[True, False]))
        read = Mock(side_effect=['shell'] * 3 + ['ok'])
        with patch.dict(sys.modules, win32gui=gui):
            runtime, g = heartbeat(rounds=5, read=read)
        states = [c.kwargs['json']['uia_state'] for c in g.LOCAL_HTTP.post.call_args_list]
        self.assertEqual(states, ['not_ready'] * 4 + ['ready'])
        self.assertEqual(read.call_count, 4)
        runtime.ensure_uia_ready.assert_not_called()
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
            'wechatauto.param': Obj(WxParam=Obj(ENABLE_HOT_ACTIVATE=False, BACKGROUND_SEND=False)),
            'win32gui': Obj(IsWindow=lambda h: h == 53), 'win32process': Mock(),
            'win32api': Mock(), 'win32con': Mock(), 'uiautomation': self.auto,
            'uiautomation.uiautomation': None, 'numpy': Mock(),
        }))
        for module in ('wechatauto.uia_driver', 'wechatauto.accessibility'):
            sys.modules.pop(module, None)
        ud = importlib.import_module('wechatauto.uia_driver')
        self.enterContext(patch.object(ud.WeChatUIA, '_pid_from_hwnd', staticmethod(lambda _: self.pid)))
        self.enterContext(patch.object(uia_compat, '_APPLIED', False))
        self.enterContext(patch.object(boot, '_ensure_com', return_value=True))
        self.assertTrue(uia_compat.apply(False))
        self.driver = ud.WeChatUIA(hwnd=53)
        self.driver._win = self.root

    def test_deep_session_view_and_named_table_are_not_rows(self):
        self.assertEqual(boot.tree_state(53, account_window=True), 'ok')
        self.assertIs(self.driver._session_list(), self.table)
        self.assertEqual(self.driver._session_rows_of(self.root), list(zip(
            ['样例甲', '文件传输助手', '样例乙'], self.rows)))
        self.assertIs(self.driver._chat_input(), self.edit)

    def test_upstream_collapsed_search_button_is_callable_through_class_and_instance(self):
        for cls, role in [('mmui::XHBoxView', 'GroupControl'), ('QPushButton', 'ButtonControl')]:
            with self.subTest(cls=cls):
                button = Control(cls, '', '搜索', role)
                root = main_window(layer(button, 20))
                self.assertIs(type(self.driver)._search_button(root), button)
                self.assertIs(self.driver._search_button(root), button)

    def test_upstream_timeline_requires_one_visible_list_without_reading_posts(self):
        from wechatauto.uia_driver import _find_timeline
        feed = Control('mmui::XTableView', 'MainView.sns_list', '', 'ListControl')
        feed.GetFirstChildControl = Mock(side_effect=AssertionError('must not read posts'))
        self.assertIs(_find_timeline(main_window(layer(feed, 20))), feed)
        other = Control('mmui::TimeLineListView', '', '', 'ListControl')
        root = main_window(feed, other)
        self.assertIsNone(_find_timeline(root))
        other.IsOffscreen = True
        self.assertIs(_find_timeline(root), feed)
        feed.GetFirstChildControl.assert_not_called()

    def test_chat_input_respects_upstream_visibility_scope_and_uniqueness(self):
        stale = Control('QWidget', 'panel.chat_input_field', 'other', 'EditControl')
        root = main_window(stale, self.edit)
        self.assertIsNone(self.driver._chat_input(root))
        stale.IsOffscreen = True
        self.assertIs(self.driver._chat_input(root), self.edit)
        self.edit.AutomationId = 'MainView.leave_message_view.chat_input_field'
        self.assertIsNone(self.driver._chat_input(root))

    def test_main_title_with_unread_counter_still_requires_a_whole_match(self):
        for title in ('微信 (2)', '微信（99+）', 'WeChat(12)', 'Weixin'):
            self.assertTrue(boot.is_wechat_main_title(title))
        for title in ('登录微信', '微信 (2) 设置', '群聊 - 微信', '微信(1）'):
            self.assertFalse(boot.is_wechat_main_title(title))

    def test_42216_main_window_with_nonstandard_title_needs_verified_process_and_ui(self):
        gui = Obj(GetClassName=lambda _: 'Qt51514QWindowIcon', GetWindowText=lambda _: '昵称',
                  GetWindowRect=lambda _: (0, 0, 900, 650), IsWindowVisible=lambda _: True,
                  IsIconic=lambda _: False, GetAncestor=lambda h, _: h)
        process = Obj(GetWindowThreadProcessId=lambda _: (1, self.pid))
        exe = Obj(name=lambda: 'Weixin.exe')
        with patch.dict(sys.modules, win32process=process, psutil=Obj(Process=lambda _: exe)):
            pending = set()
            self.assertEqual(boot.account_window_candidates(gui, process, [53]), [])
            self.assertEqual(boot.account_window_candidates(gui, process, [53], pending), [(53, 72)])
            self.assertEqual(pending, {(53, 72)})
            def confirmed():
                return boot.is_wechat_account_window(gui, 53, 72)
            self.assertTrue(confirmed())
            gui.GetWindowText = lambda _: ''
            self.assertTrue(confirmed())
            gui.GetWindowText = lambda _: '微信'
            gui.GetWindowRect = lambda _: (0, 0, 245, 650)
            self.assertTrue(confirmed())
            for field, value in (('ClassName', 'mmui::ChatSingleWindow'),
                                 ('ProcessId', 71), ('NativeWindowHandle', 99)):
                with patch.object(self.root, field, value):
                    self.assertFalse(confirmed())
            with patch.object(self.auto, 'ControlFromHandle', return_value=main_window(self.edit)):
                self.assertFalse(confirmed())
            with patch.object(self.auto, 'ControlFromHandle', side_effect=AssertionError) as read:
                for obj, field, fn in ((gui, 'IsWindowVisible', lambda _: False),
                                       (gui, 'GetAncestor', lambda *_: 999),
                                       (exe, 'name', lambda: 'demo.exe'),
                                       (process, 'GetWindowThreadProcessId', lambda _: (1, 73))):
                    with patch.object(obj, field, fn):
                        self.assertFalse(confirmed())
                read.assert_not_called()

    def test_alternate_window_proof_never_masks_another_full_window_or_trusts_a_retitle(self):
        gui = Obj(GetClassName=lambda _: 'Qt51514QWindowIcon', GetWindowText=lambda _: '微信',
                  GetWindowRect=lambda _: (0, 0, 900, 650), IsWindowVisible=lambda h: h == 53,
                  IsIconic=lambda _: False, GetAncestor=lambda h, _: h)
        rows = [(52, 72), (53, 72)]
        process = Obj(GetWindowThreadProcessId=lambda _: (1, 72))
        with patch.dict(sys.modules, win32process=process, psutil=Obj(Process=lambda _: Obj(name=lambda: 'Weixin.exe'))):
            self.assertCountEqual(boot.confirmed_main_windows(gui, rows, {rows[1]}), rows)
            self.root.ClassName = 'mmui::ChatSingleWindow'
            self.assertEqual(boot.confirmed_main_windows(gui, rows, {rows[1]}), rows[:1])

    def test_passive_probe_reads_only_the_verified_process_and_removes_its_small_helper(self):
        gui = Obj(EnumWindows=lambda cb, data: [cb(h, data) for h in (52, 53, 54)],
                  GetClassName=lambda _: 'Qt51514QWindowIcon', GetWindowText=lambda h: '微信' if h == 52 else '',
                  GetWindowRect=lambda h: (0, 0, 262, 296) if h == 52 else (0, 0, 900, 650),
                  IsWindowVisible=lambda h: h != 52, IsIconic=lambda _: False, GetAncestor=lambda h, _: h)
        modules = {'win32gui': gui, 'win32process': Obj(GetWindowThreadProcessId=lambda h: (1, 73 if h == 54 else 72)),
                   'psutil': Obj(Process=lambda _: Obj(name=lambda: 'Weixin.exe')),
                   'wechatauto.accessibility': Obj(AccessibilityGate=Obj(_weixin_dll_module=lambda _: True))}
        env = dict(acct='selected', ACCOUNT={'verified': False}, WINDOW_HWND=0, uia_boot=boot,
                   _window_account_matches=lambda pid: pid == 72)
        with patch.dict(sys.modules, modules), patch.object(self.auto, 'ControlFromHandle', return_value=self.root) as read:
            self.assertEqual(load_function('_probe_wechat_windows', env)(passive=True)[2], [(53, 72)])
            read.assert_called_once_with(53)

    def test_native_session_query_can_reach_a_list_missing_from_the_walker(self):
        self.root = main_window()
        found = Obj(CurrentClassName='mmui::ChatSessionList', CurrentProcessId=72, CurrentAutomationId='')
        self.root.Element = Obj(FindFirst=Mock(return_value=found))
        client = Mock()
        props = Obj(ClassNameProperty=1, AutomationIdProperty=2)
        api = Obj(_AutomationClient=Obj(instance=lambda: Obj(IUIAutomation=client)), PropertyId=props)
        with patch.dict(sys.modules, {'uiautomation.uiautomation': api}):
            self.assertEqual(boot.tree_state(53, account_window=True), 'ok')
            self.root.Element.FindFirst.assert_called_once_with(4, client.CreateOrCondition.return_value)
            found.CurrentProcessId = 73
            self.assertNotEqual(boot.tree_state(53, account_window=True), 'ok')
            found.CurrentProcessId, found.CurrentClassName = 72, 'mmui::XTableView'
            self.assertNotEqual(boot.tree_state(53, account_window=True), 'ok')
            self.root = main_window(self.wrapper)
            self.root.Element = Obj(FindFirst=Mock(side_effect=OSError))
            self.assertEqual(boot.tree_state(53, account_window=True), 'ok')

    def test_visible_render_surface_retries_once_without_accepting_an_empty_shell(self):
        gui = Obj(IsWindowVisible=lambda _: True, IsIconic=lambda _: False)
        shell = main_window(Control('MMUIRenderSubWindowHW', '', '', 'PaneControl'))
        with patch.dict(sys.modules, win32gui=gui), patch.object(boot.time, 'sleep'), \
                patch.object(self.auto, 'ControlFromHandle', side_effect=[shell, self.root, shell, shell]) as root:
            self.assertEqual(boot.tree_state(53, account_window=True), 'ok')
            self.assertEqual(boot.tree_state(53, account_window=True), 'shell')
            self.assertEqual(root.call_count, 4)

    def test_42216_without_sidebar_requires_one_visible_chat_in_the_main_window(self):
        messages = Control('mmui::RecyclerListView', 'chat_message_list', '', 'ListControl')
        title = Control('mmui::XTextView', 'page.current_chat_name_label', '样例甲', 'TextControl')
        panel = Control('mmui::ChatInputView', '', '', 'GroupControl', self.edit, self.send)
        detail = Control('mmui::ChatDetailView', '', '', 'GroupControl',
                         layer(messages, 6), layer(panel, 5), layer(title, 12))
        self.root = main_window(layer(detail, 8))
        self.assertEqual(boot.tree_state(53, account_window=True), 'ok')
        for obj, attr, value in ((self.root, 'ClassName', 'mmui::SearchMsgUniqueChatWindow'),
                                 (messages, 'AutomationId', 'other_list'), (title, 'IsOffscreen', True),
                                 (self.edit, 'ProcessId', 73), (panel, 'ClassName', 'QWidget'),
                                 (messages, 'parent', Control('mmui::ChatDetailView'))):
            with self.subTest(attr=attr), patch.object(obj, attr, value):
                self.assertNotEqual(boot.tree_state(53, account_window=True), 'ok')

    def test_diagnostic_explains_hidden_empty_tree_without_activating_wechat(self):
        from test_uia_passive_check import PassiveDiagnostics
        tool = PassiveDiagnostics()
        self.addCleanup(tool.doCleanups)
        tool.setUp()
        tool.tree.return_value = 'shell'
        gui = sys.modules['win32gui']
        for visible, iconic, hint in ((False, False, '托盘'), (True, True, '最小化'), (True, False, '点开一个会话')):
            gui.IsWindowVisible = lambda _: visible
            gui.IsIconic = lambda _: iconic
            gui.GetWindowPlacement = lambda _: (0, 0, (), (), (0, 0, 800, 600))
            self.assertNotEqual(tool.run_tool('--wechat-pid', '120'), 0)
            self.assertIn(hint, tool.output)

    def test_composer_title_never_discards_part_of_a_recipient_name(self):
        for name in ('样例甲 (2)', '样例甲（3）', '样例甲按回车测试'):
            self.edit.Name = name + '长按鼠标 语音输入'
            info = bg_sender.read_ui(53)
            self.assertEqual(info['chat'], name)
            self.assertFalse(bg_sender._target_composer(info, ['样例甲']))
            self.assertTrue(bg_sender.open_chat(Obj(hwnd=53), [name]))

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

    def test_localized_send_requires_an_exact_unique_label_in_the_input_panel(self):
        other = Control('mmui::XOutlineButton', '', '發送', 'ButtonControl')
        panel = Control('mmui::ChatInputView', '', '', 'GroupControl', self.edit, self.send)
        self.root = main_window(other, panel)
        for name in ('Send', '發送', '发送'):
            self.send.Name = name
            self.assertIs(bg_sender.read_ui(53)['send_button'], self.send)
        self.send.Name = 'Send file'
        self.assertIsNone(bg_sender.read_ui(53)['send_xy'])
        self.send.Name = 'Send'
        self.root = main_window(Control('mmui::ChatInputView', '', '', 'GroupControl',
                                         self.edit, other, self.send))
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
        self.assertEqual(boot.tree_state(53, account_window=True), 'ok')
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
        self.assertEqual(boot.tree_state(53, account_window=True), 'shell')
        self.assertEqual(boot.tree_state(52, account_window=True), 'unreachable')
        self.root.ClassName = 'mmui::LoginWindow'
        self.assertEqual(boot.tree_state(53, account_window=True), 'login')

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


class ForegroundWatchTests(unittest.TestCase):
    def test_only_input_in_wechat_latches_takeover(self):
        watch = bg_sender._ForegroundWatch(100)
        watch.started_input = 123
        for hwnd, tick, takeover in [(100, 123, False), (200, 124, False), (100, 124, False),
                                     (100, 125, True), (200, 125, True)]:
            with patch.object(bg_sender, '_foreground_hwnd', return_value=hwnd), \
                    patch.object(bg_sender, '_last_input_tick', return_value=tick):
                self.assertEqual(watch.user_takeover, takeover)


class SearchThreadTests(unittest.TestCase):
    def install(self, search):
        class Driver:
            current_pid = 10
            def __init__(self, timeout=15, search_timeout=2, hwnd=123):
                self.hwnd = hwnd
                self._bound_pid = self.current_pid
                self._win = Obj(NativeWindowHandle=hwnd, ClassName='mmui::MainWindow',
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
        package = Obj(uia_driver=Obj(WeChatUIA=Driver,
            _title_is_main=lambda _: True, _find_by=lambda *a, **k: None))
        modules = {'wechatauto': package, 'uiautomation': Obj(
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


class ComposerTests(BackgroundWindowFixture):
    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(bg_sender, '_running_wechat_version', return_value=(4, 2, 2, 13)))
        self.focus = self.enterContext(patch.object(bg_sender.WeChatSender, 'begin_input', create=True))
        self.read = bg_sender.read_ui

    def send(self, body='正文', **options):
        return bg_sender.send(body, chat='测试群', hwnd=4242, **options)

    def background_editor(self, write=None, value=None):
        self.state.update(actual='utf16', foreground=9876, send_button=Obj(IsEnabled=True))
        self.runtime_id = (1, 42)
        setter = Mock(side_effect=write or (lambda body: self.state.update(text=body)))
        def pattern():
            return Obj(Value=self.state['text'] if value is None else value, SetValue=setter)
        edit = Obj(Name='测试群', GetRuntimeId=lambda: self.runtime_id, GetLegacyIAccessiblePattern=pattern)
        root = Obj(NativeWindowHandle=4242, ProcessId=12)
        self.enterContext(patch.object(bg_sender, 'read_ui', lambda h: dict(self.read(h), ctrl=root, edit=edit)))
        return setter

    def test_disabled_button_rolls_back_only_our_exact_text_and_next_send_still_works(self):
        write = self.background_editor()
        self.state['send_button'].IsEnabled = False
        self.assertEqual(self.send('这次取消🐋'), (False, 'draft_cleared'))
        self.assertEqual((self.state['text'], self.state['clicks']), ('', 0))
        self.state['send_button'].IsEnabled = True
        self.assertEqual(self.send('下一条'), (True, 'sent'))
        self.assertEqual([c.args[0] for c in write.call_args_list], ['这次取消🐋', '', '下一条'])
        self.assertEqual(self.state['sent'], ['下一条'])

    def test_cancellation_clears_only_untouched_original_in_same_window(self):
        for change in ('account', 'control', 'chat', 'whitespace', 'edit', 'takeover', 'policy', 'cancel'):
            with self.subTest(change=change):
                self.state.update(chat='测试群', text='')
                original = {'whitespace': '正文 ', 'edit': '被修改'}.get(change, '正文')
                def write(body):
                    self.state['text'] = original if body else ''
                    if change == 'control':
                        self.runtime_id = (1, 43)
                    elif change == 'chat':
                        self.state['chat'] = '其他群'
                    elif change == 'takeover':
                        self.state.update(foreground=4242, input_tick=self.state['input_tick'] + 1)
                self.background_editor(write)
                ok, reason = self.send(background_guard=lambda: not self.state['text'],
                    draft_guard=None if change == 'policy' else lambda: change != 'account')
                self.assertFalse(ok)
                self.assertEqual((self.state['clicks'], self.state['clears']), (0, 0))
                self.assertEqual(self.state['text'], '' if change == 'cancel' else original)
                self.assertEqual(reason == 'draft_cleared', change == 'cancel')

    def test_post_click_only_original_body_can_wait_for_delayed_clear(self):
        for observed, reason in [('正文\r\n🐋', 'sent'), ('别的草稿', 'sent_unverified')]:
            with self.subTest(observed=observed):
                self.state.update(text='', clicks=0, sent=[])
                self.background_editor()
                original = bg_sender.read_ui
                first = True

                def read(hwnd):
                    nonlocal first
                    result = original(hwnd)
                    if self.state['clicks'] and first:
                        first = False
                        result['value'] = observed
                    return result

                with patch.object(bg_sender, 'read_ui', side_effect=read):
                    self.assertEqual(self.send('正文\n🐋'), (True, reason))
                self.assertEqual((self.state['sent'], self.state['clicks']), (['正文\n🐋'], 1))

    def test_empty_composer_on_reused_window_or_after_deadline_is_not_a_receipt(self):
        from send_attempt import last_result
        for change in ('control', 'pid', 'account', 'timeout', 'error'):
            with self.subTest(change=change):
                self.state.update(text='', clicks=0, sent=[])
                self.background_editor()
                original = bg_sender.read_ui

                def read(hwnd):
                    if self.state['clicks']:
                        if change == 'control':
                            self.runtime_id = (1, 43)
                        if change == 'error':
                            raise RuntimeError('UIA unavailable')
                    result = original(hwnd)
                    if self.state['clicks'] and change == 'pid':
                        result['ctrl'].ProcessId += 1
                    return result

                with patch.object(bg_sender, 'read_ui', side_effect=read), \
                        patch('send_attempt.SendOperation.expired', side_effect=lambda:
                              bool(self.state['clicks']) and change == 'timeout'):
                    result = self.send(draft_guard=lambda: not self.state['clicks'] or change != 'account')
                self.assertEqual(result, (True, 'sent_unverified'))
                self.assertEqual(last_result().status, 'uncertain')
                self.assertEqual(self.state['clicks'], 1)
                self.assertEqual(self.state['sent'], ['正文'])

    def test_lost_click_clears_exact_residue_without_retry_or_claiming_delivery(self):
        self.background_editor()
        self.state['click_lost'] = True
        self.assertEqual(self.send('正文🐋'), (True, 'sent_unverified'))
        self.assertEqual((self.state['text'], self.state['clicks'], self.state['sent']), ('', 1, []))

    def test_failed_clear_is_never_reported_clean(self):
        setter = self.background_editor(lambda body: self.state.update(text=body) if body else None)
        self.state['send_button'].IsEnabled = False
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual((self.state['text'], self.state['clicks'], setter.call_count), ('正文', 0, 2))

    def test_strict_background_never_wakes_hidden_wechat(self):
        self.state['foreground'] = 9876
        bg_sender.user32.IsWindowVisible.return_value = False
        with patch('bg_media.restore_tray') as restore:
            self.assertEqual(self.send(allow_tray=False),
                             (False, 'tree_not_ready'))
        restore.assert_not_called()
        self.focus.assert_not_called()

    def test_background_unicode_multiline_and_plain_text_use_one_write_per_message(self):
        write = self.background_editor()
        bg_sender._DETECTED_MODES[4242] = 'gbk'
        bodies = ['普通中文', '首行🐋\n次行𠮷', '长消息' * 90 + '👩‍💻']
        with patch.object(bg_sender, '_uia_write') as foreground:
            for body in bodies:
                self.assertEqual(self.send(body), (True, 'sent'))
            foreground.assert_not_called()
        self.assertEqual([c.args[0] for c in write.call_args_list], bodies)
        self.assertEqual(self.state['sent'], bodies)
        self.assertEqual(self.state['clicks'], len(bodies))
        self.assertEqual(self.focus.call_count, len(bodies))
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(bg_sender._DETECTED_MODES[4242], 'gbk')

    def test_42216_background_writes_once_and_preserves_unicode(self):
        write = self.background_editor()
        body = '首行🐋\n次行𠮷'
        with patch.object(bg_sender, '_running_wechat_version', return_value=(4, 2, 2, 16)):
            self.assertEqual(self.send(body), (True, 'sent'))
        write.assert_called_once_with(body)
        self.assertEqual(self.state['sent'], [body])
        self.assertEqual(self.state['modes'], [])

    def test_background_write_never_retries_or_clears_on_uncertain_result(self):
        def partial(body):
            self.state['text'] = '部分草稿'
            raise OSError()
        write = self.background_editor(partial)
        self.assertEqual(self.send('内容🐋'), (False, 'input_dirty'))
        write.assert_called_once()
        self.assertEqual((self.state['text'], self.state['clicks'], self.state['clears']), ('部分草稿', 0, 0))

    def test_guard_or_nonempty_reader_blocks_write(self):
        for prior, reason in [('已有草稿', 'input_not_empty'), ('', 'gate_changed')]:
            write = self.background_editor(value=prior)
            self.assertEqual(self.send(background_guard=lambda: bool(prior)), (False, reason))
            write.assert_not_called()
        self.focus.assert_not_called()
        self.assertEqual(self.state['clicks'], 0)

    def test_missing_legacy_pattern_never_sends_a_partial_message(self):
        self.state.update(actual='utf16', foreground=9876)
        with patch.object(bg_sender, '_uia_write') as write:
            for allow_legacy in (True, False):
                for text in ('前缀' * 30 + '🐋', '扩展字𠮷', '首行\n次行'):
                    self.assertEqual(self.send(text, allow_legacy_invoke=allow_legacy),
                                     (False, 'foreground_required'))
            write.assert_not_called()
        self.assertEqual((self.state['modes'], self.state['text'], self.state['clicks']), ([], '', 0))

    def test_42213_plain_chinese_still_uses_background_window(self):
        self.state.update(actual='utf16', foreground=9876)
        with patch.object(bg_sender, '_uia_write') as write:
            self.assertEqual(self.send('鲸鲸测试'), (True, 'sent'))
            write.assert_not_called()
        self.assertEqual(self.state['modes'], ['utf16'])

    def test_42213_foreground_writes_full_unicode_once_without_changing_char_mode(self):
        self.state.update(actual='utf16', uia_ok=True, send_button=Obj(IsEnabled=True))
        body = '第一行🐋\n第二行𠮷'
        bg_sender._DETECTED_MODES[4242] = 'gbk'
        with patch.object(bg_sender, '_uia_write', wraps=bg_sender._uia_write) as write, \
                patch.object(bg_sender, 'open_chat') as navigate:
            self.assertEqual(self.send(body, foreground_guard=lambda: True),
                             (True, 'sent'))
            navigate.assert_not_called()
            write.assert_called_once()
        self.assertEqual(bg_sender._DETECTED_MODES[4242], 'gbk')
        self.assertEqual(self.state['sent'], [body])
        self.assertEqual(self.state['modes'], [])

    def test_42213_failed_value_pattern_never_degrades_to_lossy_wm_char(self):
        self.state.update(actual='utf16', uia_ok=False)
        self.assertFalse(self.send('中文🐋')[0])
        self.assertEqual((self.state['modes'], self.state['text'], self.state['clicks']), ([], '', 0))

    def test_42213_guard_cannot_authorize_a_stale_composer_snapshot(self):
        self.state.update(send_button=Obj(IsEnabled=True))
        for when in ('before_input', 'before_click'):
            with self.subTest(when=when):
                self.state.update(actual='utf16', uia_ok=True, text='', foreground=4242, clicks=0)
                def guard():
                    if when == 'before_input' or self.state['text']:
                        self.state['text'] = '用户接管'
                    return True
                self.assertFalse(self.send('原文🐋', foreground_guard=guard)[0])
                self.assertEqual(self.state['text'], '用户接管')
                self.assertEqual(self.state['clicks'], 0)

    def test_42213_user_switch_or_policy_change_after_value_preserves_draft(self):
        for change in ('foreground', 'policy', 'body'):
            with self.subTest(change=change):
                self.state.update(actual='utf16', uia_ok=True, text='', foreground=4242)
                def write(_, text):
                    self.state['text'] = text if change != 'body' else '其他草稿'
                    if change == 'foreground':
                        self.state['foreground'] = 9876
                    return True
                with patch.object(bg_sender, '_uia_write', side_effect=write):
                    result = self.send('原文🐋',
                                            foreground_guard=lambda: change != 'policy' or not self.state['text'])
                self.assertEqual(result, (False, 'input_dirty'))
                self.assertEqual(self.state['text'], '其他草稿' if change == 'body' else '原文🐋')
                self.assertEqual((self.state['modes'], self.state['clears'], self.state['clicks']), ([], 0, 0))


class UiaFallbackTests(SafeFixture):
    def prepare(self):
        runtime, g, uia, methods = self.runtime(background=True)
        uia._win = Obj(NativeWindowHandle=123)
        uia.hwnd = 123
        uia._find_main = Mock(return_value=uia._win)
        self.bg._running_wechat_version = Mock(return_value=(4, 2, 2, 13))
        return runtime, g, uia, methods

    def test_clean_background_send_after_old_residue_checks_account_and_policy(self):
        runtime, _, uia, methods = self.prepare()
        self.bg._running_wechat_version.return_value = (4, 2, 2, 16)
        runtime.BG_STATS['residueHwnd'] = 123

        def deliver(text, **kwargs):
            guard = kwargs['background_guard']
            self.assertTrue(guard())
            runtime._bg_hwnd.return_value = 456
            self.assertFalse(guard())
            runtime._bg_hwnd.return_value = 123
            runtime.send_policy_allows.return_value = False
            self.assertFalse(guard())
            return True, 'sent'
        self.bg.send.side_effect = deliver
        self.assertTrue(methods['send_text'](runtime, '文字🐋', 'fixture-room', 'fixture-peer'))
        self.bg.send.assert_called_once()
        self.assertNotIn('residueHwnd', runtime.BG_STATS)
        runtime.force_send_foreground.assert_not_called()
        uia.send_text.assert_not_called()

    def test_42213_auto_uses_guarded_foreground_value_instead_of_enter(self):
        runtime, _, uia, methods = self.prepare()

        def deliver(text, **kwargs):
            self.assertEqual(text, '文字🐋')
            if 'foreground_guard' not in kwargs:
                return False, 'foreground_required'
            self.assertEqual(kwargs['hwnd'], 123)
            self.assertTrue(kwargs['foreground_guard']())
            runtime.send_policy_allows.return_value = False
            self.assertFalse(kwargs['foreground_guard']())
            return True, 'sent'
        self.bg.send.side_effect = deliver
        self.assertTrue(methods['send_text'](runtime, '文字🐋', 'fixture-room', 'fixture-peer'))
        self.assertEqual(self.bg.send.call_count, 2)
        self.assertEqual(runtime.force_send_foreground.call_count, 1)
        uia.send_text.assert_not_called()
        runtime.recover_uia.assert_not_called()

    def test_42213_foreground_account_changed_after_click_never_replays(self):
        from send_attempt import last_result
        runtime, g, uia, methods = self.prepare()
        g.BACKGROUND_SEND = False
        runtime.db = Obj(account='account-a', wxid='id-a')
        runtime.ACCOUNT.update(verified=True, hwnd=123, pid=456)
        runtime.verified_wechat_pid = Mock(return_value=456)
        uia._bound_pid = 456

        def deliver(text, **kwargs):
            self.assertTrue(kwargs['foreground_guard']())
            runtime.db.account = 'account-b'
            return True, 'sent'

        self.bg.send.side_effect = deliver
        self.assertTrue(methods['send_text'](runtime, '文字🐋', 'fixture-room', 'fixture-peer'))
        self.assertEqual(last_result().status, 'uncertain')
        self.bg.send.assert_called_once()
        uia.send_text.assert_not_called()
        runtime.recover_uia.assert_not_called()

    def test_42216_guarded_value_failure_after_preparation_never_sends_enter(self):
        runtime, _, uia, methods = self.prepare()
        self.bg._running_wechat_version.return_value = (4, 2, 2, 16)
        self.bg.send.side_effect = [(False, 'foreground_required'), (False, 'input_dirty')]
        self.assertFalse(methods['send_text'](runtime, '文字🐋', 'fixture-room', 'fixture-peer'))
        uia.send_text.assert_not_called()
        self.assertEqual(self.bg.send.call_count, 2)
        runtime.recover_uia.assert_not_called()

    def test_strict_mode_or_rolled_back_input_blocks_foreground_retry(self):
        for fallback, reason in [(False, 'foreground_required'), (True, 'draft_cleared')]:
            with self.subTest(reason=reason):
                runtime, g, uia, methods = self.prepare()
                g.BG_SEND['fallback'] = fallback
                self.bg.send.reset_mock()
                self.bg.send.return_value = (False, reason)
                self.assertFalse(methods['send_text'](runtime, '文字🐋', 'fixture-room', 'fixture-peer'))
                self.bg.send.assert_called_once()
                self.assertEqual(self.bg.send.call_args.kwargs['allow_tray'], fallback)
                runtime.force_send_foreground.assert_not_called()
                uia.send_text.assert_not_called()


class BackgroundStickerTests(unittest.TestCase):
    def setUp(self):
        from test_sticker_transport import BridgeContractTest
        fixture = BridgeContractTest()
        self.addCleanup(fixture.doCleanups)
        fixture.setUp()
        self.env = env = fixture.send_environment()
        env.update(BACKGROUND_SEND=True, BG_SEND={'enabled': True, 'fallback': False},
                   verified_wechat_pid=lambda: 42)
        env['ACCOUNT']['pid'] = 42
        env['WindowsDesktop']().in_foreground = False
        self.sender = Obj(hwnd=100, pid=42)
        self.media = Mock()
        self.media.bg._running_wechat_version.return_value = (4, 2, 2, 13)
        self.media.session.return_value = nullcontext(self.sender)
        self.enterContext(patch.dict(sys.modules, bg_media=self.media))

    def send(self):
        res = self.env['send_sticker']('test.png', 'Peer', 'peer', 'g1', 'one-shot')
        self.env['force_foreground'].assert_not_called()
        return res

    def test_strict_blocks_stickers_before_navigation_or_clipboard(self):
        for patch_version in (13, 16):
            self.media.bg._running_wechat_version.return_value = (4, 2, 2, patch_version)
            self.env['BG_SEND']['fallback'] = False
            outcome = self.send()
            self.assertEqual(outcome['status'], 'failed')
            self.assertIn(f'4.2.2.{patch_version}', outcome['error'])
            self.assertIn('后台仅发送文字', outcome['error'])
            self.assertIn('仅前台', outcome['error'])
            self.assertEqual(outcome['delivery'], {
                'phase': 'prepare', 'reason': 'precheck_failed',
                'attachmentStarted': False, 'submitAttempted': False,
                'draftMayRemain': False,
            })
            self.assertFalse(outcome.get('draft_may_remain'))
        self.media.session.assert_not_called()
        self.media.navigate.assert_not_called()
        self.env['guarded_sticker_send'].assert_not_called()

    def test_strict_mode_does_not_activate_an_unknown_version(self):
        self.media.bg._running_wechat_version.return_value = ()
        self.assertEqual(self.send()['status'], 'failed')
        self.media.session.assert_not_called()
        self.env['guarded_sticker_send'].assert_not_called()

    def test_text_only_mode_does_not_open_voice_or_cover_recording(self):
        self.media.bg._running_wechat_version.return_value = (4, 2, 2, 16)
        engine = Obj(BACKGROUND_SEND=True, BG_SEND={'enabled': True, 'fallback': False},
                     CURRENT_CONFIG={}, DATA_DIR='fixture-data', voice_reply=Mock(), log=Mock())
        cover = Mock()
        cover.configured_root.side_effect = ValueError('missing cover directory')
        cover.plugin_wave.side_effect = ValueError('missing plugin audio')
        with patch.dict(sys.modules, engine=engine, cover_audio=cover):
            spec = importlib.util.spec_from_file_location('uia_voice_fixture', ROOT / 'bridge' / 'voice_mixin.py')
            fixture = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(fixture)
        bot = fixture.VoiceMixin()
        bot.ACCOUNT = {'hwnd': 100}
        bot.group_is_alive = bot.account_send_allowed = bot.send_policy_allows = lambda *args: True
        for method, args in ((bot.send_voice_reply, ('text', 'Peer', 'peer')),
                             (bot.send_cover_reply, ('cover', 'file', 'digest', 1, 'Peer', 'peer')),
                             (bot.send_audio_reply, ('a' * 32, 'digest', 1, 'Peer', 'peer'))):
            with self.subTest(method=method.__name__):
                outcome = {}
                self.assertFalse(method(*args, outcome=outcome))
                self.assertEqual(outcome['Status'], 'failed')
                self.assertIn('后台仅发送文字', outcome['Error'])
                self.assertIn('4.2.2.16', outcome['Error'])
        cover.configured_root.assert_not_called()
        cover.plugin_wave.assert_not_called()
        engine.voice_reply.deliver.assert_not_called()
        cover.deliver.assert_not_called()
        self.media.session.assert_not_called()

        engine.BG_SEND['fallback'] = True
        for number in (13, 16):
            self.media.bg._running_wechat_version.return_value = (4, 2, 2, number)
            self.assertFalse(fixture._text_only(100, {}))
            self.assertEqual(bot._recorded_wave_hwnd('Peer', 'peer', None, {}), 100)
            for foreground in (100, 200):
                self.media.bg.user32.GetForegroundWindow.return_value = foreground
                for strict in (True, False):
                    self.assertIsNone(fixture._background_target(100, ['Peer'], strict=strict))
        self.media.session.assert_not_called()

    def test_background_does_not_click_a_search_popup_that_can_activate_wechat(self):
        sender = Obj(hwnd=100)
        info = {'chat': '旧会话', 'rows': [('旧会话', Obj())], 'nodes': [Obj()], 'value': ''}
        with patch.object(bg_sender, 'read_ui', return_value=info), \
                patch.object(bg_sender, '_running_wechat_version') as version, \
                patch.object(bg_sender, '_search_chat', return_value=False) as search:
            for number in (13, 16):
                version.return_value = (4, 2, 2, number)
                self.assertFalse(bg_sender.open_chat(sender, ['目标']))
        search.assert_not_called()


if __name__ == '__main__':
    unittest.main()
