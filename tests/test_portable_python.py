"""只运行合成探针，不导入桥接或调用真实微信。"""
import ast
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest

ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / 'bridge'


def worker_commands():
    # 取实际传给子进程的参数表达式，避免为了校验启动选项而导入语音、截图或 UIA 驱动。
    for path in sorted(BRIDGE.glob('*.py')):
        source = path.read_text(encoding='utf-8-sig')
        if 'sys.executable' not in source:
            continue
        for node in ast.walk(ast.parse(source)):
            if not isinstance(node, ast.Call) or not node.args or not isinstance(node.args[0], ast.List):
                continue
            args = node.args[0]
            if not args.elts or ast.unparse(args.elts[0]) != 'sys.executable':
                continue
            yield path.name, compile(ast.Expression(args), path.name, 'eval'), node.keywords


def arguments(expr, *, windows=True, isolated=True):
    flags = SimpleNamespace(isolated=int(isolated), no_user_site=int(isolated))
    child = SimpleNamespace(executable=sys.executable, platform='win32' if windows else 'linux', flags=flags)
    return eval(expr, {
        '__builtins__': {'str': str, 'int': int},
        'sys': child, 'os': os, 'root': 'fixture', 'pid': 101, '_PROBE': 'pass',
        'worker': 'worker.py', 'path': 'job.json', '__file__': 'fixture.py',
        'helper': 'helper.py', 'box': [0, 1, 2, 3],
    })


class PortablePythonTests(unittest.TestCase):
    def test_workers_retain_options_and_only_isolate_the_windows_bundle(self):
        calls = list(worker_commands())
        expected = {'cover_audio.py', 'image_ui_fallback.py', 'moments_worker.py', 'proc_files.py', 'voice_reply.py'}
        if (BRIDGE / 'pat_worker.py').is_file():
            expected.update(('moment_compat.py', 'sender_mixin.py'))
        self.assertTrue(expected.issubset({name for name, _, _ in calls}))
        for name, expr, keywords in calls:
            with self.subTest(worker=name):
                plain = arguments(expr, isolated=False)
                self.assertNotIn('-s', plain)
                self.assertEqual(arguments(expr, windows=False), plain)
                bundled = arguments(expr)
                self.assertEqual(bundled.count('-s'), 1)
                self.assertNotIn('-I', bundled)
                # -s 必须在 Python 入口之前。-X utf8 自带一个参数，不能拆开它们。
                expected = plain.copy()
                at = expected.index('-c') if '-c' in expected else next(
                    i for i, value in enumerate(expected[1:], 1) if value.endswith('.py'))
                expected.insert(at, '-s')
                self.assertEqual(bundled, expected)
                self.assertNotIn('env', {kw.arg for kw in keywords}, '保持从父进程继承环境')

    def test_child_probe_ignores_foreign_user_site_and_keeps_utf8(self):
        # 构造一个完全独立的用户目录，使用无内容标记文件，只检查查找结果。
        expr = next(expr for name, expr, _ in worker_commands() if name == 'proc_files.py')
        args = arguments(expr)
        options = args[1:args.index('-c')]
        with tempfile.TemporaryDirectory(prefix='whale-python-') as root:
            env = dict(os.environ, PYTHONUSERBASE=root, PYTHONUTF8='1', PYTHONIOENCODING='utf-8')
            env.pop('PYTHONNOUSERSITE', None)
            env.pop('PYTHONPATH', None)
            command = [sys.executable, '-B']
            def probe(flags, script):
                result = subprocess.run(command + flags + ['-c', script], env=env, cwd=root,
                                        capture_output=True, encoding='utf-8', timeout=10, check=True)
                return result.stdout.strip()

            directory = Path(probe(['-s'], 'import site; print(site.getusersitepackages())')).resolve()
            self.assertTrue(directory.is_relative_to(Path(root).resolve()))
            dummy = directory / 'win32'
            dummy.mkdir(parents=True)
            (directory / 'pywin32.pth').write_text('win32\n', encoding='utf-8')
            (dummy / 'win32gui.py').write_text('', encoding='utf-8')
            script = (
                'import sys, site, json, pathlib, importlib.util as u; '
                'spec = u.find_spec("win32gui"); '
                'foreign = spec and pathlib.Path(spec.origin).is_relative_to(pathlib.Path.cwd()); '
                'print(json.dumps([bool(sys.flags.no_user_site), bool(site.ENABLE_USER_SITE), '
                'bool(foreign), "中文\\U0001F433"], ensure_ascii=False))')
            # 便携解释器在 _pth 隔离下仍可能启用用户 site，验证旧参数能选到模拟副本。
            if sys.platform == 'win32' and (Path(sys.executable).parent / 'python312._pth').is_file():
                self.assertEqual(json.loads(probe([], script)), [False, True, True, '中文🐳'])
            # 不带环境保护时仍由显式选项隔离；再验证孙进程单独继承环境也能隔离。
            self.assertEqual(json.loads(probe(options, script)), [True, False, False, '中文🐳'])
            env['PYTHONNOUSERSITE'] = '1'
            self.assertEqual(json.loads(probe([], script)), [True, False, False, '中文🐳'])


if __name__ == '__main__':
    unittest.main()
