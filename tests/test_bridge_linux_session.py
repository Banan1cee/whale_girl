import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from bridge_linux.session import BaseSession, SessionError, XvfbSession
from bridge_linux.supervisor import Supervisor


class AudioSessionTests(unittest.TestCase):
    def test_wechat_exit_is_reported_and_supervisor_entrypoints_are_callable(self):
        session = BaseSession({"profile": "server-headless"}, environ={})
        session._wechat = Mock()
        session._wechat.poll.return_value = 1
        self.assertEqual(session.status().wechat, "exited")
        for name in ("diagnostics", "request_stop", "run"):
            self.assertTrue(callable(getattr(Supervisor, name, None)), name)

    def test_private_audio_environment_is_shared_and_process_is_owned(self):
        with tempfile.TemporaryDirectory() as directory:
            session = XvfbSession({"profile": "server-headless"}, environ={
                "XDG_RUNTIME_DIR": directory,
            })
            socket = Path(directory) / "whale-girl" / "pulse" / "native"
            socket.parent.mkdir(parents=True)
            socket.touch()
            process = Mock()
            process.poll.return_value = None
            with patch("bridge_linux.session._command_path", return_value="pulseaudio"), \
                    patch("bridge_linux.session.subprocess.Popen", return_value=process) as spawn:
                session._start_audio()
            self.assertEqual(session.environment["PULSE_SERVER"], f"unix:{socket}")
            self.assertIn("--load=module-null-sink sink_name=output", spawn.call_args.args[0])
            self.assertIn('--load=module-remap-source master=output.monitor source_name=whale_microphone',
                          spawn.call_args.args[0])
            self.assertEqual(spawn.call_args.kwargs["env"]["PULSE_SERVER"], f"unix:{socket}")
            self.assertEqual(spawn.call_args.kwargs["env"]["XDG_RUNTIME_DIR"], str(socket.parent))
            self.assertEqual(session.environ["XDG_RUNTIME_DIR"], directory)
            session.stop()
            process.terminate.assert_called_once()

    def test_exited_audio_fails_startup_and_degrades_running_session(self):
        with tempfile.TemporaryDirectory() as directory:
            session = XvfbSession({"profile": "server-headless"}, environ={
                "XDG_RUNTIME_DIR": directory,
            })
            process = Mock()
            process.poll.return_value = 1
            with patch("bridge_linux.session._command_path", return_value="pulseaudio"), \
                    patch("bridge_linux.session.subprocess.Popen", return_value=process):
                with self.assertRaises(SessionError) as error:
                    session._start_audio()
            self.assertEqual(error.exception.code, "audio_exited")
            session._status.state = "running"
            self.assertEqual(session.status().state, "degraded")
            self.assertEqual(session.status().components["audio"], "exited")


if __name__ == "__main__":
    unittest.main()
