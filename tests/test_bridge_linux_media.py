import tempfile
import unittest
from pathlib import Path

from bridge_linux.media import MediaError, media_readback_matches, validate_media_file


class LinuxMediaTests(unittest.TestCase):
    def test_image_validation_uses_absolute_regular_file(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-media-"))
        image = root / "image.png"
        image.write_bytes(b"\x89PNG\r\n\x1a\n")
        value = validate_media_file(image)
        self.assertEqual(value.mime, "image/png")
        self.assertEqual(value.kind, "image")

    def test_relative_and_symlink_paths_are_rejected(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-media-"))
        image = root / "image.png"
        image.write_bytes(b"x")
        with self.assertRaises(MediaError):
            validate_media_file("image.png")
        link = root / "link.png"
        try:
            link.symlink_to(image)
        except OSError:
            self.skipTest("symlink creation unavailable")
        with self.assertRaises(MediaError):
            validate_media_file(link)

    def test_media_readback_is_type_specific(self):
        self.assertTrue(media_readback_matches({"type": "图片"}, kind="image"))
        self.assertFalse(media_readback_matches({"type": "语音"}, kind="image"))

    def test_audio_validation_is_distinct_from_images(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-media-"))
        audio = root / "voice.wav"
        audio.write_bytes(b"RIFF")
        value = validate_media_file(audio, kind="voice")
        self.assertEqual(value.mime, "audio/wav")
        with self.assertRaises(MediaError):
            validate_media_file(audio, kind="image")


if __name__ == "__main__":
    unittest.main()
