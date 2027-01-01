"""使用合成 Win32 / UIA，检查诊断工具始终只读且只看指定窗口。"""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]


def load_tool(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts' / 'tools' / (name + '.py'))
    tool = importlib.util.module_from_spec(spec)
    with patch.object(sys, 'path', list(sys.path)):
        spec.loader.exec_module(tool)
    return tool


class PassiveDiagnostics(unittest.TestCase):
    def setUp(self):
        self.diag = load_tool('uia-diag')
        self.check = load_tool('uia-check')
        self.windows = {12: 120, 34: 340}
        gui = SimpleNamespace(
            EnumWindows=lambda cb, data: [cb(h, data) for h in self.windows],
            GetWindowText=lambda h: 'WeChat',
            GetClassName=lambda h: 'Qt51514QWindowIcon',
            GetWindowRect=lambda h: (0, 0, 800, 600),
            IsWindowVisible=lambda h: True, IsIconic=lambda h: False)
        process = SimpleNamespace(GetWindowThreadProcessId=lambda h: (1, self.windows[h]))
        self.ps = SimpleNamespace(Process=Mock(return_value=SimpleNamespace(name=lambda: 'Weixin.exe')))
        self.tree = Mock(return_value='ok')
        self.tokens = Mock(return_value={'permission_mismatch': False, 'bridge_integrity': 'medium',
                                         'wechat_integrity': 'medium'})
        self.gate = Mock()
        self.com_client = SimpleNamespace(gen_dir='protected-runtime')
        self.gate._process_modules.return_value = [(1, 2, 'Weixin.dll', 'demo/4.2/Weixin.dll')]
        self.gate._qaccessible_candidate_rvas.return_value = [1]
        self.start = patch.dict(sys.modules, {
            'win32gui': gui, 'win32process': process, 'psutil': self.ps,
            'comtypes': SimpleNamespace(client=self.com_client),
            'comtypes.client': self.com_client,
            'uiautomation': SimpleNamespace(ControlFromHandle=lambda h: None),
            'wechatauto.accessibility': SimpleNamespace(
                AccessibilityGate=self.gate, QACCESSIBLE_ACTIVE_RVA_BY_VERSION={}),
        })
        self.start.start()
        self.addCleanup(self.start.stop)
        for name, fn in (('tree_state', self.tree), ('bridge_integrity', self.tokens),
                         ('find_ffmpeg', Mock(return_value=None))):
            bind = patch.object(self.diag, name, fn, create=True)
            bind.start()
            self.addCleanup(bind.stop)

    def run_tool(self, *args, tool=None):
        out = io.StringIO()
        with patch.object(sys, 'argv', ['uia', *args]), contextlib.redirect_stdout(out):
            code = (tool or self.diag).main()
        self.output = out.getvalue()
        self.gate._hot_activate_accessibility.assert_not_called()
        return code

    def test_unbound_multiple_clients_never_choose_an_arbitrary_window(self):
        self.assertNotEqual(self.run_tool(), 0)
        self.tree.assert_not_called()
        self.tokens.assert_not_called()

    def test_only_bound_client_even_in_reverse_order_and_probe_is_read_only(self):
        for order in ([12, 34], [34, 12]):
            self.windows = {key: key * 10 for key in order}
            self.tree.reset_mock()
            self.assertEqual(self.run_tool('--wechat-pid', '120', '--probe'), 0)
            self.assertEqual([call.args[0] for call in self.tree.call_args_list], [12])
            self.assertTrue(self.tree.call_args.kwargs['account_window'])
            self.assertEqual(self.tree.call_args.kwargs['expected_pid'], 120)
            self.assertTrue(self.tree.call_args.kwargs['strict'])
            self.assertIsNone(self.com_client.gen_dir)
            self.assertNotIn(str(ROOT), self.output)

    def test_missing_pid_including_stale_or_untrusted_process_never_checks_other_account(self):
        self.assertNotEqual(self.run_tool('--wechat-pid', '999'), 0)
        self.ps.Process.return_value.name = lambda: 'demo.exe'
        self.assertNotEqual(self.run_tool('--wechat-pid', '340'), 0)
        self.tree.assert_not_called()

    def test_same_process_ambiguous_and_changed_hwnd(self):
        self.windows = {12: 120, 34: 120}
        self.assertNotEqual(self.run_tool('--wechat-pid', '120'), 0)
        self.tree.assert_not_called()
        self.windows.pop(34)

        def replace_window(*args, **kwargs):
            self.windows[12] = 340
            return 'ok'

        self.tree.side_effect = replace_window
        self.assertNotEqual(self.run_tool('--wechat-pid', '120'), 0)
        self.tree.assert_called_once()

    def test_only_a_verified_session_tree_can_pass(self):
        self.windows = {12: 120}
        for state in ('shell', 'unreachable', 'login', None, RuntimeError('private test data')):
            with self.subTest(state=state):
                self.tree.side_effect = [state]
                self.assertNotEqual(self.run_tool(), 0)
                self.assertNotIn('private test data', self.output)
        self.tree.side_effect = None
        self.assertEqual(self.run_tool(), 0)
        self.tokens.return_value['permission_mismatch'] = True
        self.tree.reset_mock()
        self.assertNotEqual(self.run_tool(), 0)
        self.tree.assert_not_called()
        self.assertIn('权限', self.output)

    def test_low_token_and_unreadable_client_token_explain_the_limitation(self):
        self.tokens.return_value.update(bridge_integrity='low', wechat_integrity='unknown')
        self.tree.return_value = 'shell'
        self.assertNotEqual(self.run_tool('--wechat-pid', '120'), 0)
        self.assertIn('低完整性', self.output)
        self.assertNotIn('微信是管理员', self.output)

    def test_two_panels_have_an_actionable_read_only_explanation(self):
        self.tree.return_value = 'window_only'
        self.assertNotEqual(self.run_tool('--wechat-pid', '120'), 0)
        self.assertIn('两个面板', self.output)
        self.assertIn('点开一个会话', self.output)
        self.assertNotIn('可读', self.output)

    def test_launcher_child_is_bounded_isolated_and_forwards_pid(self):
        with patch.object(os.path, 'isfile', return_value=True), \
                patch.object(subprocess, 'call', return_value=0), \
                patch.object(subprocess, 'run', side_effect=subprocess.TimeoutExpired('diag', 12)) as run:
            self.assertNotEqual(self.run_tool('--wechat-pid', '120', tool=self.check), 0)
        self.assertIn('超时', self.output)
        run.assert_called_once()
        args = run.call_args.args[0]
        self.assertIn('-s', args[:args.index(self.check.DIAG)])
        self.assertNotIn('--probe', args)
        self.assertEqual(args[-2:], ['--wechat-pid', '120'])
        self.assertEqual(run.call_args.kwargs['env']['PYTHONNOUSERSITE'], '1')
        self.assertLessEqual(run.call_args.kwargs['timeout'], 15)


if __name__ == '__main__':
    unittest.main()
