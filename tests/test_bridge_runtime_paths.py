"""Compare the isolated bridge startup with the production Node config loader."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
NODE = r"""
const {loadConfig} = require('./src/infra/config');
const cfg = loadConfig({root:process.argv[1], readOnly:true});
console.log(JSON.stringify([cfg.paths.dataDir, cfg.paths.configFile, cfg.gateway.wechat.inboundToken]));
"""
BRIDGE = r"""
import json, sys, types
sys.path[:0] = sys.argv[1:3]
sys.modules['bg_sender'] = types.SimpleNamespace(configure=lambda *a, **kw: None)
import engine as g
g.log('synthetic startup')
cfg = g.bridge_config
if len(sys.argv) == 3:
    g.find_account_dirs = lambda _: ['account-fixture']
    g.account_wxid = lambda name: name
    assert g.write_accounts_cache(g.DATA_DIR, account='account-fixture', nick='fixture', probe_others=False)
if len(sys.argv) > 3:
    import ast
    from pathlib import Path
    from types import SimpleNamespace
    url = g.wait_for_server('', timeout=5, cfg=g.CURRENT_CONFIG, token=cfg.wechat_token(g.CURRENT_CONFIG))
    assert url
    source = Path(sys.argv[2], 'app.py')
    tree = ast.parse(source.read_text(encoding='utf8'))
    start = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == 'start')
    ready = next(n for n in start.body if 'bridge-ready.json' in ast.unparse(n))
    runtime = SimpleNamespace(bot_url=url, ffmpeg_available=lambda: False)
    exec(compile(ast.Module(body=[ready], type_ignores=[]), str(source), 'exec'), {'G': g, 'self': runtime})
    assert json.loads(Path(g.DATA_DIR, 'bridge-ready.json').read_text(encoding='utf8'))['botUrl'] == url
    g.LOCAL_HTTP.close()
print(json.dumps([cfg._data_dir(), g.CONFIG_PATH, cfg.wechat_token(g.CURRENT_CONFIG),
                  g.LOG_FILE, g.bridge_log.BOOT_LOG, cfg.build_bot_url(g.CURRENT_CONFIG), cfg._http_owner()]))
"""


@unittest.skipUnless(shutil.which('node'), 'Node required')
class RuntimePathTests(unittest.TestCase):
    def check_paths(self, overrides, legacy=False):
        with tempfile.TemporaryDirectory(prefix='wg-path-') as folder:
            root = Path(folder)
            (root / 'bridge').mkdir()
            shutil.copyfile(ROOT / 'bridge/engine.py', root / 'bridge/engine.py')
            env = {k: v for k, v in os.environ.items() if k.upper() in (
                'PATH', 'SYSTEMROOT', 'WINDIR', 'TEMP', 'TMP', 'COMSPEC', 'PATHEXT')}
            env.update(HOME=folder, USERPROFILE=folder, XDG_DATA_HOME=str(root / 'xdg-data'),
                       XDG_CONFIG_HOME=str(root / 'xdg-config'), PYTHONUTF8='1')
            env.update({k: v.replace('$ROOT', folder) for k, v in overrides.items()})

            def node_config():
                return json.loads(subprocess.check_output(['node', '-e', NODE, folder],
                                  cwd=ROOT, env=env, timeout=10, encoding='utf8'))

            data, current, _ = node_config()
            for path, value in [(root / 'data/config.json', 'old'), (root / 'config.json', 'legacy'),
                                (Path(current), 'current')]:
                if legacy and value == 'current':
                    continue
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(json.dumps({'gateway': {'wechat': {'inboundToken': value}},
                                            'deepseek': {'mock': True}, 'env': {'autoDetect': False},
                                            'watchConfig': False, 'reminder': {'enabled': False}}),
                                encoding='utf-8-sig')
            expected = node_config()
            data = Path(data)
            for directory in (root / 'data', data):
                directory.mkdir(parents=True, exist_ok=True)
                actual = directory == data
                (directory / 'server-port.txt').write_text('9191' if actual else '9292')
                (directory / '.data.lock').write_text(json.dumps({'purpose':'server', 'transport':'http',
                    'pid': 42 if actual else 43, 'instanceId':'a' * 32}))
            command = [sys.executable, '-B', '-c', BRIDGE, str(root / 'bridge'), str(ROOT / 'bridge')]
            result = subprocess.check_output(command, cwd=root, env=env, encoding='utf8', timeout=15)
            observed = json.loads(result.splitlines()[-1])
            self.assertEqual(observed[:3], expected)
            cache = json.loads((data / 'accounts.json').read_text(encoding='utf8'))
            self.assertEqual(cache['accounts'][0]['nick'], 'fixture')
            if data != root / 'data':
                self.assertFalse((root / 'data/accounts.json').exists())
            self.assertEqual(observed[3:5], [str(data / 'wechat-bridge-4x.log'), str(data / 'bridge-boot.log')])
            self.assertTrue(all(Path(f).is_file() for f in observed[3:5]))
            self.assertEqual(observed[5:], ['http://127.0.0.1:9191/webhook/wechat', [42, 'a' * 32]])

            if len(overrides) == 2:
                (data / '.data.lock').unlink()
                (data / 'server-port.txt').unlink()
                self.check_login(root, data, env, command)

    def check_login(self, root, data, env, command):
        script = """
const {startServer} = require('./server');
startServer({root:process.argv[1], port:0, host:'127.0.0.1'}).then(app => {
  process.stdin.once('data', async () => { await app.close(); process.exit(0); });
}).catch(() => process.exit(1));
"""
        with subprocess.Popen(['node', '-e', script, str(root)], cwd=ROOT, env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL) as child:
            try:
                deadline = time.monotonic() + 10
                while not (data / 'server-port.txt').exists():
                    self.assertIsNone(child.poll())
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(.05)
                subprocess.run(command + ['login'], cwd=root, env=env, timeout=12,
                               check=True, stdout=subprocess.DEVNULL)
                self.assertTrue((data / 'bridge-ready.json').exists())
                self.assertFalse((root / 'data/bridge-ready.json').exists())
            finally:
                try:
                    child.communicate(b'stop', timeout=5)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.communicate()

    def test_separate_overrides(self):
        self.check_paths({'WHALE_DATA_HOME': '$ROOT/custom-data', 'WHALE_CONFIG_HOME': '$ROOT/custom-config'})

    def test_config_only(self):
        self.check_paths({'WHALE_CONFIG_HOME': '  ~/config-only  '})

    def test_data_only(self):
        self.check_paths({'WHALE_DATA_HOME': '$ROOT/custom-data'})

    def test_legacy_root_config(self):
        self.check_paths({'WHALE_CONFIG_HOME': '$ROOT/missing'}, legacy=True)

    def test_default_paths(self):
        self.check_paths({})


if __name__ == '__main__':
    unittest.main()
