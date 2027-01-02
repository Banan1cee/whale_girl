"""只传合成图片，父进程不应加载 WinRT 或把截图写入临时文件。"""
import subprocess
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
from moments_ocr import MomentsOCR, MomentsOCRError


class IsolatedOCRTests(unittest.TestCase):
    def test_runtime_word_collection_needs_nonnegative_indices(self):
        from moments_ocr_cli import _line_boxes

        class Words:
            def __getitem__(self, index):
                if index < 0:
                    raise OSError('negative WinRT vector index')
                return [SimpleNamespace(text='张：', bounding_rect=SimpleNamespace(x=10, y=5, width=20, height=14)),
                        SimpleNamespace(text='7', bounding_rect=SimpleNamespace(x=34, y=7, width=6, height=11))][index]

        self.assertEqual(_line_boxes([SimpleNamespace(text='张 ： 7', words=Words())]),
                         [dict(text='张：7', x=10, y=5, w=30, h=14, last=[1, 34, 7, 6, 11])])

    def setUp(self):
        self.param = SimpleNamespace(ENABLE_OCR=True)
        modules = patch.dict(sys.modules, {'wechatauto.param': SimpleNamespace(WxParam=self.param)})
        modules.start()
        self.addCleanup(modules.stop)
        self.image = Image.new('RGB', (160, 64), 'white')

    @patch('subprocess.run')
    def test_child_receives_only_memory_png(self, run):
        run.return_value = SimpleNamespace(returncode=0, stdout=b'[{"text":"ok","x":2,"y":3,"w":50,"h":20}]')
        self.assertEqual(MomentsOCR.recognize(self.image), [('ok', 2, 3, 50, 20)])
        args, opts = run.call_args
        self.assertEqual(args[0][0], sys.executable)
        self.assertIn('--png', args[0])
        self.assertTrue(opts['input'].startswith(b'\x89PNG'))
        self.assertLessEqual(opts['timeout'], 30)
        self.assertIs(opts['stderr'], subprocess.DEVNULL)

    @patch('subprocess.run')
    def test_comment_only_requests_a_checked_final_word_box(self, run):
        line = b'[{"text":"Ab:1","x":20,"y":3,"w":110,"h":16,"last":[1,125,6,4,11]}]'
        run.return_value = SimpleNamespace(returncode=0, stdout=line)
        self.assertEqual(MomentsOCR.recognize(self.image), [('Ab:1', 20, 3, 110, 16)])
        self.assertEqual(MomentsOCR.recognize(self.image, last_word=True),
                         [('Ab:1', 20, 3, 110, 16, (1, 125, 6, 4, 11))])
        run.return_value.stdout = line.replace(b'125', b'129')
        with self.assertRaises(MomentsOCRError):
            MomentsOCR.recognize(self.image, last_word=True)

    @patch('subprocess.run')
    def test_disabled_never_starts_worker(self, run):
        self.param.ENABLE_OCR = False
        self.assertEqual(MomentsOCR.recognize(self.image), [])
        run.assert_not_called()

    @patch('subprocess.run')
    def test_timeout_corrupt_and_invalid_rects_do_not_look_like_empty_recognition(self, run):
        run.side_effect = [subprocess.TimeoutExpired('ocr', 1),
                           SimpleNamespace(returncode=1, stdout=b'[]'),
                           SimpleNamespace(returncode=0, stdout=b'invalid'),
                           SimpleNamespace(returncode=0, stdout=b'[{"text":"bad","x":-1,"y":0,"w":1,"h":1}]')]
        for _ in range(4):
            with self.assertRaises(MomentsOCRError):
                MomentsOCR.recognize(self.image, timeout=1)
            self.assertEqual(run.call_args.kwargs['timeout'], 1)
