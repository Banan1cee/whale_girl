import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import wechat_db


class CustomDirectoryDiscoveryTests(unittest.TestCase):
    def test_custom_folder_recovers_when_process_file_scan_is_unavailable(self):
        with tempfile.TemporaryDirectory() as tmp:
            drive = Path(tmp) / 'drive'
            root = drive / 'custom-files' / 'xwechat_files'
            (root / 'test-account' / 'db_storage').mkdir(parents=True)
            config = Path(tmp) / 'config.json'
            config.write_text(json.dumps({'wechat': {'dbDir': ''}}), encoding='utf-8')
            process = SimpleNamespace(info={'name': 'Weixin.exe'}, open_files=lambda: (_ for _ in ()).throw(PermissionError()))
            with patch.dict(sys.modules, {'psutil': SimpleNamespace(process_iter=lambda *_: [process])}), \
                    patch.object(wechat_db, 'iter_drive_roots', return_value=[str(drive)]):
                actual = wechat_db.resolve_db_dir(config_path=str(config))
            self.assertEqual(actual, str(root))
            self.assertEqual(wechat_db.find_account_dirs(actual), ['test-account'])

    def test_manual_directory_keeps_priority(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'manual'
            (root / 'test-account' / 'db_storage').mkdir(parents=True)
            config = Path(tmp) / 'config.json'
            config.write_text(json.dumps({'wechat': {'dbDir': str(root)}}), encoding='utf-8')
            self.assertEqual(wechat_db.resolve_db_dir(config_path=str(config), roots=[]), str(root))

    def resolve(self, drive, wanted='', paths=(), manual=''):
        config = drive.parent / 'config.json'
        config.write_text(json.dumps({'wechat': {'account': wanted, 'dbDir': manual}}), encoding='utf-8')
        process = SimpleNamespace(info={'name': 'Weixin.exe'}, pid=101)
        with patch.dict(sys.modules, {'psutil': SimpleNamespace(process_iter=lambda *_: [process])}), \
                patch.object(wechat_db.proc_files.ProbeBudget, 'query', return_value=paths):
            return wechat_db.resolve_db_dir(config_path=config, roots=[str(drive)])

    def test_pinned_account_outranks_old_directory_and_unrelated_process(self):
        with tempfile.TemporaryDirectory() as tmp:
            drive = Path(tmp) / 'drive'
            old = drive / 'xwechat_files'
            current = drive / '软件' / '聊天' / 'xwechat_files'
            (old / 'old' / 'db_storage').mkdir(parents=True)
            (current / 'chosen_1234' / 'db_storage').mkdir(parents=True)
            paths = [str(old / 'old' / 'db_storage' / 'open.db')]
            for wanted in ('chosen', 'chosen_1234'):
                self.assertEqual(self.resolve(drive, wanted, paths), str(current))
            self.assertEqual(self.resolve(drive, 'chosen', paths, str(old)), str(old))
            self.assertEqual(self.resolve(drive, paths=paths), str(old))

    def test_bounded_second_level_and_no_arbitrary_recursion(self):
        with tempfile.TemporaryDirectory() as tmp:
            drive = Path(tmp) / 'drive'
            base = drive / '软件' / '聊天'
            (base / 'deeper' / 'xwechat_files' / 'other' / 'db_storage').mkdir(parents=True)
            self.assertEqual(self.resolve(drive), '')
            current = base / 'xwechat_files'
            (current / 'sample' / 'db_storage').mkdir(parents=True)
            self.assertEqual(self.resolve(drive), str(current))
            with patch.object(wechat_db, 'DEEP_SCAN_LIMIT', 0):
                self.assertEqual(self.resolve(drive), '')

    def test_alternate_root_names_are_candidates_too(self):
        with tempfile.TemporaryDirectory() as tmp:
            drive = Path(tmp) / 'drive'
            (drive / 'xwechat_files' / 'old' / 'db_storage').mkdir(parents=True)
            current = drive / 'WeChat Files'
            (current / 'chosen' / 'db_storage').mkdir(parents=True)
            self.assertEqual(self.resolve(drive, 'chosen'), str(current))
