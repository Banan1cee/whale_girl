"""Windows 微信 UIA 离线回归。运行 python -B tests/test_uia.py，无需登录微信。"""
from contextlib import nullcontext
import ctypes
import importlib
import logging
from pathlib import Path
import sys
import threading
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


def heartbeat(rounds=8, cached=None, ready=None, ensure=None, hook=None,
              account_verified=True, moments=False, sending=False):
    """驱动真实 bridge_heartbeat。

    cached 模拟窗口驱动上的 UIA 缓存：心跳只读 `gui._uia`，不会调用
    `_get_uia()` 去热激活微信；传可调用对象可让缓存逐轮变化。
    """
    count = [0]
    runtime = Obj(gui_lock=nullcontext(), UIA_CACHE={'u': None},
        ACCOUNT={'verified': account_verified, 'hwnd': 123, 'why': 'fixture'},
        db=Obj(account='fixture-account', wxid='fixture-id'), _self_nick='fixture',
        token='fixture-token', bot_url='http://fixture/webhook',
        foreground_is_moments=Mock(return_value=moments),
        selected_window_ready=ready or Mock(return_value=True),
        wechat_window_alive=Mock(return_value=True), ensure_uia_ready=ensure or Mock(return_value={'ok': False}),
        listener_alive=Mock(return_value=True), ffmpeg_available=Mock(return_value=False),
        wechat_window_state=Mock(return_value='visible'),
        verified_wechat_pid=Mock(return_value=1234 if account_verified else None))

    class CachedGui:
        _get_uia = Mock(return_value=None)

        @property
        def _uia(self):
            return cached() if callable(cached) else cached

    runtime.gui = CachedGui()
    runtime.new_window_driver = Mock(return_value=runtime.gui)

    def sleep(_seconds):
        count[0] += 1
        if hook:
            hook(runtime, count[0])
        if count[0] >= rounds:
            raise StopLoop()
    g = Obj(time=Obj(sleep=sleep), SEND_STATE={'active': sending},
                        ACCOUNT_GUARD=True, LOCAL_HTTP=Obj(post=Mock(return_value=Obj(raise_for_status=lambda: None))),
                        log=Mock(), log_warn=Mock())
    try:
        load_function('bridge_heartbeat', {'self': runtime, 'G': g})()
    except StopLoop:
        pass
    return runtime, g


def paused_warnings(g):
    return [call for call in g.log_warn.call_args_list if '暂停后台' in str(call)]


class HeartbeatPauseTests(unittest.TestCase):
    def test_heartbeat_reports_process_for_permission_check(self):
        _, g = heartbeat(rounds=1)
        payload = g.LOCAL_HTTP.post.call_args.kwargs['json']
        self.assertEqual(payload['wechat_pid'], 1234)
        self.assertIn('bridge_elevated', payload)

    def test_heartbeat_continues_after_three_failed_probes_without_rebuilding(self):
        for scenario, probes in [('empty', 3), ('error', 3), ('account', 0), ('recovering', 1)]:
            with self.subTest(scenario=scenario):
                verified = scenario != 'account'
                ready = Mock(return_value=verified)
                if scenario == 'recovering':
                    ready.side_effect = [False, False] + [True] * 6
                ensure = Mock(return_value={'ok': False}, side_effect=ValueError() if scenario == 'error' else None)
                runtime, g = heartbeat(ensure=ensure, ready=ready, account_verified=verified)
                self.assertEqual((ready.call_count, ensure.call_count), (3, probes))
                runtime.new_window_driver.assert_not_called()
                runtime.new_window_driver.return_value._get_uia.assert_not_called()
                self.assertEqual(runtime.ACCOUNT['verified'], verified)
                self.assertEqual((g.LOCAL_HTTP.post.call_count, len(paused_warnings(g))), (8, 1))
                for call in g.LOCAL_HTTP.post.call_args_list:
                    self.assertTrue(call.kwargs['json']['account_guard'])
                    self.assertEqual(call.kwargs['headers']['x-bot-token'], 'fixture-token')
                    if not verified:
                        self.assertFalse(call.kwargs['json']['account_ok'])
        # 暂停状态不跨桥接重启。
        recovered, g = heartbeat(rounds=1, cached=object())
        recovered.selected_window_ready.assert_called_once()
        self.assertTrue(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])

    def test_cached_driver_recovery_resets_misses_without_rebuilding(self):
        uia = object()
        holder = {'value': None}

        def ensure_ready(**_kwargs):
            holder['value'] = uia
            return {'ok': True}

        ensure = Mock(side_effect=ensure_ready)
        runtime, g = heartbeat(cached=lambda: holder['value'], ensure=ensure)
        self.assertEqual(ensure.call_count, 1)
        runtime.new_window_driver.assert_not_called()
        self.assertIs(runtime.UIA_CACHE['u'], uia)
        self.assertEqual(runtime.selected_window_ready.call_count, 8)
        self.assertTrue(g.LOCAL_HTTP.post.call_args.kwargs['json']['uia'])
        self.assertEqual(paused_warnings(g), [])

    def test_success_between_failures_resets_the_counter(self):
        uia = object()
        values = iter([None, uia, None, uia, None, uia, None, uia])
        runtime, g = heartbeat(cached=lambda: next(values))
        self.assertEqual(runtime.selected_window_ready.call_count, 8)
        runtime.new_window_driver.assert_not_called()
        self.assertIs(runtime.UIA_CACHE['u'], uia)
        self.assertEqual(paused_warnings(g), [])

    def test_healthy_connection_and_busy_sends_are_unaffected(self):
        for moments, sending in [(False, False), (True, False), (False, True)]:
            with self.subTest(moments=moments, sending=sending):
                runtime, g = heartbeat(cached=object(), moments=moments, sending=sending)
                self.assertEqual(g.LOCAL_HTTP.post.call_count, 8)
                self.assertEqual(paused_warnings(g), [])
                runtime.new_window_driver.assert_not_called()
                runtime.gui._get_uia.assert_not_called()
                if moments or sending:
                    runtime.selected_window_ready.assert_not_called()

    def test_after_pause_explicit_send_recovered_cache_is_reported_without_probing(self):
        uia = object()
        def send_completed(runtime, round_number):
            if round_number == 4:
                runtime.UIA_CACHE['u'] = uia
        runtime, g = heartbeat(cached=None, hook=send_completed)
        self.assertEqual(runtime.selected_window_ready.call_count, 3)
        self.assertEqual(runtime.ensure_uia_ready.call_count, 3)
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
            'wechatauto.param': Obj(WxParam=Obj(ENABLE_HOT_ACTIVATE=False)),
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

    def test_main_title_with_unread_counter_still_requires_a_whole_match(self):
        for title in ('微信 (2)', '微信（99+）', 'WeChat(12)', 'Weixin'):
            self.assertTrue(boot.is_wechat_main_title(title))
        for title in ('登录微信', '微信 (2) 设置', '群聊 - 微信', '微信(1）'):
            self.assertFalse(boot.is_wechat_main_title(title))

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

    def test_42213_guarded_value_failure_after_preparation_never_sends_enter(self):
        runtime, _, uia, methods = self.prepare()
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

    def test_verified_background_route_works_without_foreground_driver(self):
        self.env['gui'] = None
        self.env['resolve_sticker_target'].return_value = ('peer', {'Approved'})
        self.assertEqual(self.send()['status'], 'confirmed')
        self.assertFalse(self.media.session.call_args.kwargs['allow_tray'])
        self.media.navigate.assert_called_once_with(self.sender, ['Approved'])
        opts = self.env['guarded_sticker_send'].call_args.kwargs
        self.assertIs(opts['sender'], self.sender)
        self.assertTrue(opts['account_valid']())
        self.env['ACCOUNT']['pid'] = 99
        self.assertFalse(opts['account_valid']())

    def test_no_fallback_on_wrong_version_or_navigation_failure(self):
        self.media.bg._running_wechat_version.return_value = ()
        self.assertEqual(self.send()['status'], 'failed')
        self.media.session.assert_not_called()
        self.media.bg._running_wechat_version.return_value = (4, 2, 2, 13)
        self.media.navigate.side_effect = ValueError()
        self.env['BG_SEND']['fallback'] = True
        self.assertEqual(self.send()['status'], 'failed')
        self.media.navigate.assert_called_once()
        self.env['guarded_sticker_send'].assert_not_called()


class PasteMenuTests(unittest.TestCase):
    def setUp(self):
        self.media = media = bg_media
        self.sender = Mock(hwnd=53, pid=72)
        self.menu = Control('mmui::XMenu')
        self.menu.NativeWindowHandle = 65
        self.paste = Control('mmui::XMenuView', '', '粘贴', 'MenuItemControl')
        self.paste.IsEnabled = True
        self.nodes = [self.paste]
        self.gui = gui = Mock()
        self.visible = False
        gui.EnumWindows.side_effect = lambda visit, _: visit(65, None) if self.visible else None
        gui.GetWindow.return_value = 53
        gui.GetWindowLong.return_value = 0
        gui.IsWindowVisible.side_effect = lambda _: self.visible
        gui.GetClassName.return_value = 'Qt51514QWindowToolSaveBits'
        self.sender.click_screen.side_effect = lambda *a, **k: setattr(self, 'visible', True)
        self.enterContext(patch.dict(sys.modules, win32gui=gui,
            win32process=Obj(GetWindowThreadProcessId=lambda _: (2, 72))))
        self.enterContext(patch.object(media.bg, '_uia', return_value=Obj(ControlFromHandle=lambda _: self.menu)))
        self.enterContext(patch.object(media.bg, '_descendants', return_value=self.nodes))
        self.enterContext(patch.object(media.time, 'sleep'))
        self.enterContext(patch.object(media, 'check_window'))
        self.menu_sender = self.enterContext(patch.object(media.bg, 'WeChatSender')).return_value
        self.menu_sender.click_screen.side_effect = lambda *a: setattr(self, 'visible', False)
        self.enterContext(patch.object(media.bg, 'read_ui', return_value=dict(ctrl=main_window(),
            edit=Control('mmui::ChatInputField', 'chat_input_field', 'Peer', 'EditControl'), value='\ufffc')))
        self.check = Mock()
        self.enterContext(patch('bg_clipboard.temporary_file', return_value=nullcontext(self.check)))
        self.verify = Mock(return_value={'edit': Control('mmui::ChatInputField', 'chat_input_field', 'Peer', 'EditControl')})
        self.touched = Mock()

    def paste_once(self):
        self.media.choose_image(self.sender, 'test.png', self.verify, on_paste=self.touched)

    def test_unique_owned_paste_rechecks_target_and_clipboard(self):
        self.paste_once()
        self.sender.click_screen.assert_called_once_with(110, 30, right=True)
        self.gui.SetWindowPos.assert_called_once_with(65, 1, 0, 0, 0, 0, 1 | 2 | 16 | 512)
        self.menu_sender.click_screen.assert_called_once_with(110, 30)
        self.assertEqual(self.verify.call_count, 2)
        self.assertGreaterEqual(self.check.call_count, 2)
        self.touched.assert_called_once()

    def test_ambiguous_menu_or_other_owner_never_pastes(self):
        for owner, count in [(90, 1), (53, 2)]:
            self.visible = False
            self.gui.GetWindow.return_value = owner
            self.nodes[:] = [self.paste] * count
            with self.assertRaises((TimeoutError, ValueError)):
                self.paste_once()
        self.touched.assert_not_called()
        self.menu_sender.click_screen.assert_not_called()

    def test_topmost_popup_or_new_copy_never_pastes(self):
        for topmost in (True, False):
            self.visible = False
            self.gui.GetWindowLong.return_value = 8 if topmost else 0
            self.check.side_effect = None if topmost else ValueError('new copy')
            with self.assertRaises(ValueError):
                self.paste_once()
        self.touched.assert_not_called()
        self.menu_sender.click_screen.assert_not_called()


class ImageClipboardTests(unittest.TestCase):
    def setUp(self):
        import bg_clipboard
        self.clip = bg_clipboard
        self.cb = cb = Mock()
        cb.error = OSError
        self.data = {13: b'old', 0xc001: b'format'}
        self.sequence = 1
        cb.GetClipboardSequenceNumber.side_effect = lambda: self.sequence
        cb.GetClipboardOwner.return_value = 77
        cb.EnumClipboardFormats.side_effect = lambda prev: next((f for f in sorted(self.data) if f > prev), 0)
        cb.GetClipboardDataHandle.side_effect = lambda f: (f, self.data[f])
        self.free = Mock()
        self.enterContext(patch.object(bg_clipboard, '_memory_api',
            return_value=(lambda src: len(src[1]), lambda src, fmt, flags: src[1], self.free)))
        cb.EmptyClipboard.side_effect = self.data.clear
        cb.GetClipboardFormatName.return_value = 'HTML Format'
        cb.RegisterClipboardFormat.return_value = 0xc002
        cb.SetClipboardData.side_effect = self.data.__setitem__
        self.path = r'C:\fixtures\鲸🐋.png'
        cb.GetClipboardData.side_effect = lambda f: (self.data[f][20:].decode('utf-16-le').rstrip('\0'),)
        self.enterContext(patch.dict(sys.modules, win32clipboard=cb, win32gui=Mock(CreateWindow=lambda *a: 77),
                                     win32api=Mock()))

    def test_path_round_trip_and_exact_restore_on_exception(self):
        original = self.data.copy()
        with self.assertRaisesRegex(ValueError, 'stopped'), self.clip.temporary_file(self.path) as check:
            check()
            self.assertEqual(self.cb.GetClipboardData(15), (self.path,))
            raise ValueError('stopped')
        self.assertEqual(self.data, original)
        self.free.assert_not_called()

    def test_concurrent_copy_is_preserved_and_blocks_submission(self):
        with self.assertRaises(ValueError), self.clip.temporary_file(self.path) as check:
            self.data.clear()
            self.data[13] = b'new'
            self.sequence += 1
            check()
        self.assertEqual(self.data, {13: b'new'})
        self.assertEqual(self.free.call_count, 2)

    def test_unsupported_clipboard_is_never_emptied(self):
        for fmt, name in [(0x80, ''), (0xc003, 'Ole Private Data')]:
            self.data[fmt] = b'unavailable'
            self.cb.GetClipboardFormatName.return_value = name
            with self.assertRaises(ValueError), self.clip.temporary_file(self.path):
                self.fail('unsupported clipboard cannot be replaced')
            del self.data[fmt]
        self.cb.EmptyClipboard.assert_not_called()

    def test_transient_clipboard_lock_or_single_format_failure_recovers(self):
        original = self.data.copy()
        with patch.object(self.clip.time, 'sleep'), self.clip.temporary_file(self.path):
            self.cb.OpenClipboard.side_effect = [OSError(), None]
            def restore(fmt, handle):
                if fmt == 13 and not self.data:
                    raise OSError()
                self.data[fmt] = handle
            self.cb.SetClipboardData.side_effect = restore
        self.assertEqual(self.data, original)
        self.free.assert_not_called()

    def test_failed_file_offer_restores_original_clipboard(self):
        original = self.data.copy()
        def offer(fmt, handle):
            if fmt == 15:
                raise OSError()
            self.data[fmt] = handle
        self.cb.SetClipboardData.side_effect = offer
        with self.assertRaises(OSError), self.clip.temporary_file(self.path):
            self.fail('a failed file offer cannot start pasting')
        self.assertEqual(self.data, original)


if __name__ == '__main__':
    unittest.main()
