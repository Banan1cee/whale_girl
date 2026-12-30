"""Upgrade coverage. All requests use fixtures; no keyboard, microphone or network."""
import ctypes
from datetime import timedelta
import io
import wave
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
import voice_host as host
import voice_media as media
import voice_reply

SHORT = "{0.0.0.00000000}.{11111111-2222-3333-4444-555555555555}"
FULL = "\\\\?\\SWD#MMDEVAPI#" + SHORT + "#{00000000-1234-1234-1234-000000000000}"
DEVICES = [
    {"id": "speaker", "name": "Speakers"},
    {"id": "sixteen", "name": "CABLE In 16ch (VB-Audio Virtual Cable)"},
    {"id": FULL, "name": "CABLE Input (VB-Audio Virtual Cable)"},
]


class VoiceUpgradeTest(unittest.TestCase):
    def setUp(self):
        self.root = self.enterContext(tempfile.TemporaryDirectory())
        self.path = Path(self.root, "data", "voice-send.json")
        self.path.parent.mkdir()
        self.enterContext(mock.patch.object(media, "list_audio_devices", return_value=DEVICES))
        self.enterContext(mock.patch.object(media, "load_key", return_value="fixture"))
        self.enterContext(mock.patch.object(media, "save_key"))

    @unittest.skipUnless(sys.platform == "win32", "Windows voice worker")
    def test_real_bridge_launches_installed_worker_with_job_path(self):
        # 走真实启动命令，不能只调 run()。隔离声卡和合成，准备完成就取消，绝不接触微信。
        folder = Path(self.root, "鲸鲸 测试")
        bridge = folder / "bridge"
        bridge.mkdir(parents=True)
        (folder / "data").mkdir()
        (folder / "data" / "voice-send.json").write_text(
            '{"Enabled":true,"Device":"stub","SynthTimeoutSec":10}', encoding="utf-8")
        source = Path(__file__).resolve().parents[1] / "bridge"
        worker = bridge / "voice_worker.py"
        shutil.copyfile(source / worker.name, worker)
        shutil.copyfile(source / "voice_media.py", bridge / "fixture_media.py")
        (bridge / "voice_media.py").write_text("""
import sys
# 语音进程必须在加载 UIA 或声卡之前选用 MTA，避免等待无人分发的回调。
assert getattr(sys, "coinit_flags", None) == 0
from fixture_media import *
def load_key(path): return "fixture"
def require_device(saved):
    assert saved == "stub"
    return saved
def synthesize(settings, key, text, file, instructions, timeout):
    assert text == "fixture" and key == "fixture"
    with wave.open(file, "wb") as out:
        out.setparams((1, 2, 16000, 0, "NONE", ""))
        out.writeframes(bytes(32000))
    return {}
""", encoding="utf-8")
        events = []
        prepare = mock.Mock(return_value="")
        outcome = {}
        sent = voice_reply.deliver(
            str(folder), "fixture", 0, prepare, lambda *a: None, outcome=outcome,
            diagnostic=lambda *a, **kw: events.append(a[3]))
        self.assertFalse(sent)
        self.assertIn("VOICE_AUDIO_READY", events, outcome)
        self.assertNotIn("VOICE_WORKER_RESULT_MISSING", events)
        prepare.assert_called_once_with()
        self.assertFalse(list((folder / "data" / "voice-send-jobs").iterdir()))
        # 无论当前工作目录在哪里，单参数入口都只处理安装目录内的任务。
        foreign = Path(self.root, "data", "voice-send-jobs")
        foreign.mkdir()
        job = foreign / ("f" * 32 + ".json")
        job.write_text("{}", encoding="utf-8")
        result = subprocess.run([sys.executable, "-B", str(worker), str(job)],
                                cwd=self.root, timeout=10, capture_output=True)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(list(foreign.iterdir()), [job])

    def test_legacy_device_load_save_play(self):
        self.path.write_text(json.dumps({"Device": SHORT, "Enabled": True}))
        loaded = host.run(self.root, {"action": "load"})
        self.assertEqual(loaded["settings"]["Device"], FULL)
        self.assertEqual(json.loads(self.path.read_text())["Device"], SHORT)
        result = host.run(self.root, {"action": "save", "confirm": True, "settings": {"Device": SHORT, "Enabled": True}})
        self.assertTrue(result["settings"]["Enabled"])
        self.assertEqual(media.load_settings(self.root)["Device"], FULL)
        with mock.patch.object(media, "validate_wave"), mock.patch.object(media, "_media_player_play") as play:
            media.play_audio("mock.wav", SHORT, lambda: None)
            self.assertEqual(play.call_args.args[1], FULL)

    def test_winrt_receives_native_unicode_audio_path(self):
        audio = (Path(self.root) / "鲸鲸 语音#100%" / "test.json.wav").resolve()
        uri = mock.Mock(side_effect=lambda path: path)
        player = mock.Mock()
        player.play.side_effect = lambda: player.add_media_ended.call_args.args[0](None, None)
        modules = {
            "winrt.windows.devices.enumeration": SimpleNamespace(
                DeviceInformation=SimpleNamespace(create_from_id_async=mock.AsyncMock())),
            "winrt.windows.foundation": SimpleNamespace(Uri=uri),
            "winrt.windows.media.playback": SimpleNamespace(
                MediaPlayer=lambda: player, MediaPlaybackState=SimpleNamespace(PAUSED=4)),
        }
        with mock.patch.dict(sys.modules, modules), mock.patch.object(media, "validate_wave", return_value=1):
            media._media_player_play(str(audio), FULL, lambda: None, lambda: False)
        uri.assert_called_once_with(str(audio))
        player.close.assert_called_once()

    def test_missing_end_event_requires_confirmed_audio_end(self):
        # 模拟 2 秒的 WAV。UIA 已加载时播放器可能到达终点却不触发 MediaEnded。
        for state, pos, duration, result in (
            (4, 2.0, 2.0, "ok"), (4, 1.3, 2.0, "timeout"),
            (4, 0.0, 0.0, "timeout"), (4, 1.0, 1.0, "timeout"),
            (3, 2.0, 2.0, "timeout"), (4, 2.0, 2.0, "failed"),
            (4, 2.0, 2.0, "cancel"),
        ):
            with self.subTest(state=state, position=pos, duration=duration, result=result):
                player = mock.Mock()
                player.playback_session = SimpleNamespace(
                    playback_state=state, position=timedelta(seconds=pos),
                    natural_duration=timedelta(seconds=duration))
                if result == "failed":
                    player.play.side_effect = lambda: player.add_media_failed.call_args.args[0](None, None)
                modules = {
                    "winrt.windows.devices.enumeration": SimpleNamespace(
                        DeviceInformation=SimpleNamespace(create_from_id_async=mock.AsyncMock())),
                    "winrt.windows.foundation": SimpleNamespace(Uri=lambda path: path),
                    "winrt.windows.media.playback": SimpleNamespace(
                        MediaPlayer=lambda: player, MediaPlaybackState=SimpleNamespace(PAUSED=4)),
                }
                clock = [0.0]
                async def advance(_):
                    clock[0] += .1
                    if clock[0] > 25:
                        self.fail("播放未在有限时间内结束")
                def play():
                    media._media_player_play("voice.wav", FULL, lambda: None,
                                             lambda: result == "cancel" and clock[0] >= 2)
                with (mock.patch.dict(sys.modules, modules),
                      mock.patch.object(media, "validate_wave", return_value=2.0),
                      mock.patch.object(media, "time", SimpleNamespace(monotonic=lambda: clock[0])),
                      mock.patch.object(media.asyncio, "sleep", advance)):
                    if result == "ok":
                        play()
                        self.assertGreaterEqual(clock[0], 2)
                        self.assertLess(clock[0], 2.2)
                    else:
                        expected = {"timeout":"超时", "failed":"播放失败", "cancel":"取消"}[result]
                        with self.assertRaisesRegex(RuntimeError, expected):
                            play()
                        self.assertLess(clock[0], 6)
                player.close.assert_called_once()

    def test_defaults_and_catalog_offline(self):
        data = host.run(self.root, {"action": "load"})
        self.assertFalse(data["settings"]["Enabled"])
        self.assertEqual(data["settings"]["Instructions"], "")
        self.assertEqual(data["settings"]["Device"], FULL)
        rows = {p["Id"]: p for p in data["providers"]}
        self.assertEqual(rows["breezeblue"]["voices"][0]["Name"], "大肥鱼（机灵版）")
        self.assertGreaterEqual(len(rows["minimax"]["models"]), 8)
        self.assertGreaterEqual(len(rows["minimax"]["voices"]), 30)
        self.assertEqual(len(rows["siliconflow"]["voices"]), 8)
        self.assertNotIn("fixture", json.dumps(data))

    def test_never_guess_stale_or_ambiguous_device(self):
        for rows in (DEVICES[:2], DEVICES + [{"id": "extra", "name": DEVICES[2]["name"]}]):
            self.assertEqual(media.resolve_device("", rows), "")
        self.assertEqual(media.resolve_device("gone", DEVICES), "")
        self.assertEqual(media.resolve_device(SHORT, DEVICES + [dict(DEVICES[2], id=FULL+"x")]), "")
        with self.assertRaises(ValueError):
            media.save_settings(self.root, {"Enabled": True, "Device": "gone"})
        self.assertFalse(self.path.exists())

    def test_disable_without_connected_device(self):
        self.path.write_text(json.dumps({"Enabled": True, "Device": "gone", "Voice": "my-voice"}))
        result = host.run(self.root, {"action": "disable"})
        self.assertFalse(result["settings"]["Enabled"])
        self.assertEqual(media.load_settings(self.root)["Voice"], "my-voice")

    def test_short_tts_keeps_original_samples_and_gets_silence(self):
        buf = io.BytesIO()
        pcm = b"\x12\x01" * 8000
        with wave.open(buf, "wb") as f:
            f.setparams((1, 2, 16000, 0, "NONE", ""))
            f.writeframes(pcm)
        padded = media.pad_short_speech(buf.getvalue())
        with wave.open(io.BytesIO(padded), "rb") as f:
            self.assertEqual(f.getnframes(), 16000)
            self.assertEqual(f.readframes(16000), pcm + bytes(16000))
        self.assertEqual(media.pad_short_speech(padded), padded)
        with self.assertRaises(ValueError):
            media.pad_short_speech(buf.getvalue()[:-32])

    @unittest.skipUnless(sys.platform == "win32", "Windows voice worker")
    def test_worker_pipeline_and_cancel_in_isolation(self):
        import voice_worker as w
        folder = self.path.parent / "voice-send-jobs"
        folder.mkdir()
        self.path.write_text(json.dumps({"Enabled": True, "Device": SHORT, "RecordingHotkey":"Ctrl+Alt"}))
        def synth(settings, key, text, outfile, instruction, seconds):
            self.assertEqual(settings["Device"], FULL)
            self.assertEqual(instruction, "")
            with wave.open(outfile, "wb") as f:
                f.setparams((1, 2, 16000, 0, "NONE", ""))
                f.writeframes(bytes(32000))
            return {}
        cases = (
            ("ok", "sent_unconfirmed", 4),
            ("interrupted", "uncertain", 4),
            ("cancelled", "failed", 0),
            ("press_failed", "failed", 1),
            ("release_failed", "uncertain", 5),
            ("ok", "sent_unconfirmed", 4),
        )
        for i, (case, expected, key_count) in enumerate(cases):
            job = folder / (str(i) * 32 + ".json")
            job.write_text('{"Text":"test","Hwnd":1}')
            Path(str(job)+".go").write_text('{"Chat":"fixture"}')
            if case == "cancelled":
                Path(str(job) + ".cancel").touch()
            with (
                self.subTest(case=case),
                mock.patch.object(w, "user32") as u,
                mock.patch.object(w, "_capture", return_value="fixture"),
                mock.patch.object(w, "_check_target"),
                mock.patch.object(w, "_shortcut_pressed", return_value=False),
                mock.patch.object(w.time, "sleep"),
                mock.patch.object(media, "synthesize", side_effect=synth),
                mock.patch.object(media, "_media_player_play",
                                  side_effect=RuntimeError("speaker") if case == "interrupted" else None) as play,
            ):
                u.SendInput.return_value = 1
                if case == "press_failed":
                    u.SendInput.return_value = 0
                if case == "release_failed":
                    u.SendInput.side_effect = [1, 1, 0, 1, 1]
                u.GetForegroundWindow.return_value = 1
                w.run(self.root, str(job))
                outcome = json.loads(Path(str(job)+".result").read_text(encoding="utf8"))
                self.assertEqual(outcome["Status"], expected)
                self.assertEqual(u.SendInput.call_count, key_count)
                self.assertEqual(u.SendMessageTimeoutW.call_count, int(case == "interrupted"))
                if case in ("cancelled", "press_failed"):
                    play.assert_not_called()
                if case == "cancelled":
                    u.SetForegroundWindow.assert_not_called()

    def test_profiles_survive_old_clients_and_switching(self):
        for model, voice in [("first", "alice"), ("second", "bob")]:
            media.save_settings(self.root, {"Model": model, "Voice": voice, "Profiles": {}})
        media.save_settings(self.root, {"Provider": "deepseek", "Model": "deepseek-tts", "Voice": "tide"})
        saved = media.load_settings(self.root)
        self.assertEqual(saved["Profiles"]["breezeblue"]["ModelVoices"], {"first":"alice","second":"bob"})
        self.assertEqual(saved["Profiles"]["deepseek"]["Voice"], "tide")
        self.assertEqual(media.normalize_settings({})["Profiles"], {})

    @unittest.skipUnless(sys.platform == "win32", "Windows ABI")
    def test_right_alt_carries_extended_flag_on_press_and_release(self):
        import voice_worker as w
        events = []

        def capture(count, data, size):
            item = ctypes.cast(data, ctypes.POINTER(w.INPUT)).contents.ki
            events.append((item.wVk, item.dwFlags))
            return 1

        with mock.patch.object(w, "user32") as desktop:
            desktop.SendInput.side_effect = capture
            for vk in (0xA5, 0x12):
                w._key(vk, False)
                w._key(vk, True)
        self.assertEqual(events, [(0xA5, 1), (0xA5, 3), (0x12, 0), (0x12, 2)])

    @unittest.skipUnless(sys.platform == "win32", "Windows ABI")
    def test_record_key_abi(self):
        import voice_worker as w
        size = 40 if ctypes.sizeof(ctypes.c_void_p) == 8 else 28
        self.assertEqual(ctypes.sizeof(w.INPUT), size)
        with mock.patch.object(w, "user32") as u:
            u.SendInput.return_value = 1
            w._key(17, False)
            w._key(17, True)
            self.assertEqual([call.args[-1] for call in u.SendInput.call_args_list], [size, size])


if __name__ == "__main__":
    unittest.main()
