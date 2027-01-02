"""Normalize only known portable-runtime regressions in a STAGED release.

Never invokes UIA, reads processes, or touches a logged-in WeChat. The caller
passes the staging app root; patching is byte-level, idempotent and syntax checked.
"""
import ast
from pathlib import Path
import sys


def prepare(root):
    package = Path(root) / 'runtime' / 'python' / 'Lib' / 'site-packages' / 'wechatauto'
    driver = package / 'uia_driver.py'
    access = package / 'accessibility.py'
    if not driver.is_file() or not access.is_file():
        raise RuntimeError('portable wechatauto sources are missing')
    # 上游已提供静态搜索入口和当前进程的精确模块匹配，只校验，不在暂存目录重写。
    text = driver.read_text(encoding='utf-8')
    ast.parse(text)
    search = '    @staticmethod\n    def _search_button(win):'
    if text.count(search) != 1 or '    @staticmethod\n' + search in text:
        raise RuntimeError('unknown _search_button layout; do not guess a runtime patch')

    text = access.read_text(encoding='utf-8')
    ast.parse(text)
    if ('_find_main_weixin_pid' in text
            or 'for base, size, name, path in cls._process_modules(pid) or ():\n'
               '            if name.lower() == "weixin.dll":' not in text):
        raise RuntimeError('unknown Weixin.dll lookup; check process and module selection')

    database = package / 'db.py'
    if not database.is_file():
        return []
    # 上游提示把 PID 当作三元组解包。只在三处旧写法都匹配时修复，避免覆盖新实现。
    text = database.read_bytes().decode('utf-8')
    replacements = (
        ('blocked = [p for p, ok, err in perms if not ok]',
         'blocked = [(p, err) for p, ok, err in perms if not ok]'),
        ('for p, _, _ in blocked', 'for p, _ in blocked'),
        ('for _, _, e in blocked', 'for _, e in blocked'),
    )
    if all(text.count(new) == 1 and old not in text for old, new in replacements):
        ast.parse(text)
        return []
    if not all(text.count(old) == 1 and new not in text for old, new in replacements):
        raise RuntimeError('unknown key-failure hint layout; do not guess a runtime patch')
    for old, new in replacements:
        text = text.replace(old, new)
    ast.parse(text)
    database.write_bytes(text.encode('utf-8'))
    return [database]


if __name__ == '__main__':
    for file in prepare(sys.argv[1]):
        print('patched staged runtime source:', file.name)
