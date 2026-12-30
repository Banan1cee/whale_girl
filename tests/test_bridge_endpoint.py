"""桥接就绪必须匹配实际端口、目录所有者和网关身份。"""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import config as bridge_config


class EndpointTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.data = Path(root.name, 'data')
        self.data.mkdir()
        self.port = self.data / 'server-port.txt'
        self.port.write_text('9191')
        (self.data / '.data.lock').write_text(json.dumps({
            'purpose': 'server', 'pid': 42, 'transport': 'http', 'instanceId': 'a' * 32,
        }))
        self.http = Mock()
        env = patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        for key in ('WHALE_BOT_URL', 'WHALE_DATA_HOME'):
            os.environ.pop(key, None)
        config = patch.multiple(bridge_config, ROOT=root.name, LOCAL_HTTP=self.http,
                                log=Mock(), log_error=Mock())
        config.start()
        self.addCleanup(config.stop)

    def wait(self):
        with patch('time.sleep'), patch('time.monotonic', side_effect=[0, 0, 1, 6]):
            return bridge_config.wait_for_server('http://127.0.0.1:8787/webhook/wechat',
                                                 timeout=5, cfg={}, token='fixture')

    @staticmethod
    def health(pid):
        return Mock(status_code=200, json=lambda: dict(service='whale-girl', ok=True, up=True, pid=pid))

    def test_rechecks_port_before_sending_token(self):
        def stale(*args, **kwargs):
            self.port.write_text('9292')
            self.http.get.side_effect = [self.health(42), Mock(status_code=200)]
            return self.health(93)
        self.http.get.side_effect = stale
        self.assertEqual(self.wait(), 'http://127.0.0.1:9292/webhook/wechat')
        first, second, auth = self.http.get.call_args_list
        self.assertIn('9191/healthz', first.args[0])
        self.assertNotIn('headers', first.kwargs)
        self.assertIn('9292/healthz', second.args[0])
        self.assertEqual(auth.kwargs['headers']['x-bot-token'], 'fixture')
        self.assertFalse(auth.kwargs['allow_redirects'])

    def test_auth_denial_stops_immediately(self):
        self.http.get.side_effect = [self.health(42), Mock(status_code=403)]
        self.assertFalse(self.wait())
        self.assertEqual(self.http.get.call_count, 2)
        self.assertIn('403', str(bridge_config.log_error.call_args))

    def test_no_server_lock_no_credentials_sent(self):
        (self.data / '.data.lock').unlink()
        self.http.get.return_value = self.health(42)
        self.assertFalse(self.wait())
        self.assertTrue(all('headers' not in call.kwargs for call in self.http.get.call_args_list))

    def test_explicit_external_url_is_preserved(self):
        os.environ['WHALE_BOT_URL'] = 'http://localhost:9999/webhook/wechat'
        self.http.get.return_value = self.health(123)
        self.assertEqual(self.wait(), os.environ['WHALE_BOT_URL'])
        self.assertEqual(self.http.get.call_count, 1)
        self.http.bind_local_http.assert_not_called()

    def test_invalid_or_non_http_identity_never_sends_credentials(self):
        for transport, instance in [('ipc', 'a' * 32), ('http', None), ('http', 'x' * 32),
                                    ('http', 'a' * 32 + '\n')]:
            with self.subTest(transport=transport, instance=instance):
                (self.data / '.data.lock').write_text(json.dumps({
                    'purpose': 'server', 'pid': 42, 'transport': transport, 'instanceId': instance,
                }))
                self.assertFalse(self.wait())
        self.http.bind_local_http.assert_not_called()
        self.http.get.assert_not_called()
