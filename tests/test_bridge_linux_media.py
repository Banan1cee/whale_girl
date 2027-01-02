import shutil
import subprocess
import tempfile
import unittest
import wave
from unittest import mock
from pathlib import Path

from bridge_linux.media import (MediaError, ImageClipboardSender, VoicePressSender,
                                media_readback_matches, validate_media_file)
from bridge_linux.runtime_control import ControlLease, ControlError


class LinuxMediaTests(unittest.TestCase):
    def test_voice_playback_failure_cancels_recorder_and_restores_source(self):
        self._record_failure(OSError('playback failed'), [True] * 8, OSError)

    def test_recording_is_cancelled_when_stream_changes_during_playback(self):
        player = mock.Mock()
        player.wait.side_effect = [subprocess.TimeoutExpired('playback', .25), None]
        player.returncode = 0
        player.poll.return_value = None
        self._record_failure(player, [True, True, False, True], MediaError)
        player.terminate.assert_called_once()

    def test_busy_audio_fails_before_changing_default_or_clicking(self):
        self._record_failure(None, [], MediaError, busy=True)

    def test_user_selected_new_microphone_is_not_overwritten_on_failure(self):
        self._record_failure(OSError('playback failed'), [True] * 8, OSError, override=True)

    def _record_failure(self, player, checks, error, *, busy=False, override=False):
        client = mock.Mock()
        client.control = None
        nodes = mock.Mock()
        nodes.application.get_process_id.return_value = 123
        sender = VoicePressSender(client)
        calls = []
        def run(argv, **kwargs):
            calls.append(argv)
            if argv[1] == 'get-default-source':
                switched = next((a[2] for a in calls if a[1] == 'set-default-source'), None)
                return mock.Mock(returncode=0, stdout=('new-source' if override and switched else switched or 'old-source') + '\n')
            if argv[-1] == 'source-outputs':
                return mock.Mock(returncode=0, stdout='[{"source":1}]' if busy else '[]')
            return mock.Mock(returncode=0, stdout='42\n')
        with mock.patch('bridge_linux.media.validate_media_file'), \
             mock.patch.object(sender, '_require', side_effect=lambda value:value), \
             mock.patch.object(sender, '_duration', return_value=1), \
             mock.patch.object(sender, '_voice_button', return_value=(nodes, mock.Mock())), \
             mock.patch('bridge_linux.media._clear', return_value=True), \
             mock.patch('bridge_linux.media.X11WindowController', autospec=True), \
             mock.patch('bridge_linux.atspi._bounds', return_value=(1,2,30,20)), \
             mock.patch('bridge_linux.media.map_atspi_bounds', return_value=(1,2,30,20)), \
             mock.patch('bridge_linux.media.time.sleep'), \
             mock.patch.object(sender, '_recorder', return_value=(nodes.application,(0,0,800,600),{'cancel':mock.Mock()})), \
             mock.patch.object(sender, '_capture_ready', side_effect=checks), \
             mock.patch('bridge_linux.media._mouse_click', return_value=True) as click, \
             mock.patch('bridge_linux.media.subprocess.run', side_effect=run), \
             mock.patch('bridge_linux.media.subprocess.Popen', side_effect=[player]) as popen:
            with self.assertRaises(error):
                sender.send('/fixture.wav', 'Target')
            if busy:
                click.assert_not_called()
                popen.assert_not_called()
                self.assertFalse(any(a[1] == 'set-default-source' for a in calls))
                return
        self.assertEqual(click.call_count, 2)
        self.assertEqual(['pactl', 'set-default-source', 'old-source'] in calls, not override)
        self.assertIn(['pactl', 'unload-module', '42'], calls)

    def test_voice_duration_reads_local_wav_with_system_ffprobe(self):
        ffprobe = shutil.which("ffprobe")
        if not ffprobe:
            self.skipTest("system ffprobe is required")
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "voice.wav"
            with wave.open(str(path), "wb") as output:
                output.setnchannels(1)
                output.setsampwidth(2)
                output.setframerate(16000)
                output.writeframes(b"\x00\x00" * 16000)
            duration = VoicePressSender(mock.Mock())._duration(ffprobe, path)
        self.assertAlmostEqual(duration, 1.0, places=2)

    def test_manual_control_blocks_voice_before_any_media_access(self):
        with tempfile.TemporaryDirectory() as directory:
            client = mock.Mock()
            client.control = ControlLease(Path(directory) / 'lease.json')
            client.control.claim('manual')
            with self.assertRaises(ControlError):
                VoicePressSender(client).send('/missing/test.wav', 'Target')
            client.find_application.assert_not_called()

    def test_existing_draft_is_never_replaced_by_an_image(self):
        client = mock.Mock()
        client.control = None
        sender = ImageClipboardSender(client)
        with mock.patch('bridge_linux.media.validate_media_file'), \
             mock.patch.object(sender, '_require', return_value='/tool'), \
             mock.patch('bridge_linux.media._clear', return_value=False), \
             mock.patch('bridge_linux.media.subprocess.run') as run:
            with self.assertRaises(MediaError) as raised:
                sender.send('/fixture.png', 'Target')
        self.assertEqual(raised.exception.code, 'draft_not_empty')
        run.assert_not_called()

    def test_inline_image_without_semantic_click_uses_verified_geometry(self):
        client = mock.Mock()
        client.control = None
        nodes = client.nodes.return_value
        nodes.application.get_process_id.return_value = 123
        nodes.title = 'Target'
        nodes.editor_path = (0, 1)
        sender = ImageClipboardSender(client)
        with mock.patch('bridge_linux.media.validate_media_file'), \
             mock.patch.object(sender, '_require', return_value='/tool'), \
             mock.patch('bridge_linux.media._clear', return_value=True), \
             mock.patch('bridge_linux.media.X11WindowController', autospec=True) as controller, \
             mock.patch('bridge_linux.media.subprocess.run', return_value=mock.Mock(returncode=0)), \
             mock.patch('bridge_linux.media.time.sleep'), \
             mock.patch('bridge_linux.media._text_value', return_value='\ufffc'), \
             mock.patch('bridge_linux.media._click_action_index', return_value=None), \
             mock.patch('bridge_linux.media.map_atspi_bounds', return_value=(1,2,30,20)), \
             mock.patch('bridge_linux.media._mouse_click', return_value=True) as click:
            result = sender.send('/fixture.png', 'Target')
        self.assertEqual(result['status'], 'submitted')
        controller.return_value.assert_foreground.assert_called()
        click.assert_called_once_with((1,2,30,20))

    def test_image_rechecks_frame_and_pid_before_touching_clipboard(self):
        for pid, bounds in ((124, (0, 0, 800, 600)), (123, (900, 0, 800, 600))):
            with self.subTest(pid=pid, bounds=bounds):
                client = mock.Mock(control=None)
                original, fresh = mock.Mock(), mock.Mock()
                for nodes in (original, fresh):
                    nodes.title, nodes.editor_path = 'Target', (0, 1)
                original.application.get_process_id.return_value = 123
                original.frame_bounds = (0, 0, 800, 600)
                fresh.application.get_process_id.return_value = pid
                fresh.frame_bounds = bounds
                client.nodes.side_effect = [original, fresh]
                sender = ImageClipboardSender(client)
                with mock.patch('bridge_linux.media.validate_media_file'), \
                     mock.patch.object(sender, '_require', return_value='/tool'), \
                     mock.patch('bridge_linux.media._clear', return_value=True), \
                     mock.patch('bridge_linux.media.X11WindowController', autospec=True), \
                     mock.patch('bridge_linux.media.subprocess.run') as run:
                    with self.assertRaises(MediaError) as error:
                        sender.send('/fixture.png', 'Target')
                self.assertEqual(error.exception.code, 'foreground_target_changed')
                run.assert_not_called()

    def test_voice_button_belongs_to_the_composer_frame(self):
        client = mock.Mock(control=None)
        client.nodes.return_value.editor_path = (0, 2, 1)
        button = mock.Mock(role='push button', path=(1, 3))
        button.name = '发语音'
        with mock.patch('bridge_linux.atspi._walk', return_value=[button]), \
             mock.patch('bridge_linux.atspi._bounds', return_value=(1, 2, 3, 4)), \
             mock.patch('bridge_linux.login._visible', return_value=True):
            with self.assertRaises(MediaError) as error:
                VoicePressSender(client)._voice_button('Target')
        self.assertEqual(error.exception.code, 'voice_button_unavailable')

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
