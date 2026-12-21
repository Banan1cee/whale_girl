# -*- coding: utf-8 -*-
"""psutil 的 open_files 在个别微信句柄上不返回，不能让它拖死桥接。

2026-12-21 现场：桥接启动线程停在 threading.Thread.start 等新线程拿 GIL，
心跳线程停在 psutil.Process(pid).open_files()，bridge-ready.json 永远不刷新。
这里锁住：查询走子进程、带超时，超时就当查不到（返回 None），不阻塞调用方。
"""
import json
import os
import subprocess
import sys
import types
import unittest
from unittest.mock import patch

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, 'bridge'))

# account_mixin 顶部是 `import engine as G`，engine 会拉起整条运行时；单元测试只用到
# G.os / G.json，所以先塞一个最小替身，用完还原（避免污染后面的 bridge_ast）。
_prev_engine = sys.modules.get('engine')
if _prev_engine is None:
    _stub = types.ModuleType('engine')
    _stub.os = os
    _stub.json = json
    _stub.ROOT = ROOT
    sys.modules['engine'] = _stub

import account_mixin  # noqa: E402
import proc_files  # noqa: E402

if _prev_engine is None:
    sys.modules.pop('engine', None)
else:
    sys.modules['engine'] = _prev_engine


class _FakeDB:
    def __init__(self, account_dir):
        self.account_dir = account_dir


class _FakeBot(account_mixin.AccountMixin):
    def __init__(self, account_dir):
        self.db = _FakeDB(account_dir)


class OpenFilesQueryTest(unittest.TestCase):
    def test_timeout_returns_none_instead_of_blocking(self):
        with patch.object(proc_files.subprocess, 'run',
                          side_effect=subprocess.TimeoutExpired(['python'], 3)):
            self.assertIsNone(proc_files.open_files(1234))

    def test_timeout_is_passed_to_subprocess(self):
        done = subprocess.CompletedProcess(['python'], 0, stdout='[]', stderr='')
        with patch.object(proc_files.subprocess, 'run', return_value=done) as run:
            proc_files.open_files(1234, timeout=2.5)
        self.assertEqual(run.call_args.kwargs['timeout'], 2.5)

    def test_paths_are_parsed(self):
        done = subprocess.CompletedProcess(['python'], 0, stdout='["C:\\\\wx\\\\db"]', stderr='')
        with patch.object(proc_files.subprocess, 'run', return_value=done):
            self.assertEqual(proc_files.open_files(1234), ['C:\\wx\\db'])

    def test_failed_probe_returns_none(self):
        done = subprocess.CompletedProcess(['python'], 1, stdout='', stderr='boom')
        with patch.object(proc_files.subprocess, 'run', return_value=done):
            self.assertIsNone(proc_files.open_files(1234))


class WindowAccountMatchTest(unittest.TestCase):
    def test_timeout_means_unknown_account(self):
        bot = _FakeBot('wxid_aaa_1234')
        with patch.object(proc_files, 'open_files', return_value=None):
            self.assertIsNone(bot._window_account_matches(4321))

    def test_owner_of_the_account_database_matches(self):
        account_dir = os.path.join('root', 'xwechat_files', 'wxid_aaa_1234')
        db = os.path.join(account_dir, 'db_storage', 'message', 'message_0.db')
        bot = _FakeBot(account_dir)
        with patch.object(proc_files, 'open_files', return_value=[db]):
            self.assertTrue(bot._window_account_matches(4321))

    def test_another_account_does_not_match(self):
        account_dir = os.path.join('root', 'xwechat_files', 'wxid_aaa_1234')
        other = os.path.join('root', 'xwechat_files', 'wxid_bbb_5678',
                             'db_storage', 'message', 'message_0.db')
        bot = _FakeBot(account_dir)
        with patch.object(proc_files, 'open_files', return_value=[other]):
            self.assertFalse(bot._window_account_matches(4321))


if __name__ == '__main__':
    unittest.main()
