"""Desktop-only synthetic voice tests, no WeChat session, microphone or hosted provider."""

import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from bridge import voice_media
from bridge_linux import daemon, voice_host, voice_settings, voice_tests
from bridge_linux.catalog import ChatTarget
from bridge_linux.media import MediaError, VoicePressSender
from bridge_linux.paths import bridge_ready_file, config_home, data_home
from bridge_linux.state_store import read_json, write_json
from bridge_linux.voice_delivery import VoiceDelivery


class VoiceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        env = mock.patch.dict(
            os.environ,
            {
                "WHALE_CONFIG_HOME": str(self.home / "config"),
                "WHALE_DATA_HOME": str(self.home / "data"),
                "XDG_RUNTIME_DIR": str(self.home / "run"),
            },
        )
        env.start()
        self.addCleanup(env.stop)
        endpoints = mock.patch.object(
            voice_settings,
            "endpoints",
            return_value=([{"id": voice_settings.DEVICE, "name": "private test sink"}], ""),
        )
        self.endpoints = endpoints.start()
        self.addCleanup(endpoints.stop)
        self.chat = ChatTarget("stable-id", "filehelper", "文件传输助手", "private", "owner")
        self.before = dict(msg_id="before", sort_seq=1, type="文本", sender_username="other")
        self.after = dict(
            msg_id="after", sort_seq=2, type="语音", sender_username="owner", username="filehelper"
        )

    def _enabled(self):
        value = voice_host.run(dict(action="load"))["settings"]
        value.update(Enabled=True, Probability=100, Instructions="fixture")
        return voice_host.run(dict(action="save", settings=value, key="fixture-voice-value"))["settings"]

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_desktop_providers_share_windows_defaults_and_no_key_is_returned(self):
        result = voice_host.run(dict(action="load"))
        self.assertEqual([item["Id"] for item in result["providers"]], list(voice_media.PROVIDERS))
        defaults = voice_media.normalize_settings({})
        self.assertEqual(result["settings"], {**defaults, "Device": voice_settings.DEVICE})
        settings = self._enabled()
        name = settings["Provider"]
        self.assertEqual(voice_settings.load_key(name), "fixture-voice-value")
        again = voice_host.run(dict(action="load"))
        self.assertTrue(next(row["hasKey"] for row in again["providers"] if row["Id"] == name))
        self.assertNotIn("fixture-voice-value", json.dumps(again))
        for path in (
            config_home() / "voice-secret.key",
            data_home() / "voice" / (name + ".enc"),
            data_home() / "voice-send.json",
        ):
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertNotIn(b"fixture-voice-value", path.read_bytes())
        (config_home() / "voice-secret.key").chmod(0o644)
        self.assertFalse(voice_settings.load_key(name))
        self.endpoints.return_value = [], "no sound"
        self.assertFalse(voice_host.run(dict(action="disable"))["settings"]["Enabled"])

    def test_local_mode_requires_explicit_save_and_rejects_network_and_keys(self):
        local = dict(Provider="local-openai", Enabled=True, Device=voice_settings.DEVICE)
        with self.assertRaisesRegex(ValueError, "请先保存"):
            voice_settings.save_settings(local)
        for invalid in ({"Address": "https://example.invalid/"}, {"Model": "../audio.wav"}):
            with self.assertRaises(ValueError):
                voice_settings.save_settings({**local, **invalid})
        with self.assertRaisesRegex(ValueError, "密钥"):
            voice_settings.save_settings(local, "abc")
        voice_settings.save_settings({**local, "Enabled": False})
        self.assertTrue(voice_settings.save_settings(local)["Enabled"])
        with self.assertRaisesRegex(ValueError, "本地试听"):
            voice_host.run(dict(action="test"))
        self.assertFalse((config_home() / "voice-secret.key").exists())

    def test_preview_does_not_read_cloud_keys_or_send(self):
        with (
            mock.patch.object(voice_media, "synthesize") as synth,
            mock.patch.object(voice_media, "validate_wave", return_value=1),
            mock.patch.object(voice_settings, "load_key", side_effect=AssertionError),
            mock.patch("bridge_linux.voice_host.subprocess.run") as play,
        ):
            result = voice_host.run(
                dict(action="preview", settings=dict(Provider="local-openai"), key="unused", text="仅测试")
            )
        self.assertTrue(result["ok"])
        self.assertEqual(synth.call_args.args[1:3], ("", "仅测试"))
        self.assertEqual(play.call_args.args[0][0], "paplay")
        self.assertFalse(Path(play.call_args.args[0][1]).exists())
        self.assertFalse(voice_tests._directory().exists())

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_invalid_settings_cannot_replace_working_key_or_settings(self):
        original = self._enabled()
        for changes in (
            dict(Device="unknown"),
            dict(Speed=3),
            dict(Probability=-1),
            dict(SynthTimeoutSec=91),
        ):
            with self.assertRaises(ValueError):
                voice_settings.save_settings({**original, **changes}, "replacement")
        self.assertEqual(voice_settings.load_settings(), original)
        self.assertEqual(voice_settings.load_key(original["Provider"]), "fixture-voice-value")

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_provider_actions_use_selected_key_without_returning_it(self):
        name = self._enabled()["Provider"]
        with (
            mock.patch.object(voice_media, "check_key", return_value=(True, "ok")) as check,
            mock.patch.object(voice_media, "catalog", return_value=[{"id": "fixture"}]) as catalog,
        ):
            self.assertTrue(voice_host.run(dict(action="check-key", provider=name))["ok"])
            check.assert_called_once_with(name, "fixture-voice-value")
            for action in ("models", "voices"):
                choices = voice_host.run(dict(action=action, provider=name, search="sample", model="test"))
                self.assertEqual(choices["choices"], [{"id": "fixture"}])
                catalog.assert_called_with(name, "fixture-voice-value", action == "voices", "sample", "test")

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_policy_and_explicit_text_opt_out(self):
        plan = VoiceDelivery(None, mock.Mock(), lambda: True, mock.Mock(), "owner")
        self.assertIsNone(plan.choose("发语音", False, {}))
        self._enabled()
        for response in (
            {"separateText": True},
            {"error": True},
            {"commandType": "help"},
            {"stickerOnly": True},
            {"voice": {"delivery": "text"}},
        ):
            self.assertIsNone(plan.choose("发语音", False, response))
        self.assertIsNone(plan.choose("只用文字", False, {"voice": {"delivery": "voice"}}))
        self.assertEqual(plan.choose("发语音", True, {"voice": {"instructions": "happy"}})[1], "happy")
        voice_settings.save_settings({**voice_settings.load_settings(), "Groups": False})
        self.assertIsNone(plan.choose("发语音", True, {}))

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_voice_ack_requires_same_target_self_and_voice_after_durable_reservation(self):
        self._enabled()
        for row, expected in (
            (self.after, "confirmed"),
            ({**self.after, "type": "文本"}, "blocked"),
            ({**self.after, "username": "other"}, "blocked"),
            ({**self.after, "sender_username": "other"}, "blocked"),
        ):
            with self.subTest(expected=expected, row=row):
                rows = mock.Mock(side_effect=[[self.before], [self.before, row]])
                service = VoiceDelivery(None, mock.Mock(), lambda: True, rows, "owner")
                outbox = daemon.load_outbox(self.home / "missing")
                key = daemon.put_outbox(
                    outbox,
                    source="db",
                    msg_id="m",
                    target=self.chat.title,
                    target_id=self.chat.stable_id,
                    result={"reply": "hello"},
                )
                path = self.home / "box"

                def send(file, title, before_record, cancelled, can_submit):
                    self.assertTrue(can_submit() and not cancelled())
                    before_record()
                    self.assertEqual(daemon.load_outbox(path)["items"][key]["status"], "sending")
                    return {"status": "submitted"}

                with (
                    mock.patch.object(service.sender, "send", side_effect=send) as sender,
                    mock.patch.object(voice_settings, "synthesize"),
                ):
                    result = daemon._voice_reply(
                        service,
                        self.chat,
                        service.choose("hello", False, {}),
                        outbox,
                        key,
                        path,
                        "",
                        {"wechat": {"bgSend": {"verify": False}}},
                    )
                self.assertEqual(result, expected)
                sender.assert_called_once()
                stored = daemon.load_outbox(path)["items"][key]
                self.assertEqual(daemon.outbox_record_decision(stored, True), expected)
                self.assertEqual(
                    daemon.reconcile_db_outbox(
                        stored,
                        msg_id="m",
                        target_id=self.chat.stable_id,
                        username="filehelper",
                        own_username="owner",
                        rows=[self.after],
                        jobs=mock.Mock(),
                    ),
                    "confirmed" if expected == "blocked" else None,
                )

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_fallback_only_before_record_and_permission_revoked_before_navigation(self):
        self._enabled()
        voice = VoiceDelivery(None, mock.Mock(), lambda: True, mock.Mock(return_value=[]), "owner")
        plan = voice.choose("test", False, {})
        with mock.patch.object(voice_settings, "synthesize", side_effect=ValueError("private")):
            self.assertEqual(voice.deliver(self.chat, "test", plan), "failed")
        with mock.patch.object(
            voice_settings, "synthesize", side_effect=lambda *a, **k: voice_settings.disable()
        ):
            self.assertEqual(voice.deliver(self.chat, "test", plan), "cancelled")
        voice.navigator.select.assert_not_called()
        self._enabled()

        def abort(*args, **kwargs):
            kwargs["before_record"]()
            raise OSError("fixture")

        with (
            mock.patch.object(voice_settings, "synthesize"),
            mock.patch.object(voice.sender, "send", side_effect=abort),
        ):
            self.assertEqual(voice.deliver(self.chat, "test", plan), "uncertain")

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_test_request_requires_live_bridge_and_permission(self):
        self._enabled()
        with self.assertRaisesRegex(ValueError, "请先启动微信"):
            voice_tests.submit()
        write_json(
            bridge_ready_file(), dict(pid=os.getpid(), state="running", at=time.time(), bridgeReady=True)
        )
        with self.assertRaisesRegex(ValueError, "自动发送"):
            voice_tests.submit()
        write_json(
            bridge_ready_file(),
            dict(
                pid=os.getpid(),
                state="running",
                at=time.time(),
                bridgeReady=True,
                sendEnabled=True,
                atspi=True,
                database=True,
                controlAutoAllowed=False,
            ),
        )
        with self.assertRaisesRegex(ValueError, "检查并恢复自动发送"):
            voice_tests.submit()
        self.assertFalse(voice_tests._directory().exists())

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 安全文件读写依赖 O_NOFOLLOW')
    def test_bridge_test_target_is_fixed_and_cancel_and_stale_are_never_replayed(self):
        provider = self._enabled()["Provider"]
        folder = voice_tests._directory()
        job = folder / ("a" * 32 + ".request")
        service = VoiceDelivery(None, mock.Mock(), lambda: True, mock.Mock(), "owner")
        catalog = mock.Mock()
        catalog.resolve_username.return_value = self.chat
        with mock.patch.object(service, "deliver", return_value="confirmed") as deliver:
            for age, pid, cancel in [
                (35, os.getpid(), False),
                (0, 1, False),
                (0, os.getpid(), True),
                (0, os.getpid(), False),
            ]:
                job.with_suffix(".cancel").unlink(missing_ok=True)
                write_json(
                    job,
                    dict(
                        created=time.time() - age,
                        pid=pid,
                        provider=provider,
                        username="other",
                        text="ignored",
                    ),
                )
                if cancel:
                    voice_tests.cancel(job.stem)
                service.poll_tests(catalog)
                service.poll_tests(catalog)
                self.assertFalse(job.exists())
            deliver.assert_called_once()
            self.assertEqual(deliver.call_args.args[:2], (self.chat, voice_tests.TEXT))
            self.assertEqual(read_json(job.with_suffix(".result"))["status"], "confirmed")
        with self.assertRaises(ValueError):
            voice_tests.cancel("../other")

    def test_another_app_cannot_capture_the_private_monitor(self):
        sender = VoicePressSender()
        streams = [
            dict(
                source=2, properties={"application.process.binary": "wechat", "application.process.id": "12"}
            ),
            dict(source=2, properties={"application.process.binary": "other"}),
        ]
        replies = [[{"index": 2, "name": "test.monitor"}], streams]
        with mock.patch(
            "bridge_linux.media.subprocess.run",
            side_effect=[mock.Mock(returncode=0, stdout=json.dumps(row)) for row in replies],
        ):
            with self.assertRaises(MediaError):
                sender._capture_ready("pactl", "test.monitor", 12)

    def test_private_capture_must_start_on_expected_process_and_source(self):
        sender = VoicePressSender()
        for pid, source, expected in (("12", 2, True), ("13", 2, False), ("12", 3, False)):
            stream = dict(
                source=source,
                properties={"application.process.binary": "wechat", "application.process.id": pid},
            )
            replies = [[{"index": 2, "name": "test.monitor"}], [stream]]
            with mock.patch(
                "bridge_linux.media.subprocess.run",
                side_effect=[mock.Mock(returncode=0, stdout=json.dumps(row)) for row in replies],
            ) as run:
                if expected:
                    self.assertTrue(sender._capture_ready("pactl", "test.monitor", 12))
                else:
                    with self.assertRaises(MediaError):
                        sender._capture_ready("pactl", "test.monitor", 12)
                self.assertEqual(run.call_count, 2)
