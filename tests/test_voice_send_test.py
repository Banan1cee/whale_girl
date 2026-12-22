import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'bridge'))
import voice_send_test as v
import voice_host as host


class TestQueue(unittest.TestCase):
    def request(self, root, *, enabled=True, age=0, extra=None):
        data = Path(root) / 'data'
        directory = data / 'voice-send-tests'
        directory.mkdir(parents=True, exist_ok=True)
        (data / 'voice-send.json').write_text(json.dumps({'Enabled': enabled}), encoding='utf-8')
        value = {'CreatedAt': time.time() * 1000 - age}
        value.update(extra or {})
        path = directory / ('a' * 32)
        path.with_suffix('.json').write_text(json.dumps(value), encoding='utf-8')
        return path

    def test_disabled_and_stale_requests_never_send(self):
        for enabled, age in [(False, 0), (True, 31000), (True, -60000)]:
            with self.subTest(enabled=enabled, age=age), tempfile.TemporaryDirectory() as root:
                path = self.request(root, enabled=enabled, age=age)
                send = Mock()
                v.process_pending(root, send)
                send.assert_not_called()
                self.assertEqual(json.loads(path.with_suffix('.result').read_text(encoding='utf-8'))['Status'], 'failed')

    def test_exact_text_target_and_no_replay(self):
        with tempfile.TemporaryDirectory() as root:
            path = self.request(root, extra={'Text': '不要发送这个', 'Target': '另一个人'})
            def send(text, who, username, *, cancelled, outcome, test_id):
                self.assertEqual(test_id, path.name)
                self.assertEqual((text, who, username), ('哈喽哈喽，可以听见我说话么', '文件传输助手', 'filehelper'))
                self.assertFalse(cancelled())
                outcome.update(Status='sent_unconfirmed', Error='')
            sender = Mock(side_effect=send)
            v.process_pending(root, sender)
            v.process_pending(root, sender)
            self.assertEqual(sender.call_count, 1)
            self.assertEqual(json.loads(path.with_suffix('.result').read_text(encoding='utf-8'))['Status'], 'sent_unconfirmed')

    def test_cancel_and_invalid_requests_never_send(self):
        with tempfile.TemporaryDirectory() as root:
            path = self.request(root)
            path.with_suffix('.cancel').write_text('cancel')
            sender = Mock()
            v.process_pending(root, sender)
            sender.assert_not_called()
            path = self.request(root, extra={'CreatedAt': 'invalid'})
            v.process_pending(root, sender)
            sender.assert_not_called()

    def test_switch_off_while_waiting_for_send_lock_is_observable(self):
        with tempfile.TemporaryDirectory() as root:
            path = self.request(root)
            def send(*args, cancelled, outcome, test_id):
                (Path(root) / 'data' / 'voice-send.json').write_text('{"Enabled":false}')
                self.assertTrue(cancelled())
            v.process_pending(root, send)
            self.assertEqual(json.loads(path.with_suffix('.result').read_text(encoding='utf-8'))['Status'], 'failed')

    def test_bridge_restart_ends_claimed_test_without_replay(self):
        with tempfile.TemporaryDirectory() as root:
            data = Path(root, 'data')
            data.mkdir()
            (data / 'voice-send.json').write_text('{"Enabled":true}')
            queue = data / 'voice-send-tests'
            now = [0.]
            def claim(_):
                now[0] += .5
                for request in queue.glob('*.json'):
                    request.rename(request.with_suffix('.claimed'))
                    request.with_suffix('.owner').write_text('2147483646')
            # 只模拟操作系统中的进程状态，避免依赖 CI 主机的 PID 分配和可选运行库。
            processes = Mock()
            processes.pid_exists.return_value = False
            with (patch.dict(sys.modules, {'psutil': processes}),
                  patch.object(host.time, 'monotonic', lambda: now[0]),
                  patch.object(host.time, 'sleep', claim)):
                with self.assertRaisesRegex(RuntimeError, '桥接已停止或重启'):
                    host._test(root)
            processes.pid_exists.assert_called_with(2147483646)
            self.assertLess(now[0], 3)
            self.assertFalse(list(queue.glob('*.json')))
            sender = Mock()
            v.process_pending(root, sender)
            sender.assert_not_called()

    def test_progress_cancel_and_late_worker_never_start_recording(self):
        with tempfile.TemporaryDirectory() as root:
            data = Path(root, 'data')
            data.mkdir()
            (data / 'voice-send.json').write_text('{"Enabled":true}')
            queue = data / 'voice-send-tests'
            jobs = data / 'voice-send-jobs'
            jobs.mkdir()
            stages = []
            def claim(_):
                for request in queue.glob('*.json'):
                    request.rename(request.with_suffix('.claimed'))
                    request.with_suffix('.owner').write_text(str(os.getpid()))
                    (jobs / request.name).touch()
            def progress(ticket, message):
                stages.append(message)
                if '合成' in message:
                    host.run(root, {'action':'cancel-test', 'testId':ticket})
            processes = Mock()
            processes.pid_exists.return_value = True
            with patch.dict(sys.modules, {'psutil': processes}), patch.object(host.time, 'sleep', claim):
                self.assertIn('取消', host._test(root, progress))
            processes.pid_exists.assert_called_with(os.getpid())
            self.assertIn('桥接', stages[0])
            self.assertTrue(list(queue.glob('*.cancel')))
            self.assertFalse(list(jobs.glob('*.go')))
            with self.assertRaises(ValueError):
                host.run(root, {'action':'cancel-test','testId':'../invalid'})

    def test_manual_synthesis_timeout_does_not_change_auto_or_create_go(self):
        with tempfile.TemporaryDirectory() as root:
            data = Path(root, 'data')
            data.mkdir()
            saved = '{"Enabled":true,"SynthTimeoutSec":85}'
            (data / 'voice-send.json').write_text(saved)
            now = [0.]
            outcome = {}
            calls = []
            class Process:
                done = False
                def __init__(self, args, **kwargs):
                    self.path = args[-1]
                    calls.append(json.loads(Path(self.path).read_text(encoding='utf-8')))
                def poll(self):
                    return 0 if self.done else None
                def wait(self, **kwargs):
                    self.done = True
                    calls.append((Path(self.path+'.cancel').exists(), Path(self.path+'.go').exists()))
            def tick(_):
                now[0] += 1
            reply = v.voice_reply
            with patch.object(reply.subprocess, 'Popen', Process), patch.object(reply.time, 'monotonic', lambda:now[0]), patch.object(reply.time, 'sleep', tick):
                self.assertFalse(reply.deliver(root,'fixture',1,lambda:self.fail('unexpected recording'),lambda *a:None,
                                               outcome=outcome,test_id='f'*32))
            self.assertEqual(calls[0]['SynthTimeoutSec'],30)
            self.assertEqual(calls[1],(True,False))
            self.assertLessEqual(now[0],31)
            self.assertIn('超时',outcome['Error'])
            self.assertEqual((data / 'voice-send.json').read_text(),saved)


if __name__ == '__main__':
    unittest.main()
