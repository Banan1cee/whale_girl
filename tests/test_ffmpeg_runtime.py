import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
from ffmpeg_runtime import configure_ffmpeg, find_ffmpeg


class FfmpegRuntimeTests(unittest.TestCase):
    def test_bundled_binary_wins_over_path_and_explicit_override(self):
        with tempfile.TemporaryDirectory() as root:
            exe = Path(root) / 'runtime/ffmpeg/bin/ffmpeg.exe'
            exe.parent.mkdir(parents=True)
            exe.touch()
            override = Path(root) / 'other' / 'ffmpeg.exe'
            override.parent.mkdir()
            override.touch()
            with patch.dict(os.environ, {'PATH': str(override.parent),
                                         'IMAGEIO_FFMPEG_EXE': str(override)}), \
                    patch('ffmpeg_runtime.shutil.which', return_value=str(override)):
                self.assertEqual(configure_ffmpeg(root), str(exe))
                self.assertEqual(os.environ['IMAGEIO_FFMPEG_EXE'], str(exe))
                self.assertEqual(os.environ['PATH'].split(os.pathsep)[0], str(exe.parent))

    def test_imageio_wheel_is_not_a_search_fallback(self):
        with tempfile.TemporaryDirectory() as root:
            legacy = (Path(root) / 'runtime/python/Lib/site-packages/imageio_ffmpeg/binaries'
                      / 'ffmpeg-win-x86_64-v9.0.2.exe')
            legacy.parent.mkdir(parents=True)
            legacy.touch()
            with patch('ffmpeg_runtime.shutil.which', return_value=None), \
                    patch.object(Path, 'is_file', return_value=False), \
                    patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': ''}):
                self.assertIsNone(find_ffmpeg(root))

    def test_runtime_source_has_no_imageio_package_lookup(self):
        source = Path(__file__).resolve().parents[1].joinpath('bridge/ffmpeg_runtime.py').read_text(encoding='utf-8')
        self.assertNotIn('from imageio_ffmpeg', source)
        self.assertNotIn('imageio_ffmpeg/binaries', source)
        self.assertNotIn('ffmpeg-win-x86_64-', source)


if __name__ == '__main__':
    unittest.main()
