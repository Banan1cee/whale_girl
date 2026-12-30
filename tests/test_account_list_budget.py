"""账号列表的昵称只用临时目录和假数据源，不导入真实桥接或微信。"""
import ast
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'bridge'))


class AccountListTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory(prefix='account-list-')))
        self.db = self.home / 'fixture-db'
        self.cache = self.home / 'custom-data' / 'accounts.json'
        self.cache.parent.mkdir()
        self.names = ['first', 'chosen_1234']
        for index, name in enumerate(self.names):
            path = self.db / name / 'db_storage' / 'fixture.db'
            path.parent.mkdir(parents=True)
            path.touch()
            os.utime(path, (100 - index, 100 - index))
        self.called = []
        self.source = SimpleNamespace(WeChatDB=self.lookup)
        self.enterContext(patch.dict(sys.modules, {'wechatauto': self.source}))
        self.scope = {
            'ACCOUNTS_PATH': str(self.cache),
            'ROOT': str(self.home), 'os': os, 'time': time, 'threading': threading, 'json': json,
            'ACCOUNT_WANTED': 'chosen', 'find_account_dirs': lambda _: self.names,
            'resolve_db_dir': lambda: str(self.db), 'account_wxid': lambda n: n.split('_')[0],
            'print': Mock(), 'log': Mock(), 'safe_id': str, 'safe_name': str, 'safe_path': str,
        }
        path = ROOT / 'bridge' / 'engine.py'
        tree = ast.parse(path.read_text(encoding='utf-8-sig'))
        functions = [n for n in tree.body if isinstance(n, ast.FunctionDef)
                     and n.name in ('list_accounts_cli', 'write_accounts_cache', '_fill_account_nicknames')]
        exec(compile(ast.Module(functions, []), str(path), 'exec'), self.scope)

    def lookup(self, db_dir, account):
        self.called.append(account)
        return SimpleNamespace(account=account, get_self_info=lambda: {'nick_name': 'nick-' + account})

    def snapshot(self):
        return json.loads(self.cache.read_text(encoding='utf-8'))['accounts']

    def seed_cache(self, root):
        self.cache.write_text(json.dumps({
            'dbDir': str(root), 'accounts': [{'account': 'first', 'nick': 'cached-first'},
                                            {'account': 'removed', 'nick': 'removed-name'}],
        }), encoding='utf-8')

    def test_cli_prioritizes_selected_directory_and_short_id_without_changing_display_order(self):
        for wanted in ('chosen_1234', 'chosen'):
            with self.subTest(wanted=wanted):
                self.called.clear()
                self.scope['ACCOUNT_WANTED'] = wanted
                self.assertEqual(self.scope['list_accounts_cli'](), 0)
                self.assertEqual(self.called, ['chosen_1234', 'first'])
                self.assertEqual([r['account'] for r in self.snapshot()], self.names)
                self.assertEqual(self.snapshot()[1]['nick'], 'nick-chosen_1234')

    def test_only_same_root_exact_directory_cache_survives_unavailable_nickname(self):
        self.source.WeChatDB = Mock(side_effect=RuntimeError('temporarily unavailable'))
        for root, expected in [(self.db, 'cached-first'), (self.home / 'another-db', '')]:
            with self.subTest(root=root):
                self.seed_cache(root)
                self.assertEqual(self.scope['list_accounts_cli'](), 0)
                self.assertEqual([r['account'] for r in self.snapshot()], self.names)
                self.assertEqual(self.snapshot()[0]['nick'], expected)
                self.assertEqual(self.snapshot()[1]['nick'], '')

    def test_cache_writer_does_not_wait_for_hung_nickname_or_accept_late_result(self):
        self.seed_cache(self.db)
        entered, release, finished = threading.Event(), threading.Event(), threading.Event()
        def slow_lookup(db_dir, account):
            self.called.append(account)
            entered.set()
            release.wait(2)
            finished.set()
            return SimpleNamespace(account=account, get_self_info=lambda: {'nick_name': 'late'})
        self.source.WeChatDB = slow_lookup
        try:
            self.assertTrue(self.scope['write_accounts_cache'](
                str(self.db), account='chosen_1234', nick='known', deadline_sec=0.2))
            self.assertTrue(entered.is_set())
            self.assertFalse(finished.is_set())
            self.assertEqual(self.called, ['first'])
            self.assertEqual([r['nick'] for r in self.snapshot()], ['cached-first', 'known'])
        finally:
            release.set()
        self.assertTrue(finished.wait(1))
        self.assertEqual([r['nick'] for r in self.snapshot()], ['cached-first', 'known'])

    def test_worker_start_failure_keeps_directory_list_and_cached_display(self):
        self.seed_cache(self.db)
        with patch.object(threading.Thread, 'start', side_effect=RuntimeError('no worker')):
            self.assertEqual(self.scope['list_accounts_cli'](), 0)
        self.assertEqual([r['nick'] for r in self.snapshot()], ['cached-first', ''])
        self.assertEqual(self.called, [])

    def test_account_change_while_reading_cannot_publish_another_nickname(self):
        def switched(db_dir, account):
            probe = SimpleNamespace(account=account)
            def read():
                probe.account = 'other'
                return {'nick_name': 'other-name'}
            probe.get_self_info = read
            return probe
        self.source.WeChatDB = switched
        self.assertEqual(self.scope['list_accounts_cli'](), 0)
        self.assertEqual([r['nick'] for r in self.snapshot()], ['', ''])

    def test_wrong_account_nickname_and_late_data_are_never_adopted(self):
        self.source.WeChatDB = lambda **_: SimpleNamespace(
            account='other', get_self_info=lambda: {'nick_name': 'wrong'})
        self.assertTrue(self.scope['write_accounts_cache'](str(self.db), account='chosen_1234'))
        self.assertEqual([row['nick'] for row in self.snapshot()], ['', ''])

    def test_expired_account_list_does_not_start_more_reads(self):
        self.assertTrue(self.scope['write_accounts_cache'](str(self.db), deadline_sec=0))
        self.assertEqual(self.called, [])
        self.assertEqual([row['account'] for row in self.snapshot()], self.names)


if __name__ == '__main__':
    unittest.main()
