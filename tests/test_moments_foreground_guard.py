import ast
import sys
from contextlib import nullcontext
from unittest.mock import Mock, patch
from pathlib import Path
from types import SimpleNamespace
import unittest

ROOT = Path(__file__).resolve().parents[1]


def method(file, name):
    tree = ast.parse((ROOT / 'bridge' / file).read_text(encoding='utf-8-sig'))
    node = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == name)
    env = {'G': SimpleNamespace(uia_boot=object())}
    exec(compile(ast.fix_missing_locations(ast.Module(body=[node], type_ignores=[])), file, 'exec'), env)
    return env[name]


class MomentsForegroundGuardTest(unittest.TestCase):
    def test_model_wait_has_bounded_bridge_read_deadline(self):
        tree = ast.parse((ROOT / 'bridge/receiver_mixin.py').read_text(encoding='utf-8-sig'))
        # 同源回执也解析 bot_url，模型等待策略只约束提交给 webhook 的 POST。
        calls = [n for n in ast.walk(tree) if isinstance(n, ast.Call)
                 and isinstance(n.func, ast.Attribute) and n.func.attr == 'post'
                 and n.args and isinstance(n.args[0], ast.Attribute) and n.args[0].attr == 'bot_url']
        self.assertEqual(len(calls), 1)
        timeout = next(k.value for k in calls[0].keywords if k.arg == 'timeout')
        # 读超时是兜底而不是单轮预算：内核单轮最大 600 秒，桥接给 20 秒余量。
        self.assertEqual(ast.literal_eval(timeout), (10, 620))

    def test_account_probe_keeps_verified_identity_without_uia(self):
        pick = method('account_mixin.py', 'pick_account_window')
        for verified in (True, False):
            state = {'verified': verified, 'hwnd': 123}
            bot = SimpleNamespace(ACCOUNT=state, foreground_is_moments=lambda: True)
            self.assertEqual(pick(bot, force=True), verified)
            self.assertEqual(state, {'verified': verified, 'hwnd': 123})

    def test_reply_driver_initializes_only_in_foreground_and_stays_on_same_account(self):
        interact = method('app.py', 'moments_interact')
        gui = SimpleNamespace(main_hwnd=42, pid=7)
        runtime = SimpleNamespace(send_lock=nullcontext(), gui_lock=nullcontext(), gui=None, db=object(),
                                  ACCOUNT={'verified': True, 'hwnd': 42, 'pid': 7},
                                  new_window_driver=Mock(return_value=gui), bind_gui_window=Mock(),
                                  foreground_is_fullscreen=lambda: False, account_send_allowed=lambda _: True)
        config = SimpleNamespace(BACKGROUND_SEND=True, log=Mock(), log_warn=Mock())
        interact.__globals__.update(self=runtime, G=config)
        compat, foreground, background = Mock(), Mock(), Mock()
        compat.install.return_value = compat.bind_permission.return_value = True
        query = {'_permission_allowed': lambda: True}
        with patch.dict(sys.modules, moment_compat=compat, moments=SimpleNamespace(reply_to_comment=foreground),
                        wechatauto=Mock(), moments_actions=Mock(), moments_background=background,
                        **{'wechatauto.moment': SimpleNamespace(Moment=lambda wx: wx)}):
            self.assertIs(interact('comments_reply', query), background.run_interaction.return_value)
            runtime.new_window_driver.assert_not_called()
            config.BACKGROUND_SEND = False
            self.assertEqual(interact('comments_reply', {'_permission_allowed': lambda: False}), 'permission_denied')
            config.log.assert_called_with('朋友圈互动未执行 reason=permission_denied')
            runtime.foreground_is_fullscreen = lambda: True
            self.assertEqual(interact('comments_reply', query), 'fullscreen_blocked')
            config.log.assert_called_with('朋友圈互动未执行 reason=fullscreen_blocked')
            runtime.foreground_is_fullscreen = lambda: False
            runtime.new_window_driver.assert_not_called()
            self.assertIs(interact('comments_reply', query), foreground.return_value)
            runtime.new_window_driver.assert_called_once()
            allowed = compat.bind_permission.call_args.args[2]
            self.assertTrue(allowed())
            runtime.ACCOUNT['hwnd'] = 45
            self.assertFalse(allowed())
            self.assertEqual(interact('comments_reply', query), 'window_unavailable')
            foreground.assert_called_once()

    def test_warmup_does_not_touch_tree_during_moments(self):
        warmup = method('loop_mixin.py', 'ensure_uia_ready')
        bot = SimpleNamespace(foreground_is_moments=lambda: True)
        self.assertEqual(warmup(bot, force=True)['reason'], 'moments_foreground')


if __name__ == '__main__':
    unittest.main()
