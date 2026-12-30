import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('voice_reply', ROOT / 'bridge' / 'voice_reply.py')
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)

class PolicyTests(unittest.TestCase):
    def test_off_does_not_create_job_or_start_worker(self):
        with tempfile.TemporaryDirectory() as root:
            with patch.object(v.subprocess, 'Popen') as start:
                self.assertFalse(v.deliver(root, '发语音', 1, lambda: '群', lambda *a: None))
                start.assert_not_called()
            self.assertFalse((Path(root) / 'data' / 'voice-send-jobs').exists())
    def test_off_and_chat_scope_override_explicit_request(self):
        for c in ({'Enabled': False}, {'Enabled': 'true'}, {'Enabled': True, 'Groups': False}):
            self.assertFalse(v.choose(c, '发条语音', True, lambda: 0))
        self.assertFalse(v.choose({'Enabled': True, 'Private': False}, '发条语音', False, lambda: 0))
    def test_delivery_never_repeats_uncertain_voice(self):
        for status, handled in [('sent_unconfirmed', True), ('uncertain', True), ('failed', False)]:
            with self.subTest(status=status), tempfile.TemporaryDirectory() as root:
                data = Path(root) / 'data'; data.mkdir()
                (data / 'voice-send.json').write_text('{"Enabled":true}')
                calls = []
                class Process:
                    pid = 1
                    done = False
                    def __init__(self, args, **kwargs):
                        calls.append(args)
                        self.path = args[-1]
                        Path(self.path + '.ready').write_text('ready')
                    def poll(self): return 0 if self.done else None
                    def wait(self, **kwargs):
                        self.done = True
                        Path(self.path + '.result').write_text(json.dumps({'Status': status}))
                        return 0
                with patch.object(v.subprocess, 'Popen', Process):
                    self.assertEqual(v.deliver(root, '模型原始回复', 1, lambda: '测试群', lambda *a: None, allow_foreground=lambda pid: None), handled)
                flags = ['-u', '-s'] if sys.platform == 'win32' and sys.flags.isolated else ['-u']
                self.assertEqual(calls[0][:-1], [sys.executable, *flags,
                                                str(Path(root) / 'bridge' / 'voice_worker.py'), root])
                self.assertEqual(Path(calls[0][-1]).parent, data / 'voice-send-jobs')
                self.assertEqual(list((data / 'voice-send-jobs').iterdir()), [])

    def test_cancelled_test_never_starts_worker(self):
        with tempfile.TemporaryDirectory() as root:
            data = Path(root) / 'data'; data.mkdir(); (data / 'voice-send.json').write_text('{"Enabled":true}')
            outcome = {}
            with patch.object(v.subprocess, 'Popen') as start:
                self.assertFalse(v.deliver(root, '测试', 1, lambda: '文件传输助手', lambda *a: None,
                                           cancelled=lambda: True, outcome=outcome))
                start.assert_not_called()
            self.assertEqual(outcome['Status'], 'failed')


class LatencyTests(unittest.TestCase):


    def test_other_chat_can_send_while_synthesizing_and_recording_is_exclusive(self):
        with tempfile.TemporaryDirectory() as root:
            data=Path(root)/'data';data.mkdir();(data/'voice-send.json').write_text('{"Enabled":true}')
            lock=threading.Lock();started=threading.Event();ready=threading.Event();errors=[]
            class Process:
                pid=1;done=False
                def __init__(self,args,**kwargs):self.path=args[-1];started.set()
                def poll(self):
                    if ready.is_set():Path(self.path+'.ready').touch()
                    return 0 if self.done else None
                def wait(self,**kwargs):
                    self.done=True
                    Path(self.path+'.result').write_text('{"Status":"sent_unconfirmed"}')
            def prepare():
                if lock.acquire(blocking=False):
                    lock.release();raise AssertionError('recording must own send lock')
                return '测试群'
            def run():
                try:self.assertTrue(v.deliver(root,'测试',1,prepare,lambda *a:None,send_lock=lock,allow_foreground=lambda pid:None))
                except BaseException as exc:errors.append(exc)
            with patch.object(v.subprocess,'Popen',Process):
                thread=threading.Thread(target=run);thread.start()
                try:
                    self.assertTrue(started.wait(2))
                    self.assertTrue(lock.acquire(timeout=1),'synthesis blocked unrelated text')
                    lock.release()
                finally:ready.set();thread.join(3)
            self.assertFalse(thread.is_alive());self.assertEqual(errors,[])
            self.assertTrue(lock.acquire(blocking=False));lock.release()

    def test_timeout_cancels_without_granting_recording_and_trips_cooldown(self):
        with tempfile.TemporaryDirectory() as root:
            data=Path(root)/'data';data.mkdir();(data/'voice-send.json').write_text('{"Enabled":true}')
            clock=[0.0];paths=[]
            class Process:
                pid=1;done=False
                def __init__(self,args,**kwargs):self.path=args[-1];paths.append(self.path)
                def poll(self):return 0 if self.done else None
                def wait(self,**kwargs):
                    self.done=True
                    self_cancel=Path(self.path+'.cancel').exists()
                    if not self_cancel:raise AssertionError('missing cancel')
                    if Path(self.path+'.go').exists():raise AssertionError('unexpected recording')
            def tick(_):clock[0]+=10
            with patch.object(v.subprocess,'Popen',Process),patch.object(v.time,'monotonic',lambda:clock[0]),patch.object(v.time,'sleep',tick):
                for _ in range(2):
                    outcome={}
                    self.assertFalse(v.deliver(root,'测试',1,lambda:self.fail('must not prepare'),lambda *a:None,outcome=outcome))
                    self.assertIn('85s',outcome['Error'])
                self.assertFalse(v.deliver(root,'测试',1,lambda:None,lambda *a:None))
                self.assertEqual(len(paths),2)
                clock[0]+=301
                self.assertFalse(v.deliver(root,'测试',1,lambda:None,lambda *a:None))
                self.assertEqual(len(paths),3)
            self.assertEqual(list((data/'voice-send-jobs').iterdir()),[])


if __name__ == '__main__': unittest.main()
