import base64
import hashlib
import io
import os
from pathlib import Path
import sys
import tempfile
import time
import types
import unittest
import uuid
from unittest.mock import Mock, call, patch

try:
    from PIL import Image
except ImportError:  # 干净的 Python / 没装 Pillow：整组跳过，别让一堆无关用例跟着红
    raise unittest.SkipTest('表情包解码要 Pillow（随包 runtime 自带；源码环境 pip install pillow）')

try:  # AES 回源解密那条用例才需要它
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes  # noqa: F401
    HAS_CRYPTO = True
except ImportError:
    HAS_CRYPTO = False

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
sys.path.insert(0, str(ROOT / 'bridge'))
import emoji_vision
from image_cache import bind_target_probe, V2_MAGIC
from media_key_compat import install_key_scan_guard
from receiver_mixin import image_dir_note, image_key_note, run_media_with_timeout


from bridge_ast import load_function  # noqa: E402


def nested(name, env):
    return load_function(name, env)


class ReceivedMediaTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.image = self.root / 'image.png'
        Image.new('RGB', (40, 30), 'blue').save(self.image)

    def env(self, download):
        post = Mock(return_value=types.SimpleNamespace(json=lambda: {'ok': True, 'text': '蓝色图片'}))
        sleeps = []
        env = dict(os=os, time=types.SimpleNamespace(sleep=sleeps.append),
                   bot_url='http://localhost/webhook/wechat', log=Mock(), log_throttled=Mock(),
                   _get_media=lambda: types.SimpleNamespace(download_image=download),
                   LOCAL_HTTP=types.SimpleNamespace(post=post))
        return env, post, sleeps


    def test_damaged_cache_never_sends_invalid_bytes(self):
        self.image.write_bytes(b'\xff\xd8\xff\xe0truncated')
        env, post, _ = self.env(Mock(return_value=str(self.image)))
        env['image_ui_fallback'] = Mock()
        msg = {'username': 'peer', 'local_id': 4}
        self.assertEqual(nested('describe_image', env)(msg), '')
        post.assert_not_called()
        env['image_ui_fallback'].assert_not_called()
        self.assertIn('损坏', msg['_media_fail'])


    def test_explicit_window_capture_uses_screenshot_after_cache_miss(self):
        buf = io.BytesIO()
        Image.new('RGB', (40, 30), 'red').save(buf, format='JPEG')
        shot = buf.getvalue()
        events = Mock()
        events.download.return_value = None
        events.capture.return_value = shot
        env, post, sleeps = self.env(events.download)
        env['IMAGE_FETCH_MODE'] = 'window'
        env['image_ui_fallback'] = events.capture
        msg = {'username': 'peer', 'local_id': 4}
        self.assertEqual(nested('describe_image', env)(msg), '蓝色图片')
        self.assertEqual([event[0] for event in events.mock_calls], ['download'] * 5 + ['capture'])
        events.capture.assert_called_once_with(msg)
        post.assert_called_once()
        payload = base64.b64decode(post.call_args.kwargs['json']['image'])
        with Image.open(io.BytesIO(payload)) as decoded:
            red, green, blue = decoded.getpixel((20, 15))
            self.assertEqual(decoded.size, (40, 30))
            self.assertGreater(red, 240)
            self.assertLess(max(green, blue), 15)
        self.assertEqual(sleeps, [0.5, 1, 2])


    def test_image_fallback_failure_is_explained_and_not_sent(self):
        env, post, _sleeps = self.env(Mock(return_value=None))
        env['IMAGE_FETCH_MODE'] = 'window'
        env['image_ui_fallback'] = Mock(return_value=b'')
        msg = {'username': 'peer', 'local_id': 4}
        self.assertEqual(nested('describe_image', env)(msg), '')
        self.assertEqual(msg.get('_media_fail'), '本地缓存未取到图，微信窗口截图也未取到图')
        post.assert_not_called()


    def test_unverified_account_cannot_start_image_ui_fallback(self):
        import threading

        env = {
            'ACCOUNT': {'verified': False, 'hwnd': 100, 'pid': 42},
            'display_name': Mock(return_value='测试会话'),
            '_get_media': Mock(return_value=types.SimpleNamespace(save_dir=str(self.root))),
            'send_lock': threading.Lock(),
            'gui_lock': threading.Lock(),
            'log': Mock(),
        }
        with patch('image_ui_fallback.read_image_via_ui', return_value=b'wrong-account') as capture:
            self.assertEqual(nested('image_ui_fallback', env)({'username': 'peer', 'local_id': 4}), b'')
        capture.assert_not_called()

    def test_verified_background_window_is_declined_with_specific_reason(self):
        win = types.SimpleNamespace(IsWindow=lambda hwnd: True, GetForegroundWindow=lambda: 999)
        process = types.SimpleNamespace(GetWindowThreadProcessId=lambda hwnd: (1, 42))
        env = {'ACCOUNT': {'verified': True, 'hwnd': 100, 'pid': 42},
               'db': types.SimpleNamespace(account='fixture'),
               'configured_account_dir': lambda: 'fixture', 'log': Mock()}
        msg = {'username': 'peer', 'local_id': 4}
        with patch.dict(sys.modules, {'win32gui': win, 'win32process': process}), \
                patch('image_ui_fallback.read_image_via_ui') as capture:
            self.assertEqual(nested('image_ui_fallback', env)(msg), b'')
        capture.assert_not_called()
        env['log'].assert_called_once_with('图片预览兜底跳过 reason=wechat_not_foreground')
        self.assertIn('未在前台', msg['_media_fail'])

    def test_image_preview_timeout_releases_send_and_gui_locks(self):
        import subprocess
        import threading

        send_lock, gui_lock = threading.Lock(), threading.Lock()
        win = types.SimpleNamespace(IsWindow=lambda hwnd: True, GetForegroundWindow=lambda: 100)
        process = types.SimpleNamespace(GetWindowThreadProcessId=lambda hwnd: (1, 42))
        db = types.SimpleNamespace(account='fixture', get_messages=lambda *a, **k: [
            {'type': '图片', 'local_id': 4, 'shard': 'test-shard'},
        ])
        env = {'ACCOUNT': {'verified': True, 'hwnd': 100, 'pid': 42}, 'db': db,
               'display_name': lambda username: '测试会话', 'configured_account_dir': lambda: 'fixture',
               'send_lock': send_lock, 'gui_lock': gui_lock, 'log': Mock()}

        def timeout(command, **kwargs):
            self.assertTrue(send_lock.locked() and gui_lock.locked())
            raise subprocess.TimeoutExpired(command, kwargs['timeout'])

        msg = {'username': 'peer', 'local_id': 4, 'shard': 'test-shard'}
        with patch.dict(sys.modules, {'win32gui': win, 'win32process': process}), \
                patch('image_ui_fallback.subprocess.run', side_effect=timeout) as worker:
            self.assertEqual(nested('image_ui_fallback', env)(msg), b'')
        worker.assert_called_once()
        self.assertFalse(send_lock.locked() or gui_lock.locked())
        self.assertTrue(any('子进程超时' in str(line) for line in env['log'].call_args_list))

    def test_decryption_validates_current_image_instead_of_old_probe(self):
        target = self.root / 'target.dat'
        probe = b'current-probe-16'
        probe = probe.ljust(16, b'!')
        target.write_bytes(V2_MAGIC + b'\0' * 9 + probe + b'\0')
        downloader = types.SimpleNamespace(_key_probe=b'old', _xor_key=123)
        observed = []
        downloader.decrypt_image = lambda path, **kw: observed.append((downloader._key_probe, downloader._xor_key, kw)) or b'decoded'
        bind_target_probe(downloader)
        bind_target_probe(downloader)
        self.assertEqual(downloader.decrypt_image(target, aes_key='example'), b'decoded')
        self.assertEqual(observed, [(probe, None, {'aes_key': 'example'})])

    def test_cdn_sticker_verifies_hash_and_samples_gif(self):
        frames = [Image.new('RGB', (12, 10), color) for color in ('red', 'green', 'blue')]
        buf = io.BytesIO()
        frames[0].save(buf, format='GIF', save_all=True, append_images=frames[1:], duration=100)
        raw = buf.getvalue()
        digest = hashlib.md5(raw).hexdigest()
        content = '<msg><emoji md5 = "' + digest + '" cdnurl="https://wxapp.tc.qq.com/a?a=1&amp;b=2"/></msg>'
        fetch = Mock(return_value=raw)
        preview, count = emoji_vision.load_preview(self.root, content, allow_network=True, fetch=fetch)
        self.assertEqual(count, 3)
        self.assertEqual(Image.open(io.BytesIO(preview)).format, 'PNG')
        fetch.assert_called_once_with('https://wxapp.tc.qq.com/a?a=1&b=2')
        self.assertIsNone(emoji_vision.load_preview(self.root, content, allow_network=True, fetch=lambda u: b'wrong asset'))

    def test_sticker_network_is_explicit_and_rejects_untrusted_hosts(self):
        for url in ('http://127.0.0.1/a', 'https://wxapp.tc.qq.com.evil.example/a'):
            fetch = Mock()
            content = '<emoji md5="' + 'a' * 32 + '" cdnurl="' + url + '"/>'
            self.assertIsNone(emoji_vision.load_preview(self.root, content, allow_network=True, fetch=fetch))
            fetch.assert_not_called()
        fetch = Mock()
        content = '<emoji md5="' + 'a' * 32 + '" cdnurl="https://wxapp.tc.qq.com/a"/>'
        self.assertIsNone(emoji_vision.load_preview(self.root, content, fetch=fetch))
        fetch.assert_not_called()


    def test_collection_rejects_wrong_local_hash(self):
        digest = 'a' * 32
        cache = self.root / 'cache/month/Emoticon' / digest[:2] / digest
        cache.parent.mkdir(parents=True)
        cache.write_bytes(self.image.read_bytes())
        callback = Mock()
        self.assertIsNone(emoji_vision.load_preview(self.root, '<emoji md5="' + digest + '"/>', on_original=callback))
        callback.assert_not_called()

    @unittest.skipUnless(HAS_CRYPTO, '需要 cryptography 才能校验 AES 回源解密')
    def test_encrypted_cdn_sticker_is_verified_after_decryption(self):
        raw = self.image.read_bytes()
        key = bytes(range(16))
        padding = 16 - len(raw) % 16
        cipher = Cipher(algorithms.AES(key), modes.CBC(bytes(16))).encryptor()
        encrypted = cipher.update(raw + bytes([padding]) * padding) + cipher.finalize()
        content = '<emoji md5="' + hashlib.md5(raw).hexdigest() + '" aeskey="' + key.hex() + '" encrypturl="https://wxapp.tc.qq.com/a"/>'
        saved = []
        self.assertIsNotNone(emoji_vision.load_preview(self.root, content, allow_network=True,
                                                     fetch=lambda u: encrypted,
                                                     on_original=lambda data, fmt: saved.append(data)))
        self.assertEqual(saved, [raw])


class MediaFailureLogTests(unittest.TestCase):
    """识别失败照旧不回话，但日志要能回答「这条消息她为什么没回」。

    以前的失败路径只有一个 return：内部日志没有消息 id，事后只能猜。
    """

    def env(self, stubs):
        # log_throttled 用真身跑：节流行为本身就是这次要验证的东西
        clock = types.SimpleNamespace(now=1_700_000_000.0)
        clock.time = lambda: clock.now
        env = dict(
            me='self',
            time=clock,
            _THROTTLE_LOG={},
            log=Mock(),
            log_error=Mock(),
            display_name=lambda chat: '好友',
            db=types.SimpleNamespace(get_nickname=lambda sender: '张三'),
            LOCAL_HTTP=types.SimpleNamespace(post=Mock()),   # 真连微信/服务端的替身
            token='',
            bot_url='http://localhost/webhook/wechat',
            CONN_STATE={'ok': True},
            ONLY_CHATS=[],
        )
        env.update(stubs)
        env['log_throttled'] = nested('log_throttled', env)
        # on_message_inner 会调用模块级 fix_garbled（0eba2cb 的乱码还原），单函数抽取要一起带上
        env['fix_garbled'] = nested('fix_garbled', env)
        env['on_message_inner'] = nested('on_message_inner', env)
        return env

    def message(self, mtype, **changes):
        msg = dict(username='peer', sender_username='friend', type=mtype, content='',
                   local_id=7, shard='shard1', create_time=200.)
        msg.update(changes)
        return msg

    def error_line(self, env):
        env['log_error'].assert_called_once()
        return env['log_error'].call_args.args[0]


    def test_skipped_messages_are_logged_with_reason(self):
        # 每条没处理的消息都要能在日志里找到原因，不能只剩一个 return。
        env = self.env({'describe_image': Mock(return_value='')})
        env['on_message_inner'](self.message('文本', content=''), None)
        env['on_message_inner'](self.message('文件', content='<msg><appmsg></appmsg></msg>'), None)
        env['on_message_inner'](self.message('文本', content='在吗', sender_username='self'), None)
        lines = ' '.join(str(call.args) for call in env['log'].call_args_list)
        self.assertIn('消息未处理', lines)
        self.assertIn('正文为空', lines)
        self.assertIn('没有可读正文', lines)
        self.assertIn('自己发出的消息', lines)
        self.assertIn('消息id=', lines, '每条跳过日志都要带消息 id')


    def test_exception_type_is_carried_into_the_error_line(self):
        # 落盘路径不存在 → getsize 抛 FileNotFoundError，异常类型要能带回消息上
        missing = str(ROOT / ('missing-image-%s.png' % uuid.uuid4().hex))
        env = dict(os=os, time=types.SimpleNamespace(sleep=lambda *_: None),
                   bot_url='http://localhost/webhook/wechat', log=Mock(), log_throttled=Mock(),
                   _get_media=lambda: types.SimpleNamespace(download_image=lambda *a, **k: missing),
                   LOCAL_HTTP=types.SimpleNamespace(post=Mock()))
        msg = {'username': 'peer', 'local_id': 7, 'shard': 'shard1'}
        self.assertEqual(nested('describe_image', env)(msg), '')
        self.assertEqual(msg.get('_media_fail'), 'FileNotFoundError')
        env['LOCAL_HTTP'].post.assert_not_called()


class MediaHangGuardTests(unittest.TestCase):
    """发一张图把整个会话卡死：图片密钥扫描不能无限等，识别也不能无限跑。"""

    def test_slow_key_scan_is_abandoned_instead_of_blocking_the_chat(self):
        calls = []

        def slow_scan(monitor=False, monitor_timeout=120.0, probe=None):
            calls.append(monitor)
            time.sleep(2.0)          # 真实现是 120 秒的「每 2 秒重扫」循环
            return 'late-key'

        dl = types.SimpleNamespace(_scan_aes_key=slow_scan)
        logs = []
        self.assertTrue(install_key_scan_guard(dl, log=lambda *a: logs.append(a),
                                               timeout=0.2, cooldown=60.0))
        started = time.monotonic()
        self.assertIsNone(dl._scan_aes_key(monitor=True))
        self.assertLess(time.monotonic() - started, 1.5, '超时后必须马上返回，不能等原扫描跑完')
        self.assertEqual(calls, [False], '必须强制单次扫描，不再挂 120 秒 monitor')
        self.assertTrue(any('先跳过' in str(item) for item in logs), '要留下能看懂的日志')

        # 冷却期内不再扫内存，避免每条图片都再卡一次
        self.assertIsNone(dl._scan_aes_key(monitor=True))
        self.assertEqual(calls, [False])

    def test_fast_key_scan_result_still_passes_through(self):
        seen = []

        def quick(monitor=False, monitor_timeout=120.0, probe=None):
            seen.append((monitor, probe))
            return 'fast-key'

        dl = types.SimpleNamespace(_scan_aes_key=quick)
        self.assertTrue(install_key_scan_guard(dl, log=lambda *a: None, timeout=1.0, cooldown=0))
        self.assertEqual(dl._scan_aes_key(monitor=True, probe=b'p'), 'fast-key')
        self.assertEqual(seen, [(False, b'p')], '取到密钥时原样返回，只是不再 monitor')
        self.assertFalse(install_key_scan_guard(dl), '重复安装要幂等')


class ImageDiagnosticsTests(unittest.TestCase):
    """密钥取不到时要能一眼看出：能不能离线派生、图来自哪个账号目录。"""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_image_key_note_reports_cfg_and_cache(self):
        workdir = self.root / 'keys'
        workdir.mkdir()
        db = types.SimpleNamespace(cfg_dword=0x1234, workdir=str(workdir))
        self.assertIn('cfgDword 可用', image_key_note(db))

        (workdir / 'image_keys.json').write_text('{}', encoding='utf-8')
        db2 = types.SimpleNamespace(cfg_dword=None, workdir=str(workdir))
        note = image_key_note(db2)
        self.assertIn('cfgDword 不可用', note)
        self.assertIn('密钥缓存有', note)

        self.assertIn('密钥缓存没有', image_key_note(types.SimpleNamespace(
            cfg_dword=None, workdir=str(self.root / 'missing'))))

    def test_image_dir_note_tells_current_account_from_elsewhere(self):
        current = self.root / 'wxid_a_1111'
        image = current / 'msg' / 'attach' / 'x' / '2026-11' / 'Img' / 'a.dat'
        image.parent.mkdir(parents=True)
        image.write_bytes(b'x')
        db = types.SimpleNamespace(account_dir=str(current))
        self.assertEqual(image_dir_note(db, str(image)), '当前账号目录')

        other = self.root / 'wxid_b_2222' / 'msg' / 'attach' / 'x' / 'Img' / 'a.dat'
        self.assertIn('非当前账号目录', image_dir_note(db, str(other)))
        self.assertEqual(image_dir_note(types.SimpleNamespace(account_dir=''), str(image)), '')


if __name__ == '__main__':
    unittest.main()
