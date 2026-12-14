import os
import subprocess
import sys
import unittest
from unittest import mock

from bridge_linux import db


class ManagedReaderTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == 'linux', 'Linux descriptor validation')
    def test_malformed_descriptor_is_reported_as_reader_failure(self):
        with mock.patch.dict(os.environ, {'WHALE_WECHAT_MEMORY_FD': 'invalid', 'WHALE_WECHAT_MEMORY_PID': '123'}), \
             mock.patch.object(db, 'db_page_map', return_value={'fixture.db': bytes(db.PAGE_SZ)}), \
             mock.patch.object(db, '_readable_regions', return_value=[]):
            with self.assertRaises(RuntimeError):
                db.scan_process_memory(123, object())

    @unittest.skipUnless(sys.platform == 'linux', 'Linux read-only descriptor integration')
    def test_parent_can_pass_read_only_memory_to_sibling_reader(self):
        child = subprocess.Popen(['/bin/cat'], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
        try:
            descriptor = os.open(f'/proc/{child.pid}/mem', os.O_RDONLY)
            try:
                result = subprocess.run([sys.executable, '-c',
                    'import os,sys; os.fstat(int(sys.argv[1]))',
                    str(descriptor)], pass_fds=(descriptor,), capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stderr)
            finally:
                os.close(descriptor)
        finally:
            child.stdin.close()
            child.wait(timeout=5)

    @unittest.skipUnless(sys.platform == 'linux', 'Linux descriptor flags')
    def test_scanner_duplicates_verified_read_only_descriptor(self):
        import fcntl
        with mock.patch.dict(os.environ, {'WHALE_WECHAT_MEMORY_FD': '8', 'WHALE_WECHAT_MEMORY_PID': '123'}), \
             mock.patch.object(db, 'db_page_map', return_value={'fixture.db': bytes(db.PAGE_SZ)}), \
             mock.patch.object(db, '_readable_regions', return_value=[]), \
             mock.patch.object(db.os, 'readlink', return_value='/proc/123/mem'), \
             mock.patch.object(fcntl, 'fcntl', return_value=os.O_RDONLY), \
             mock.patch.object(db.os, 'dup', return_value=9) as duplicate, \
             mock.patch.object(db.os, 'open') as opened, mock.patch.object(db.os, 'close') as closed:
            db.scan_process_memory(123, object())
        duplicate.assert_called_once_with(8)
        opened.assert_not_called()
        closed.assert_called_once_with(9)

    @unittest.skipUnless(sys.platform == 'linux', 'Linux descriptor flags')
    def test_scanner_refuses_writeable_or_unrelated_descriptor(self):
        import fcntl
        for target, flags in [('/proc/123/mem', os.O_RDWR), ('/tmp/unrelated', os.O_RDONLY)]:
            with self.subTest(target=target, flags=flags), \
                 mock.patch.dict(os.environ, {'WHALE_WECHAT_MEMORY_FD': '8', 'WHALE_WECHAT_MEMORY_PID': '123'}), \
                 mock.patch.object(db, 'db_page_map', return_value={'fixture.db': bytes(db.PAGE_SZ)}), \
                 mock.patch.object(db, '_readable_regions', return_value=[]), \
                 mock.patch.object(db.os, 'readlink', return_value=target), \
                 mock.patch.object(fcntl, 'fcntl', return_value=flags), \
                 mock.patch.object(db.os, 'dup') as duplicate:
                with self.assertRaises(RuntimeError):
                    db.scan_process_memory(123, object())
                duplicate.assert_not_called()
