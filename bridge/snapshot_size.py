"""只修正上游慢路径合并时被物理填充撑大的 SQLite 临时快照。"""
from contextlib import closing
from pathlib import Path
import sqlite3


_PAGE = 4096
_FRAME = 24 + _PAGE


def _valid_pages(header):
    # SQLite 文件格式 1.3.7：变更计数和 version-valid-for 不同，页头页数就不可信。
    if (len(header) != 100 or header[:16] != b'SQLite format 3\0'
            or int.from_bytes(header[16:18], 'big') != _PAGE or header[24:28] != header[92:96]):
        return 0
    return int.from_bytes(header[28:32], 'big')


def _stamp(path):
    stat = path.stat()
    return stat.st_ino, stat.st_size, stat.st_mtime_ns


def _committed_pages(wal, last):
    # 上游返回的是合并截止帧的序号（从 1 开始），文件尾可能还有未提交帧。
    if last < 1:
        raise ValueError('snapshot_missing_commit')
    with wal.open('rb') as stream:
        header = stream.read(32)
        stream.seek(32 + (last - 1) * _FRAME)
        frame = stream.read(24)
    if (len(header) != 32 or len(frame) != 24 or header[16:24] != frame[8:16]
            or int.from_bytes(header[8:12], 'big') != _PAGE):
        raise ValueError('snapshot_wal_mismatch')
    return int.from_bytes(frame[4:8], 'big')


class SnapshotSizeMixin:
    def _merge_wal(self, dst, wal_path, key, from_frame):
        # 仅拦截缓存目录内的独立临时副本，不触碰原库、正式缓存和 shm 快路径。
        copy, wal = Path(dst), Path(wal_path)
        if (not copy.name.endswith('.tmp.wal') or copy.resolve().parent != Path(self.workdir).resolve()
                or copy.is_symlink() or copy.stat().st_nlink != 1 or copy.samefile(wal)):
            raise ValueError('snapshot_not_private_copy')
        with copy.open('rb') as stream:
            pages = _valid_pages(stream.read(100))
        size = copy.stat().st_size
        if not pages or pages * _PAGE >= size or size % _PAGE or from_frame:
            return super()._merge_wal(dst, wal_path, key, from_frame)

        before = _stamp(wal)
        last = super()._merge_wal(dst, wal_path, key, from_frame)
        committed = _committed_pages(wal, last)
        size = copy.stat().st_size
        if (before != _stamp(wal) or not committed or committed * _PAGE > size
                or 32 + last * _FRAME > before[1]):
            raise ValueError('snapshot_commit_changed')
        # 不能直接按旧页头裁剪，最后一次提交可能包含扩容或缩容。
        with copy.open('r+b') as stream:
            if _valid_pages(stream.read(100)) != size // _PAGE:
                raise ValueError('snapshot_header_changed')
            stream.seek(28)
            stream.write(committed.to_bytes(4, 'big'))
            stream.truncate(committed * _PAGE)
        # 不接受带有未使用页等错误的裁剪结果。抛错交回上游重新复制、重试或回退。
        with closing(sqlite3.connect(copy.resolve().as_uri() + '?immutable=1', uri=True)) as conn:
            if conn.execute('PRAGMA quick_check(1)').fetchone() != ('ok',):
                raise ValueError('snapshot_corrupt')
        return last
