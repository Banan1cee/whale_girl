"""真实 SQLite 主库和提交帧，全部在临时目录中生成，不读取微信文件。"""
import os
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))

from snapshot_size import SnapshotSizeMixin, _valid_pages

PAGE = 4096


class PlainMerge:
    """模拟上游慢路径最后一步，已提交的普通 SQLite 页按原样写入，页头取物理大小。"""

    def _merge_wal(self, dst, wal_path, key, from_frame):
        wal = Path(wal_path).read_bytes()
        end = 0
        with open(dst, 'r+b') as out:
            for offset in range(32, len(wal), PAGE + 24):
                frame = wal[offset:offset + PAGE + 24]
                pgno = int.from_bytes(frame[:4], 'big')
                out.seek((pgno - 1) * PAGE)
                out.write(frame[24:])
                end += 1
            size = out.seek(0, os.SEEK_END)
            out.seek(28)
            out.write((size // PAGE).to_bytes(4, 'big'))
        return end


class Snapshot(SnapshotSizeMixin, PlainMerge):
    pass


class SnapshotSizeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.src = self.root / 'fixture.db'
        self.wal = self.root / 'fixture.db-wal'
        self.work = self.root / 'cache'
        self.work.mkdir()
        self.dst = self.work / 'copy.tmp.wal'
        self.db = sqlite3.connect(self.src)
        self.addCleanup(self.db.close)
        self.db.execute('pragma page_size=4096')
        self.db.execute('pragma journal_mode=wal')
        self.db.execute('pragma wal_autocheckpoint=0')
        self.db.execute('create table events (n integer, data blob)')
        self.db.execute('insert into events values(1, zeroblob(30))')
        self.checkpoint()
        self.merger = Snapshot()
        self.merger.workdir = self.work

    def checkpoint(self):
        self.db.commit()
        self.db.execute('pragma wal_checkpoint(truncate)').fetchone()

    def merge(self, padding=40):
        base = self.src.read_bytes()
        self.dst.write_bytes(base + b'\xad' * PAGE * padding)
        original = self.wal.read_bytes()
        count = self.merger._merge_wal(self.dst, self.wal, None, 0)
        self.assertEqual(self.src.read_bytes(), base)
        self.assertEqual(self.wal.read_bytes(), original)
        self.assertEqual(count, (len(original) - 32) // (PAGE + 24))
        self.assertEqual(self.dst.stat().st_size, self.db.execute('pragma page_count').fetchone()[0] * PAGE)
        conn = sqlite3.connect(self.dst.as_uri() + '?immutable=1', uri=True)
        self.addCleanup(conn.close)
        self.assertEqual(conn.execute('pragma quick_check').fetchall(), [('ok',)])
        query = 'select n,length(data) from events order by n'
        self.assertEqual(conn.execute(query).fetchall(), self.db.execute(query).fetchall())

    def test_padded_copy_includes_recent_row(self):
        self.db.execute('insert into events values(2, zeroblob(80))')
        self.db.commit()
        self.merge()

    def test_committed_growth_is_not_cut_back_to_the_old_header(self):
        self.db.execute('insert into events values(3, zeroblob(20000))')
        self.db.commit()
        self.merge()

    def test_vacuum_can_shrink_a_padded_snapshot(self):
        self.db.execute('insert into events values(4, zeroblob(30000))')
        self.checkpoint()
        self.db.execute('delete from events where n=4')
        self.db.commit()
        self.db.execute('vacuum')
        self.merge()

    def test_unpadded_database_unchanged(self):
        self.db.execute('insert into events values(5, zeroblob(10))')
        self.db.commit()
        self.merge(0)

    def test_stale_header_and_incomplete_page_are_not_size_evidence(self):
        header = bytearray(self.src.read_bytes()[:100])
        self.assertGreater(_valid_pages(header), 0)
        self.assertEqual(_valid_pages(header[:-1]), 0)
        header[92] ^= 1
        self.assertEqual(_valid_pages(header), 0)

    def test_original_and_cached_database_are_never_a_merge_target(self):
        for candidate in [self.src, self.work / 'normal.db', self.root / 'other.tmp.wal']:
            with self.assertRaisesRegex(ValueError, 'private_copy'):
                self.merger._merge_wal(candidate, self.wal, None, 0)

    def test_no_commit_or_changed_or_impossible_size_is_rejected(self):
        self.db.execute('insert into events values(2, zeroblob(10))')
        self.db.commit()
        for pages in [0, 999999]:
            with patch('snapshot_size._committed_pages', return_value=pages), \
                    self.assertRaisesRegex(ValueError, 'commit_changed'):
                self.merge()
        with patch('snapshot_size._stamp', side_effect=[(1, 10000, 1), (1, 10000, 2)]), \
                self.assertRaisesRegex(ValueError, 'commit_changed'):
            self.merge()

    def test_corrupt_result_cannot_be_promoted(self):
        self.db.execute('insert into events values(2, zeroblob(10))')
        self.db.commit()
        with patch('snapshot_size._committed_pages', return_value=1), \
                self.assertRaises((ValueError, sqlite3.DatabaseError)):
            self.merge()
