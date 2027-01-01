"""桥接启动接线的回归测试（不导入 engine：它有启动副作用）。

现场问题：`main()` 里定义了一个无参的同名 `start_reminder_watch`（用闭包里的
bot_url/token/send_text 构造 ReminderRunner），但调用处仍按模块顶部从
`reminder_watch` 导入的那个签名传了 http/base/token/... 六个关键字参数。

拆分后：
- 启动器是 `loop_mixin.LoopMixin.start_reminder_watch(self)`；
- `app.py` 用 `self.start_reminder_watch()` 无参调用并写回 `G.REMINDER_RUNNER`。

保留签名和实例回收检查，并通过真实组合类与注入依赖验证实际发送接线。
"""
import ast
import pathlib
import unittest
import importlib.util
import sys
from types import ModuleType, SimpleNamespace
from unittest.mock import Mock, patch

ROOT = pathlib.Path(__file__).resolve().parents[1]
APP = ROOT / 'bridge' / 'app.py'
LOOP = ROOT / 'bridge' / 'loop_mixin.py'


def find(node, name):
    for child in ast.walk(node):
        if isinstance(child, ast.FunctionDef) and child.name == name:
            return child
    return None


class ActualRuntimeReminderTests(unittest.TestCase):
    """Import the real composition class with inert dependencies, never engine.

    The app's exact reminder assembly statement is executed against its real
    inherited starter. Network, UI, thread creation and the other mixins are
    replaced at the module boundary, rather than rewriting self/G in source.
    """

    def setUp(self):
        self.http = SimpleNamespace(get=Mock(), post=Mock())
        self.http.get.return_value = self.response({'ok': True, 'items': [], 'nextDueAt': 0})
        self.http.post.return_value = self.response({'ok': True})
        self.engine = ModuleType('engine')
        self.engine.LOCAL_HTTP = self.http
        self.engine.log = Mock()
        self.engine.threading = SimpleNamespace(Thread=Mock())
        self.engine.REMINDER_RUNNER = None
        modules = {'engine': self.engine}
        for module_name, class_name in (
            ('account_mixin', 'AccountMixin'), ('window_mixin', 'WindowMixin'),
            ('sender_mixin', 'SenderMixin'), ('sticker_mixin', 'StickerMixin'),
            ('voice_mixin', 'VoiceMixin'), ('receiver_mixin', 'ReceiverMixin'),
        ):
            module = ModuleType(module_name)
            setattr(module, class_name, type(class_name, (), {}))
            modules[module_name] = module
        parent = ModuleType('parent_watch')
        parent.start_watchdog = Mock()
        modules['parent_watch'] = parent
        self.addCleanup(patch.stopall)
        patch.dict(sys.modules, modules).start()
        patch.object(sys, 'path', [str(ROOT / 'bridge')] + sys.path).start()
        self.reminders = self.load('reminder_watch', ROOT / 'bridge/reminder_watch.py')
        self.engine.start_reminder_watch = self.reminders.start_reminder_watch
        self.thread = patch.object(self.reminders.threading, 'Thread').start()
        self.load('loop_mixin', LOOP)
        self.app = self.load('app', APP)
        self.runtime = self.app.BridgeRuntime()
        self.runtime.bot_url = 'http://127.0.0.1:9191/webhook/wechat'
        self.runtime.token = 'fixture-token'
        self.runtime.display_name = Mock(return_value='fixture-chat')
        self.runtime.send_text = Mock(return_value=True)
        self.runtime.send_at = Mock(return_value=True)
        self.runtime.send_voice_reply = Mock(return_value=True)
        self.runtime.send_cover_reply = Mock(return_value=True)
        self.runtime.send_audio_reply = Mock(return_value=True)

    def load(self, name, path):
        spec = importlib.util.spec_from_file_location(name, path)
        module = importlib.util.module_from_spec(spec)
        patch.dict(sys.modules, {name: module}).start()
        spec.loader.exec_module(module)
        return module

    @staticmethod
    def response(body, status=200):
        result = SimpleNamespace(status_code=status, json=Mock(return_value=body))
        result.raise_for_status = Mock(side_effect=RuntimeError('fixture HTTP failure') if status >= 400 else None)
        return result

    @staticmethod
    def item(**overrides):
        return dict({'id': 'fixture-id', 'wxid': 'fixture-room', 'name': 'fixture-chat',
                     'text': 'fixture reminder', 'chatType': 'group', 'atName': 'fixture-member'}, **overrides)

    def assemble(self, *items):
        self.http.get.return_value = self.response({'ok': True, 'items': list(items), 'nextDueAt': 0})
        start = find(ast.parse(APP.read_text(encoding='utf-8')), 'start')
        node = next(n for n in start.body if isinstance(n, ast.Assign)
                    and isinstance(n.value, ast.Call) and isinstance(n.value.func, ast.Attribute)
                    and n.value.func.attr == 'start_reminder_watch')
        exec(compile(ast.Module(body=[node], type_ignores=[]), str(APP), 'exec'),
             {'self': self.runtime, 'G': self.engine})
        runner = self.engine.REMINDER_RUNNER
        self.assertIsInstance(runner, self.reminders.ReminderRunner)
        return runner


    def test_real_app_assembly_preserves_group_mention_and_identity(self):
        runner = self.assemble(self.item())
        self.assertEqual(runner.step()[0], 1)
        self.runtime.send_at.assert_called_once_with('fixture-member', 'fixture reminder', 'fixture-chat', 'fixture-room')
        self.runtime.send_text.assert_not_called()
        call = self.http.get.call_args
        self.assertEqual(call.args[0], 'http://127.0.0.1:9191/api/reminders/due')
        self.assertEqual(call.kwargs['headers'], {'x-whale-bridge': '1', 'x-bot-token': 'fixture-token'})

    def test_blank_target_is_rejected_before_any_send(self):
        runner = self.assemble(self.item(wxid='   '))
        self.assertEqual(runner.step()[0], 0)
        self.runtime.send_text.assert_not_called()
        self.runtime.send_at.assert_not_called()
        self.assertFalse(self.http.post.call_args.kwargs['json']['ok'])


    def test_due_http_failure_is_not_empty_work(self):
        runner = self.assemble()
        self.http.get.return_value = self.response({'ok': True}, 500)
        with self.assertRaises(RuntimeError):
            runner.fetch()
        self.runtime.send_text.assert_not_called()

    def test_due_business_failure_is_not_empty_work(self):
        runner = self.assemble()
        self.http.get.return_value = self.response({'ok': False})
        with self.assertRaises(RuntimeError):
            runner.fetch()

    def test_bad_due_json_is_an_error(self):
        runner = self.assemble()
        self.http.get.return_value.json.side_effect = ValueError('fixture JSON failure')
        with self.assertRaises((ValueError, RuntimeError)):
            runner.fetch()

    def test_ack_http_failure_is_visible_without_resending_or_losing_batch(self):
        runner = self.assemble(self.item(chatType='private'), self.item(id='fixture-second', chatType='private'))
        self.http.post.return_value = self.response({'ok': True}, 500)
        self.engine.log.reset_mock()
        self.assertEqual(runner.step()[0], 2)
        self.assertEqual(self.runtime.send_text.call_count, 2)
        self.assertEqual(self.http.post.call_count, 2)
        self.assertTrue(any('回执' in str(call.args) for call in self.engine.log.call_args_list))

    def test_plugin_text_permission_and_revocation_still_block_send(self):
        runner = self.assemble(self.item(kind='plugin', chatType='private'))
        self.http.post.side_effect = lambda url, **kw: self.response({'ok': not url.endswith('/permission')})
        self.assertEqual(runner.step()[0], 0)
        self.runtime.send_text.assert_not_called()
        self.runtime.send_at.assert_not_called()
        self.runtime.send_voice_reply.assert_not_called()

    def test_plugin_voice_keeps_permission_recheck_during_preparation(self):
        runner = self.assemble(self.item(kind='plugin', delivery='voice'))
        self.assertEqual(runner.step()[0], 1)
        self.runtime.send_voice_reply.assert_called_once()
        self.runtime.send_text.assert_not_called()
        cancelled = self.runtime.send_voice_reply.call_args.kwargs['cancelled']
        self.http.post.return_value = self.response({'ok': False})
        self.assertTrue(cancelled())

    def test_plugin_audio_rechecks_permission_and_never_uses_tts_or_cover_order(self):
        runner = self.assemble(self.item(
            kind='plugin', delivery='audio', pluginCall='message.sendAudio@1',
            audioId='b' * 32, audioSha256='a' * 64, audioSize=16044,
            audioPath='not-trusted', audioRoot='not-trusted'))
        self.assertEqual(runner.step()[0], 1)
        self.runtime.send_audio_reply.assert_called_once()
        self.assertEqual(self.runtime.send_audio_reply.call_args.args,
                         ('b' * 32, 'a' * 64, 16044, 'fixture-chat', 'fixture-room'))
        self.runtime.send_at.assert_not_called()
        self.runtime.send_voice_reply.assert_not_called()
        self.runtime.send_cover_reply.assert_not_called()
        cancelled = self.runtime.send_audio_reply.call_args.kwargs['cancelled']
        self.http.post.return_value = self.response({'ok': False})
        self.assertTrue(cancelled())

    def test_mismatched_audio_delivery_is_never_sent_as_text_or_voice(self):
        for delivery, call in [('text', 'message.sendAudio@1'), ('voice', 'message.sendAudio@1'),
                               ('audio', 'message.send@1')]:
            with self.subTest(delivery=delivery, call=call):
                runner = self.assemble(self.item(kind='plugin', delivery=delivery, pluginCall=call))
                self.assertEqual(runner.step()[0], 0)
                self.runtime.send_audio_reply.assert_not_called()
                self.runtime.send_text.assert_not_called()
                self.runtime.send_at.assert_not_called()
                self.runtime.send_voice_reply.assert_not_called()

    def test_plugin_cover_uses_original_audio_callback_and_permission_recheck(self):
        runner = self.assemble(self.item(
            kind='plugin', delivery='cover', coverId='order-a',
            coverArtifact='work/order-a/cover.wav', coverSha256='a' * 64, coverSize=1234,
        ))
        self.assertEqual(runner.step()[0], 1)
        self.runtime.send_cover_reply.assert_called_once()
        self.runtime.send_voice_reply.assert_not_called()
        self.runtime.send_text.assert_not_called()
        args = self.runtime.send_cover_reply.call_args.args
        self.assertEqual(args, ('order-a', 'work/order-a/cover.wav',
                                'a' * 64, 1234, 'fixture-chat', 'fixture-room'))
        cancelled = self.runtime.send_cover_reply.call_args.kwargs['cancelled']
        self.http.post.return_value = self.response({'ok': False})
        self.assertTrue(cancelled())


if __name__ == '__main__':
    unittest.main()
