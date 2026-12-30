"""Exercise the Windows HTTP bridge against two isolated production kernels."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

import requests

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bridge"))
import config
from http_client import ThreadLocalHTTP


# Observe requests before the production handler can reject them with 409.
# Only record presence and lengths, never tokens or request bodies.
NODE = r"""
const fs = require('node:fs');
const { startServer } = require('./server');
(async () => {
  const app = await startServer({port:Number(process.argv[1]), host:'127.0.0.1'});
  const [handler] = app.server.listeners('request');
  app.server.removeListener('request', handler);
  app.server.on('request', (req, res) => {
    const row = {path:req.url, method:req.method, token:'x-bot-token' in req.headers,
      bytes:Number(req.headers['content-length'] || 0),
      expected:'x-whale-expected-instance' in req.headers, socket:req.socket.remotePort};
    fs.appendFileSync(process.env.WHALE_DATA_HOME + '/seen', JSON.stringify(row)+'\n');
    if (req.url === '/test-drop') return req.socket.destroy();
    if (req.url === '/test-unverified') return res.end('{}');
    if (req.url === '/test-redirect') {
      res.writeHead(307, {Location:'/test-replayed', 'X-Whale-Instance':req.headers['x-whale-expected-instance']});
      return res.end();
    }
    handler(req, res);
  });
  fs.writeFileSync(process.env.WHALE_DATA_HOME + '/ready', String(app.port));
  process.stdin.once('data', async () => { await app.close(); process.exit(0); });
})().catch(() => process.exit(1));
"""


@unittest.skipUnless(shutil.which('node'), 'Node required')
class HttpIdentityTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory(prefix='bridge-http-')
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        env = patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        for name in ('WHALE_BOT_URL', 'WHALE_DESKTOP_KEY', 'WHALE_DESKTOP_PIPE', 'WHALE_DESKTOP_PID'):
            os.environ.pop(name, None)
        self.client = ThreadLocalHTTP(platform='nt')
        self.addCleanup(self.client.close)
        local = patch.object(config, 'LOCAL_HTTP', self.client)
        local.start()
        self.addCleanup(local.stop)
        os.environ['WHALE_DATA_HOME'] = str(self.root / 'a')
        self.a, self.port = self.kernel('a', 0)
        self.url = config.wait_for_server('', timeout=5, cfg={}, token='fixture')
        self.assertTrue(self.url)

    def kernel(self, name, port):
        home = self.root / name
        home.mkdir()
        cfg = {'gateway': {'wechat': {'inboundToken': 'fixture'}}, 'deepseek': {'mock': True},
               'env': {'autoDetect': False}, 'reminder': {'enabled': False}, 'watchConfig': False}
        (home / 'config.json').write_text(json.dumps(cfg), encoding='utf-8')
        env = {k: v for k, v in os.environ.items() if k.upper() in (
            'PATH', 'SYSTEMROOT', 'WINDIR', 'TEMP', 'TMP', 'COMSPEC', 'PATHEXT')}
        env.update(HOME=str(home), USERPROFILE=str(home), WHALE_CONFIG_HOME=str(home),
                   WHALE_DATA_HOME=str(home))
        child = subprocess.Popen(['node', '-e', NODE, str(port)], cwd=ROOT, env=env,
                                 stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(self.stop, child)
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            if (home / 'ready').exists() and (home / 'ready').stat().st_size:
                break
            self.assertIsNone(child.poll(), 'fixture kernel exited')
            time.sleep(.05)
        return child, int((home / 'ready').read_text())

    @staticmethod
    def stop(child):
        if child.poll() is None:
            try:
                child.communicate(b'stop', timeout=6)
            except subprocess.TimeoutExpired:
                child.kill()
                child.communicate()

    def seen(self, name):
        return [json.loads(line) for line in (self.root / name / 'seen').read_text().splitlines()]

    def test_port_takeover_never_receives_token_or_body(self):
        self.stop(self.a)
        _, port = self.kernel('b', self.port)
        self.assertEqual(port, self.port)
        with self.assertRaises(requests.RequestException):
            self.client.post(self.url.replace('/webhook/wechat', '/api/bridge/heartbeat'),
                             headers={'x-bot-token': 'fixture'}, json={'message': 'synthetic'}, timeout=3)
        seen = self.seen('b')
        self.assertEqual([(r['path'], r['expected'], r['token'], r['bytes']) for r in seen],
                         [('/healthz', True, False, 0)])

    def test_authenticated_connection_and_unrelated_origin(self):
        rows = self.seen('a')
        auth = rows[-1]
        self.assertEqual(auth['path'], '/webhook/wechat')
        self.assertTrue(auth['expected'] and auth['token'])
        self.assertEqual(rows[-2]['socket'], auth['socket'])
        with ThreadPoolExecutor(max_workers=1) as worker:
            reply = worker.submit(self.client.get, self.url,
                                  headers={'x-bot-token': 'fixture'}, timeout=3).result()
        self.assertEqual(reply.status_code, 200)
        probe, request = self.seen('a')[-2:]
        self.assertEqual((probe['path'], probe['expected'], probe['token']), ('/healthz', True, False))
        self.assertEqual(probe['socket'], request['socket'])
        self.assertNotEqual(request['socket'], auth['socket'])
        self.assertTrue(request['expected'] and request['token'])
        _, other = self.kernel('b', 0)
        self.client.get('http://127.0.0.1:%d/healthz' % other, timeout=3)
        self.assertFalse(self.seen('b')[-1]['expected'])

    def test_disconnect_redirect_and_unverified_response_never_replay(self):
        def post(path):
            return self.client.post(self.url.replace('/webhook/wechat', path), timeout=3,
                                    json={'synthetic': True}, headers={'x-bot-token': 'fixture'})

        with self.assertRaises(requests.RequestException):
            post('/test-drop')
        self.assertEqual(post('/test-redirect').status_code, 307)
        with self.assertRaises(requests.RequestException):
            post('/test-unverified')
        rows = [r for r in self.seen('a') if r['method'] == 'POST']
        self.assertEqual([r['path'] for r in rows], ['/test-drop', '/test-redirect', '/test-unverified'])
        self.assertTrue(all(r['expected'] and r['token'] and r['bytes'] > 0 for r in rows))


if __name__ == '__main__':
    unittest.main()
