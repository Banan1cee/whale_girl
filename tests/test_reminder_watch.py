"""提醒调度器（桥接侧）的回归测试：不联网、不碰微信，依赖全注入。"""
import importlib.util
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock, patch
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT / 'bridge') not in sys.path:
    sys.path.insert(0, str(ROOT / 'bridge'))
spec = importlib.util.spec_from_file_location('reminder_watch', ROOT / 'bridge/reminder_watch.py')
rw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rw)


class FakeBridge:
    def __init__(self, payloads, send_ok=True, send_raises=False):
        self.payloads = list(payloads)
        self.sent = []
        self.acked = []
        self.send_ok = send_ok
        self.send_raises = send_raises
        self.fetches = 0

    def fetch(self):
        self.fetches += 1
        return self.payloads.pop(0) if self.payloads else {'ok': True, 'items': [], 'nextDueAt': 0}

    def send(self, item, text):
        if self.send_raises:
            raise RuntimeError('wechat busy')
        self.sent.append((item.get('id'), text))
        return self.send_ok

    def ack(self, item, ok, err):
        self.acked.append((item.get('id'), bool(ok), err))

    def runner(self, **kw):
        return rw.ReminderRunner(fetch=self.fetch, send=self.send, ack=self.ack, log=lambda *a: None, **kw)


def items(*ids):
    return [{'id': i, 'wxid': 'wxid_x', 'name': '阿螈', 'text': '开会', 'dueAt': 1} for i in ids]


class WiringTests(unittest.TestCase):

    def test_real_adapter_fetches_with_token_sends_target_and_acks(self):
        http = SimpleNamespace(get=Mock(), post=Mock())
        http.get.return_value.json.return_value = {'ok': True, 'items': items('a')}
        http.post.return_value.json.return_value = {'ok': True}
        http.get.return_value.status_code = http.post.return_value.status_code = 200
        send_text, send_at = Mock(return_value=True), Mock(return_value=True)
        with patch.object(rw.threading, 'Thread') as thread:
            runner = rw.start_reminder_watch(http=http, base='http://127.0.0.1:5050',
                                            token='test-token', send_text=send_text,
                                            send_at=send_at, log=Mock())
            thread.return_value.start.assert_called_once()
            self.assertEqual(runner.step()[0], 1)
        send_text.assert_called_once_with('开会', '阿螈', 'wxid_x')
        self.assertEqual(http.get.call_args.args,
                         ('http://127.0.0.1:5050/api/reminders/due',))
        self.assertEqual(http.get.call_args.kwargs['headers']['x-bot-token'], 'test-token')
        self.assertEqual(http.post.call_args.kwargs['json'],
                         {'id': 'a', 'ok': True, 'error': ''})

    def test_failed_http_does_not_send_or_ack_as_success(self):
        http, send = SimpleNamespace(get=Mock(), post=Mock()), Mock()
        http.get.return_value.status_code = 403
        http.get.return_value.raise_for_status.side_effect = RuntimeError('403')
        with patch.object(rw.threading, 'Thread'):
            runner = rw.start_reminder_watch(http=http, base='http://localhost', token='bad',
                                            send_text=send, send_at=send, log=Mock())
        with self.assertRaisesRegex(RuntimeError, '403'):
            runner.step()
        send.assert_not_called()


class AckBookkeepingTests(unittest.TestCase):
    def unknown(self):
        from send_attempt import SendResult
        return SendResult('uncertain', 'fixture opaque uncertainty', True)

    def test_unknown_is_not_counted_sent_or_failed_and_is_fenced(self):
        send = Mock(return_value=self.unknown())
        receipts, logs = [], []
        def ack(item, ok, err, *, uncertain=False):
            receipts.append((item['id'], ok, err, uncertain))
        runner = rw.ReminderRunner(fetch=lambda: {'items': items('a', 'a')}, send=send,
                                   ack=ack, log=lambda *args: logs.append(str(args)))
        self.assertEqual(runner.step()[0], 0)
        self.assertEqual(runner.step()[0], 0)
        send.assert_called_once()
        self.assertEqual((runner.sent, runner.failed, runner.uncertain), (0, 0, 1))
        self.assertEqual(len(receipts), 1)
        self.assertEqual(receipts[0][1], False)
        self.assertTrue(receipts[0][3])
        self.assertNotIn('服务端会在 5 分钟后重试', '\n'.join(logs))

    def test_legacy_three_argument_callback_is_called_once_for_unknown(self):
        calls = []
        def ack(item, ok, err):
            calls.append((item['id'], ok, err))
        runner = rw.ReminderRunner(fetch=lambda: {'items': items('a')},
                                   send=Mock(return_value=self.unknown()), ack=ack)
        for _ in range(3): runner.step()
        self.assertEqual(len(calls), 1)
        self.assertFalse(calls[0][1])
        self.assertIn('不确定', calls[0][2])
        self.assertEqual(runner.sent, 0)

    def test_callback_internal_typeerror_does_not_probe_or_invoke_twice(self):
        calls = []
        def ack(item, ok, err, *, uncertain=False):
            calls.append((item['id'], uncertain))
            raise TypeError('fixture callback body already ran')
        send = Mock(return_value=self.unknown())
        runner = rw.ReminderRunner(fetch=lambda: {'items': items('a')}, send=send, ack=ack)
        for _ in range(5): runner.step()
        self.assertEqual(calls, [('a', True)])
        send.assert_called_once()

    def test_failed_ack_retries_only_bookkeeping_at_most_three_times(self):
        for outcome in (True, self.unknown()):
            with self.subTest(legacy_bool=isinstance(outcome, bool)):
                send, ack = Mock(return_value=outcome), Mock(side_effect=RuntimeError('fixture 503'))
                runner = rw.ReminderRunner(fetch=lambda: {'items': items('a')}, send=send, ack=ack)
                for _ in range(8): runner.step()
                send.assert_called_once()
                self.assertEqual(ack.call_count, 3)
                self.assertIn('a', runner._pending_acks)
                self.assertEqual(runner.sent, 1 if outcome is True else 0)

    def test_ack_recovery_keeps_same_id_and_never_resends_payload(self):
        send, receipts = Mock(return_value=True), []
        def ack(item, ok, err):
            receipts.append((item['id'], ok, err))
            if len(receipts) < 3:
                raise RuntimeError('fixture response lost')
            return {'ok': True}
        runner = rw.ReminderRunner(fetch=lambda: {'items': items('a')}, send=send, ack=ack)
        for _ in range(6): runner.step()
        send.assert_called_once()
        self.assertEqual(receipts, [('a', True, '')] * 3)
        self.assertNotIn('a', runner._pending_acks)


    def test_negative_ack_response_is_not_assumed_persisted(self):
        send, ack = Mock(return_value=True), Mock(return_value={'ok': False})
        runner = rw.ReminderRunner(fetch=lambda: {'items': items('a')}, send=send, ack=ack)
        for _ in range(4): runner.step()
        send.assert_called_once()
        self.assertEqual(ack.call_count, 3)
        self.assertIn('a', runner._pending_acks)

    def test_legacy_group_bool_injection_preserves_target_and_ack(self):
        class Response:
            status_code = 200
            def __init__(self, body): self.body = body
            def json(self): return self.body
        item = {'id': 'group-legacy', 'wxid': 'fixture-group', 'name': 'FixtureGroup',
                'chatType': 'group', 'atName': 'FixtureMember', 'text': 'fixture text'}
        http = SimpleNamespace(get=Mock(return_value=Response({'ok': True, 'items': [item]})),
                               post=Mock(return_value=Response({'ok': True})))
        text, at = Mock(return_value=True), Mock(return_value=True)
        with patch.object(rw.threading, 'Thread'):
            runner = rw.start_reminder_watch(http=http, base='http://fixture.invalid', token='fixture-token',
                                             send_text=text, send_at=at, log=Mock())
        self.assertEqual(runner.step()[0], 1)
        at.assert_called_once_with('FixtureMember', 'fixture text', 'FixtureGroup', 'fixture-group')
        text.assert_not_called()
        self.assertEqual(http.post.call_args.kwargs['json'], {'id': 'group-legacy', 'ok': True, 'error': ''})


if __name__ == '__main__':
    unittest.main()
