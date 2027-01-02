"""Pure source-only tests for staging-time runtime repairs. No UI/process imports."""
import ast
import importlib.util
from pathlib import Path
import shutil
import tempfile
import unittest

script = Path(__file__).resolve().parents[1] / 'scripts' / 'prepare-sticker-runtime.py'
spec = importlib.util.spec_from_file_location('runtime_prepare', script)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

DRIVER = '''class WeChatUIA:
    @staticmethod
    def _search_button(win):
        return win
'''
ACCESS = '''class AccessibilityGate:
    @classmethod
    def _weixin_dll_module(cls, pid: int):
        for base, size, name, path in cls._process_modules(pid) or ():
            if name.lower() == "weixin.dll":
                return base, size, path
        return None
'''

class RuntimeSourceTest(unittest.TestCase):
    def test_shipped_vendor_prepares_without_touching_upstream_and_is_idempotent(self):
        source = script.parents[1] / 'vendor' / 'wechatauto'
        upstream = {p.relative_to(source): p.read_bytes() for p in source.rglob('*') if p.is_file()}
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp) / 'runtime/python/Lib/site-packages/wechatauto'
            shutil.copytree(source, package)
            changed = mod.prepare(tmp)
            self.assertEqual(changed, [package / 'db.py'])
            for file in package.rglob('*.py'):
                ast.parse(file.read_text(encoding='utf-8'), filename=str(file))
            prepared = {p.relative_to(package): p.read_bytes() for p in package.rglob('*') if p.is_file()}
            self.assertEqual([str(p) for p in prepared if prepared[p] != upstream[p]], ['db.py'])
            self.assertEqual(mod.prepare(tmp), [])
            self.assertEqual(prepared, {p.relative_to(package): p.read_bytes() for p in package.rglob('*') if p.is_file()})
        self.assertEqual(upstream, {p.relative_to(source): p.read_bytes() for p in source.rglob('*') if p.is_file()})

    def test_upstream_module_selection_stays_bound_to_the_requested_pid(self):
        source = script.parents[1] / 'vendor' / 'wechatauto' / 'accessibility.py'
        tree = ast.parse(source.read_text(encoding='utf-8'))
        method = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef)
                      and n.name == '_weixin_dll_module')
        scope = {}
        exec(compile(ast.Module(body=[method], type_ignores=[]), '<vendor>', 'exec'), scope)
        calls = []

        class Gate:
            _weixin_dll_module = scope['_weixin_dll_module']

            @staticmethod
            def _process_modules(pid):
                calls.append(pid)
                if pid == 10:
                    return [(1, 2, 'WeChatWin.dll', 'wrong.dll'), (3, 4, 'Weixin.dll.old', 'old.dll')]
                return [(5, 6, 'WEIXIN.DLL', 'right.dll')]

        self.assertIsNone(Gate._weixin_dll_module(10))
        self.assertEqual(calls, [10])
        self.assertEqual(Gate._weixin_dll_module(11), (5, 6, 'right.dll'))

    def test_rejects_regressions_instead_of_rewriting_upstream(self):
        for driver, access in (
            (DRIVER.replace('@staticmethod', '@staticmethod\n    @staticmethod'), ACCESS),
            (DRIVER.replace('(win)', '(self, win)'), ACCESS),
            (DRIVER, ACCESS.replace(' == "weixin.dll"', '.startswith("weixin")')),
            (DRIVER, ACCESS + '    def _find_main_weixin_pid(self): pass\n'),
        ):
            with self.subTest(driver=driver, access=access), tempfile.TemporaryDirectory() as tmp:
                pkg = Path(tmp) / 'runtime/python/Lib/site-packages/wechatauto'
                pkg.mkdir(parents=True)
                a, b = pkg / 'uia_driver.py', pkg / 'accessibility.py'
                a.write_text(driver, encoding='utf-8')
                b.write_text(access, encoding='utf-8')
                before = a.read_bytes(), b.read_bytes()
                with self.assertRaises(RuntimeError):
                    mod.prepare(tmp)
                self.assertEqual((a.read_bytes(), b.read_bytes()), before)

    def test_unknown_runtime_layout_is_not_silently_patched(self):
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / 'runtime/python/Lib/site-packages/wechatauto'; pkg.mkdir(parents=True)
            (pkg / 'uia_driver.py').write_text('class Unsupported: pass', encoding='utf-8')
            (pkg / 'accessibility.py').write_text(ACCESS, encoding='utf-8')
            with self.assertRaises(RuntimeError): mod.prepare(tmp)

    def test_key_failure_hint_no_longer_crashes_on_unreadable_wechat_process(self):
        """Upstream 提示代码把 PID 列表当三元组解包，导致桥接启动直接 TypeError。"""
        db = '''def hint(perms):
    blocked = [p for p, ok, err in perms if not ok]
    if blocked:
        print("[wechatauto]  >> 部分微信进程无法读取内存 (PID %s，错误码 %s)："
              "请用管理员身份运行 Python"
              % (", ".join(str(p) for p, _, _ in blocked),
                 ", ".join(str(e) for _, _, e in blocked)))
'''
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / 'runtime/python/Lib/site-packages/wechatauto'; pkg.mkdir(parents=True)
            (pkg / 'uia_driver.py').write_text(DRIVER, encoding='utf-8')
            (pkg / 'accessibility.py').write_text(ACCESS, encoding='utf-8')
            target = pkg / 'db.py'; target.write_text(db, encoding='utf-8')
            mod.prepare(tmp)
            text = target.read_text(encoding='utf-8')
            self.assertIn('blocked = [(p, err) for p, ok, err in perms if not ok]', text)
            self.assertNotIn('for p, _, _ in blocked', text)
            scope = {}
            exec(compile(text, '<mock db>', 'exec'), scope)
            before = target.read_bytes()
            mod.prepare(tmp)          # idempotent
            self.assertEqual(before, target.read_bytes())
            import contextlib, io
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                scope['hint']([(111, True, 0), (222, False, 5)])
            self.assertIn('PID 222', out.getvalue())
            self.assertIn('错误码 5', out.getvalue())
            # 只验证合成的权限结果格式，多个失败项的 PID 和错误码必须一一对应。
            multiple = io.StringIO()
            with contextlib.redirect_stdout(multiple):
                scope['hint']([(111, False, 5), (222, True, 0), (333, False, 87)])
            self.assertIn('PID 111, 333', multiple.getvalue())
            self.assertIn('错误码 5, 87', multiple.getvalue())
            self.assertNotIn('222', multiple.getvalue())
            clean = io.StringIO()
            with contextlib.redirect_stdout(clean):
                scope['hint']([])
                scope['hint']([(111, True, 0)])
            self.assertEqual(clean.getvalue(), '')

    def test_unknown_key_hint_layout_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / 'runtime/python/Lib/site-packages/wechatauto'; pkg.mkdir(parents=True)
            (pkg / 'uia_driver.py').write_text(DRIVER, encoding='utf-8')
            (pkg / 'accessibility.py').write_text(ACCESS, encoding='utf-8')
            (pkg / 'db.py').write_text('def something_else():\n    return 1\n', encoding='utf-8')
            with self.assertRaises(RuntimeError): mod.prepare(tmp)

if __name__ == '__main__':
    unittest.main(verbosity=2)
