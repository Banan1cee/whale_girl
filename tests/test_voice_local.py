"""Local TTS fixtures use silent generated PCM, no credentials, UI, devices or external services."""
import http.client
import io
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest.mock import Mock, patch
import wave

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import voice_host
import voice_media as media
import voice_worker

LOCAL = 'local-openai'
ADDRESS = 'http://127.0.0.1:8880/v1/audio/speech'
HTTPConnection = http.client.HTTPConnection


def silent_wav(seconds=1, channels=1):
    buf = io.BytesIO()
    with wave.open(buf, 'wb') as stream:
        stream.setparams((channels, 2, 16000, 0, 'NONE', ''))
        stream.writeframes(bytes(int(16000 * seconds) * channels * 2))
    return buf.getvalue()


class LocalVoiceTests(unittest.TestCase):
    def setUp(self):
        self.root = self.enterContext(tempfile.TemporaryDirectory())
        self.file = Path(self.root, 'data', 'voice-send.json')
        self.wav = Path(self.root, 'result.wav')
        self.settings = {'Provider': LOCAL, 'Model': 'local-model', 'Voice': 'tone_01',
                         'Device': 'fixture-output', 'Address': ADDRESS, 'Enabled': False}
        self.enterContext(patch.object(media, 'list_audio_devices', return_value=[
            {'id': 'fixture-output', 'name': 'Fixture'}]))
        self.load_key = self.enterContext(patch.object(media, 'load_key', return_value='cloud-fixture'))
        self.save_key = self.enterContext(patch.object(media, 'save_key'))
        self.enterContext(patch.object(media, '_session', side_effect=AssertionError('no cloud requests')))
        self.http = self.enterContext(patch.object(http.client, 'HTTPConnection'))
        self.conn = self.http.return_value
        self.response = self.conn.getresponse.return_value
        self.response.status = 200
        self.set_audio(silent_wav())

    def set_audio(self, audio, **overrides):
        headers = {'content-type': 'audio/wav', 'content-length': str(len(audio)), **overrides}
        self.response.getheader.side_effect = lambda k, default=None: headers.get(k.lower(), default)
        self.response.read1.side_effect = io.BytesIO(audio).read

    def synth(self, **settings):
        return media.synthesize({**self.settings, **settings}, 'ignored-key', '合成测试', str(self.wav),
                                'do not send this prompt', 85)

    def test_desktop_selection_is_separate_and_requires_explicit_enable(self):
        self.assertEqual(media.load_settings(self.root)['Provider'], 'breezeblue')
        media.save_settings(self.root, {'Provider': 'deepseek', 'Model': 'deepseek-tts', 'Voice': 'stella',
                                       'Instructions': 'cloud-only', 'Device': 'fixture-output', 'Enabled': True})
        before = self.file.read_bytes()
        self.load_key.reset_mock()
        self.save_key.reset_mock()
        with self.assertRaises(ValueError):
            media.save_settings(self.root, dict(self.settings, Enabled=True))
        with self.assertRaises(ValueError):
            media.save_settings(self.root, self.settings, 'do-not-store')
        self.assertEqual(self.file.read_bytes(), before)
        selected = media.save_settings(self.root, dict(self.settings, Instructions='cloud-only', CloneVoice='old-voice'))
        self.assertFalse(selected['Enabled'])
        self.assertEqual(selected['Instructions'], '')
        self.assertEqual(selected['CloneVoice'], '')
        self.assertEqual(selected['Profiles']['deepseek']['Voice'], 'stella')
        self.assertTrue(media.save_settings(self.root, dict(selected, Enabled=True))['Enabled'])
        self.assertNotIn('cloud-fixture', self.file.read_text(encoding='utf8'))
        self.load_key.assert_not_called()
        self.save_key.assert_not_called()
        self.http.assert_not_called()

    def test_only_desktop_lists_local_service_and_no_key_or_catalog_exists(self):
        rows = voice_host.run(self.root, {'action': 'load'})['providers']
        self.assertEqual(len(rows), 6)
        local = next(item for item in rows if item['Id'] == LOCAL)
        self.assertEqual((local['KeyUrl'], local['hasKey'], local['models'], local['voices']), ('', False, [], []))
        self.assertFalse(any(LOCAL in str(item) for item in self.load_key.call_args_list))
        remote = voice_host.run(self.root, {'action': 'voice-read'})
        self.assertEqual(len(remote['profiles']), 5)
        self.assertNotIn(LOCAL, str(remote))
        self.load_key.reset_mock()
        for action in ('check-key', 'voices', 'models', 'voice-save', 'voice-catalog', 'voice-check-key'):
            with self.subTest(action=action), self.assertRaises(ValueError):
                voice_host.run(self.root, {'action': action, 'provider': LOCAL})
        self.load_key.assert_not_called()
        self.http.assert_not_called()

    def test_phone_cannot_enable_or_replace_local_settings_or_start_a_test(self):
        media.save_settings(self.root, self.settings)
        before = self.file.read_bytes()
        for request in ({'action': 'voice-toggle', 'enabled': True},
                        {'action': 'voice-save', 'provider': 'deepseek', 'model': 'deepseek-tts', 'voice': 'stella',
                         'device': 'fixture-output', 'hotkey': 'Ctrl+Alt', 'probability': 50, 'timeout': 5,
                         'privateChats': True, 'groups': False}):
            with self.subTest(request=request), self.assertRaises(ValueError):
                voice_host.run(self.root, request)
        self.assertEqual(before, self.file.read_bytes())
        media.save_settings(self.root, dict(self.settings, Enabled=True))
        with self.assertRaisesRegex(ValueError, '试听'):
            voice_host.run(self.root, {'action': 'test'})
        self.assertFalse(Path(self.root, 'data', 'voice-send-tests').exists())
        self.http.assert_not_called()

    def test_fixed_direct_request_contains_only_text_and_local_selections(self):
        with patch.dict(os.environ, {'HTTP_PROXY': 'http://not-used.invalid:8080', 'NO_PROXY': ''}):
            result = self.synth(Instructions='fixture-prompt', CloneVoice='private-voice',
                                Profiles={'deepseek': {'Voice': 'stella'}}, ReferenceAudio='file:///unrelated.wav')
        self.http.assert_called_once_with('127.0.0.1', 8880, timeout=30)
        self.conn.request.assert_called_once()
        call = self.conn.request.call_args
        self.assertEqual(call.args[:2], ('POST', '/v1/audio/speech'))
        self.assertEqual(json.loads(call.kwargs['body']), {
            'input': '合成测试', 'response_format': 'wav', 'model': 'local-model', 'voice': 'tone_01'})
        self.assertEqual(set(k.lower() for k in call.kwargs['headers']), {'content-type', 'accept', 'connection'})
        self.assertEqual(media.validate_wave(self.wav), 1)
        self.assertEqual(result['HttpStatus'], 200)
        self.conn.close.assert_called_once()
        self.load_key.assert_not_called()

    def test_preview_plays_only_the_returned_wav_without_reading_keys(self):
        play = Mock()
        with patch.dict(sys.modules, {'winsound': types.SimpleNamespace(PlaySound=play, SND_FILENAME=1, SND_NODEFAULT=2)}):
            out = voice_host.run(self.root, {'action': 'preview', 'settings': self.settings, 'text': '无声测试'})
        self.assertTrue(out['ok'])
        play.assert_called_once()
        self.assertFalse(Path(play.call_args.args[0]).exists())
        self.load_key.assert_not_called()
        self.assertFalse(self.file.exists())

    def test_invalid_addresses_and_reference_paths_are_rejected_before_connecting(self):
        for change in ({'Address': 'http://localhost:8880/v1/audio/speech'}, {'Address': ADDRESS + '?key=item'},
                       {'Address': 'https://not-used.invalid'}, {'Address': 'http://127.0.0.1:8080/file'},
                       {'Model': '../model'}, {'Voice': 'C:\\private.wav'}, {'Voice': 'file:///voice.wav'},
                       {'Voice': 'reference.wav'}, {'Voice': 'x' * 161}, {'Model': 'x\ny'}):
            with self.subTest(change=change):
                with self.assertRaises(ValueError):
                    self.synth(**change)
                with self.assertRaises(ValueError):
                    media.save_settings(self.root, {**self.settings, **change})
        self.http.assert_not_called()
        self.assertFalse(self.file.exists())

    def test_bad_audio_redirects_and_oversized_replies_never_reach_the_output(self):
        for status in (201, 202, 301, 302, 307, 308, 404, 500):
            self.response.status = status
            with self.subTest(status=status), self.assertRaises((RuntimeError, ValueError)):
                self.synth()
            self.response.read1.assert_not_called()
        self.assertEqual(self.conn.request.call_count, 8)
        self.response.status = 200
        for audio, headers in ((b'not a wav', {}), (silent_wav()[:-1], {}), (silent_wav(0.5), {}),
                               (silent_wav(56), {}), (silent_wav(channels=3), {}),
                               (silent_wav(), {'content-type': 'text/html'}),
                               (silent_wav(), {'content-encoding': 'gzip'}),
                               (silent_wav(), {'content-length': '20000000'}),
                               (silent_wav(), {'content-length': '64'}),
                               (silent_wav(), {'content-length': 'nan'})):
            self.set_audio(audio, **headers)
            with self.subTest(headers=headers), self.assertRaises(ValueError):
                self.synth()
        self.set_audio(b'x' * (12 * 1024 * 1024 + 1), **{'content-length': None})
        with self.assertRaisesRegex(ValueError, '过大'):
            self.synth()
        self.assertFalse(self.wav.exists())

    def test_connection_errors_do_not_expose_data(self):
        self.conn.getresponse.side_effect = OSError('fixture-private-error')
        with self.assertRaises((RuntimeError, ValueError)) as caught:
            self.synth()
        self.assertNotIn('fixture-private-error', str(caught.exception))
        self.assertNotIn('合成测试', str(caught.exception))
        self.conn.close.assert_called_once()
        self.assertFalse(self.wav.exists())

    def test_whitespace_alias_cannot_route_local_through_a_cloud_handler(self):
        with self.assertRaises(ValueError):
            self.synth(Provider=' local-openai ')
        with self.assertRaises(ValueError):
            media.catalog('local-openai ', 'ignored', False)
        self.http.assert_not_called()

    def test_trickle_response_hits_absolute_deadline_without_a_network_service(self):
        # 只用进程内的两个套接字。每次读取都比超时短，整段传输仍须及时中止。
        client, server = socket.socketpair()
        self.addCleanup(client.close)
        self.addCleanup(server.close)
        self.conn.sock = client
        self.response.read1.side_effect = client.recv
        self.response.getheader.side_effect = lambda k, default=None: 'audio/wav' if k.lower() == 'content-type' else default
        stop = threading.Event()
        def drift():
            while not stop.wait(0.02):
                try:
                    server.sendall(b'x')
                except OSError:
                    break
        thread = threading.Thread(target=drift, daemon=True)
        thread.start()
        started = time.monotonic()
        try:
            with self.assertRaises(TimeoutError):
                media.synthesize(self.settings, '', 'fixture', str(self.wav), timeout=0.25)
            self.assertLess(time.monotonic() - started, 3)
            self.assertFalse(self.wav.exists())
        finally:
            stop.set()
            thread.join(1)

    def test_wire_format_with_real_http_parser_and_only_paired_sockets(self):
        # 禁止建立网络连接，用一对测试套接字核对真实 HTTP 编解码与请求头。
        client, server = socket.socketpair()
        self.addCleanup(client.close)
        self.addCleanup(server.close)
        client.settimeout(3)
        server.settimeout(3)
        class PairedConnection(HTTPConnection):
            def connect(self):
                self.sock = client

        self.http.side_effect = PairedConnection
        wire = bytearray()
        def serve():
            while b'\r\n\r\n' not in wire:
                data = server.recv(4096)
                if not data:
                    return
                wire.extend(data)
            head, body = bytes(wire).split(b'\r\n\r\n', 1)
            length = int(head.lower().split(b'content-length: ')[1].split(b'\r\n')[0])
            while len(body) < length:
                chunk = server.recv(length - len(body))
                if not chunk:
                    return
                wire.extend(chunk)
                body += chunk
            audio = silent_wav()
            server.sendall(b'HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nContent-Length: '
                           + str(len(audio)).encode() + b'\r\nConnection: close\r\n\r\n' + audio)
        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        try:
            self.synth()
        finally:
            thread.join(4)
        self.assertFalse(thread.is_alive())
        self.assertTrue(wire.startswith(b'POST /v1/audio/speech HTTP/1.1\r\nHost: 127.0.0.1:8880\r\n'))
        for secret in (b'authorization', b'proxy-', b'ignored-key', b'do not send this prompt'):
            self.assertNotIn(secret, wire.lower())
        self.assertEqual(media.validate_wave(self.wav), 1)

    def test_worker_does_not_read_a_key_or_repurpose_a_queued_phone_test(self):
        media.save_settings(self.root, self.settings)
        media.save_settings(self.root, dict(self.settings, Enabled=True))
        folder = Path(self.root, 'data', 'voice-send-jobs')
        folder.mkdir()
        with patch.object(media, 'synthesize', side_effect=ValueError('stop before recording')) as synth:
            for i, extra in enumerate(({}, {'SynthTimeoutSec': 30})):
                job = folder / (str(i) * 32 + '.json')
                job.write_text(json.dumps({'Text': 'fixture', 'Hwnd': 0, **extra}), encoding='utf8')
                self.assertEqual(voice_worker.run(self.root, str(job)), 2)
                self.assertFalse(Path(str(job) + '.ready').exists())
            synth.assert_called_once()
            self.assertEqual(synth.call_args.args[1], '')
        self.load_key.assert_not_called()
        self.http.assert_not_called()


if __name__ == '__main__':
    unittest.main()
