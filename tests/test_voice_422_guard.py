# -*- coding: utf-8 -*-
"""Regression tests for WeChat 4.2.2.16 voice foreground guard and empty-tree handling."""
import sys
import threading
import time
import types
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parent.parent
BRIDGE = ROOT / "bridge"
if str(BRIDGE) not in sys.path:
    sys.path.insert(0, str(BRIDGE))

import bg_media
import uia_tree
import voice_mixin
import voice_worker


class VoiceMixinGuardTests(unittest.TestCase):
    def setUp(self):
        self.G = voice_mixin.G
        self._saved = {
            name: getattr(self.G, name, None)
            for name in ("BACKGROUND_SEND", "BG_SEND", "log", "voice_reply", "CURRENT_CONFIG")
        }
        self.G.log = lambda *a, **k: None
        self.G.CURRENT_CONFIG = {}
        self.G.BACKGROUND_SEND = True
        self.G.BG_SEND = {"enabled": True, "fallback": True}

    def tearDown(self):
        for name, value in self._saved.items():
            if value is None and hasattr(self.G, name):
                delattr(self.G, name)
            elif value is not None:
                setattr(self.G, name, value)

    def _make_runtime(self, *, fullscreen=False):
        rt = voice_mixin.VoiceMixin()
        rt.foreground_is_fullscreen = lambda: fullscreen
        rt.group_is_alive = lambda _u: True
        rt.account_send_allowed = lambda *_a: True
        rt.send_policy_allows = lambda *_a: True
        rt.sticker_quarantine_allows = lambda *_a: True
        rt.aliases_for = lambda _u, _w: ["Peer"]
        rt.ACCOUNT = {"hwnd": 100, "verified": True}
        rt.gui_lock = threading.Lock()
        rt.send_lock = threading.Lock()
        rt.db = None
        rt.me = "me"
        rt.snapshot_win_state = Mock(return_value={"hwnd": 100, "iconic": True, "fg": 200})
        rt.restore_win_state = Mock()
        return rt

    def test_fullscreen_skips_voice_and_recorded_wave(self):
        rt = self._make_runtime(fullscreen=True)
        diag = Mock()
        out = {}
        self.G.voice_reply = Mock()
        self.assertFalse(rt.send_voice_reply("hi", "Peer", "peer", outcome=out, diagnostic=diag))
        self.assertIn("全屏", out.get("Error", ""))
        diag.assert_called_with("voice", "decision", "skipped", "VOICE_FULLSCREEN_SKIP")
        self.G.voice_reply.deliver.assert_not_called()

        wave_out = {}
        with patch.object(voice_mixin.cover_audio, "configured_root", return_value="root"), \
             patch.object(voice_mixin.cover_audio, "deliver") as deliver:
            self.assertFalse(rt.send_cover_reply("id", "a", "h", 1, "Peer", "peer", outcome=wave_out))
            self.assertIn("全屏", wave_out.get("Error", ""))
            deliver.assert_not_called()

    def test_snapshot_and_restore_run_on_success_and_exception(self):
        for raise_err in (False, True):
            rt = self._make_runtime(fullscreen=False)

            def fake_deliver(root, text, hwnd, prepare, log, **kw):
                self.assertEqual(prepare(), "Peer")
                if raise_err:
                    raise RuntimeError("boom")
                return False

            self.G.voice_reply = types.SimpleNamespace(deliver=fake_deliver)
            with patch.object(bg_media.bg, "_running_wechat_version", return_value=(4, 2, 2, 16)), \
                 patch.object(voice_mixin, "_prepare_foreground_target", return_value="Peer"):
                if raise_err:
                    with self.assertRaisesRegex(RuntimeError, "boom"):
                        rt.send_voice_reply("hi", "Peer", "peer", outcome={})
                else:
                    rt.send_voice_reply("hi", "Peer", "peer", outcome={})
            rt.snapshot_win_state.assert_called_once()
            rt.restore_win_state.assert_called_once_with({"hwnd": 100, "iconic": True, "fg": 200})


class VoiceWorker422Tests(unittest.TestCase):
    def test_empty_shell_returns_fast_without_waiting(self):
        fake_root = types.SimpleNamespace(Control=Mock())
        with patch.object(voice_worker, "_uia_root", return_value=(None, fake_root)), \
             patch.object(uia_tree, "descendants", return_value=iter([])):
            t0 = time.monotonic()
            name, count = voice_worker._try_chat_name(100)
            elapsed = time.monotonic() - t0
        self.assertEqual((name, count), ("", 0))
        self.assertLess(elapsed, 0.2)
        fake_root.Control.assert_not_called()

    def test_capture_materializes_once_on_empty_shell(self):
        fake_boot = types.SimpleNamespace(ensure=Mock())
        with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=100), \
             patch.object(voice_worker, "_try_chat_name", side_effect=[("", 0), ("Peer", 42)]), \
             patch.object(voice_worker, "_has_recording_button", return_value=True), \
             patch.dict(sys.modules, {"uia_boot": fake_boot}):
            chat = voice_worker._capture(100, "Ctrl+Alt")
        self.assertEqual(chat, "Peer")
        fake_boot.ensure.assert_called_once_with(prefer_hwnd=100, strict=True, wake=False)

    def test_check_target_handles_fg_change_shell_and_mismatch(self):
        voice_worker._last_target_check_at = 0.0
        with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=999):
            with self.assertRaises(RuntimeError):
                voice_worker._check_target(100, "Peer")

        with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=100), \
             patch.object(voice_worker, "_try_chat_name", return_value=("", 0)), \
             patch.object(voice_worker, "_is_whole_text_version", return_value=True):
            voice_worker._check_target(100, "Peer", force=True)

        for cnt in (2, 50):
            with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=100), \
                 patch.object(voice_worker, "_try_chat_name", return_value=("", cnt)), \
                 patch.object(voice_worker, "_is_whole_text_version", return_value=True):
                voice_worker._check_target(100, "Peer", force=True)

        with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=100), \
             patch.object(voice_worker, "_try_chat_name", return_value=("", 2)), \
             patch.object(voice_worker, "_is_whole_text_version", return_value=False):
            with self.assertRaises(RuntimeError):
                voice_worker._check_target(100, "Peer", force=True)

        with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=100), \
             patch.object(voice_worker, "_try_chat_name", return_value=("Other", 10)), \
             patch.object(voice_worker, "_is_whole_text_version", return_value=True):
            with self.assertRaises(RuntimeError):
                voice_worker._check_target(100, "Peer", force=True)

    def test_bring_to_foreground_noop_when_already_active(self):
        fake = types.SimpleNamespace(
            GetForegroundWindow=Mock(return_value=100),
            IsIconic=Mock(return_value=False),
            IsWindowVisible=Mock(return_value=True),
            ShowWindow=Mock(),
            SetForegroundWindow=Mock(),
            SwitchToThisWindow=Mock(),
        )
        with patch.object(voice_worker, "user32", fake), \
             patch.object(voice_worker, "_key") as key, \
             patch.object(voice_worker.time, "sleep"):
            voice_worker._bring_to_foreground(100)
        fake.SetForegroundWindow.assert_not_called()
        fake.SwitchToThisWindow.assert_not_called()
        key.assert_not_called()

    def test_bring_to_foreground_retries_with_switch_and_alt_unlock(self):
        fake = types.SimpleNamespace(
            GetForegroundWindow=Mock(side_effect=[200, 200, 200, 100]),
            IsIconic=Mock(return_value=True),
            IsWindowVisible=Mock(return_value=True),
            ShowWindow=Mock(),
            SetForegroundWindow=Mock(),
            SwitchToThisWindow=Mock(),
        )
        with patch.object(voice_worker, "user32", fake), \
             patch.object(voice_worker, "_key") as key, \
             patch.object(voice_worker.time, "sleep"):
            voice_worker._bring_to_foreground(100)
        self.assertEqual(fake.SetForegroundWindow.call_count, 2)
        self.assertEqual(fake.SwitchToThisWindow.call_count, 1)
        self.assertEqual(key.call_args_list, [((0x12, False),), ((0x12, True),)])

    def test_bring_to_foreground_returns_gracefully_after_all_retries(self):
        fake = types.SimpleNamespace(
            GetForegroundWindow=Mock(return_value=200),
            IsIconic=Mock(return_value=False),
            IsWindowVisible=Mock(return_value=False),
            ShowWindow=Mock(),
            SetForegroundWindow=Mock(),
            SwitchToThisWindow=Mock(),
        )
        with patch.object(voice_worker, "user32", fake), \
             patch.object(voice_worker, "_key") as key, \
             patch.object(voice_worker.time, "sleep"):
            voice_worker._bring_to_foreground(100)
        self.assertEqual(fake.ShowWindow.call_count, 3)
        self.assertEqual(fake.SetForegroundWindow.call_count, 3)
        self.assertEqual(fake.SwitchToThisWindow.call_count, 3)
        self.assertEqual(key.call_count, 4)

    def test_recording_state_falls_back_to_title_and_record_view(self):
        def node(aid="", cls="", name="", offscreen=False, ctype=""):
            return types.SimpleNamespace(
                AutomationId=aid, ClassName=cls, Name=name, IsOffscreen=offscreen, ControlTypeName=ctype
            )

        fake_root = types.SimpleNamespace(Control=Mock())
        title_nodes = [(1, node(aid="current_chat_name_label", cls="mmui::XTextView", name="三个宝 (3)"))]
        with patch.object(voice_worker, "_uia_root", return_value=(None, fake_root)), \
             patch.object(uia_tree, "descendants", return_value=iter(title_nodes)):
            self.assertEqual(voice_worker._try_chat_name(100), ("三个宝 (3)", 1))
        self.assertTrue(voice_worker._chat_matches("三个宝 (3)", "三个宝"))
        self.assertTrue(voice_worker._chat_matches("三个宝（3）", "三个宝"))
        self.assertFalse(voice_worker._chat_matches("Other", "三个宝"))

        with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=100), \
             patch.object(voice_worker, "_try_chat_name", return_value=("三个宝 (3)", 10)):
            voice_worker._check_target(100, "三个宝", force=True)

        rec_nodes = [(1, node(cls="mmui::ChatVoiceRecordView"))]
        with patch.object(voice_worker, "_uia_root", return_value=(None, fake_root)), \
             patch.object(uia_tree, "descendants", return_value=iter(rec_nodes)):
            self.assertEqual(voice_worker._try_chat_name(100), (voice_worker._RECORDING_SENTINEL, 1))

        with patch.object(voice_worker.user32, "GetForegroundWindow", return_value=100), \
             patch.object(voice_worker, "_try_chat_name", return_value=(voice_worker._RECORDING_SENTINEL, 1)):
            voice_worker._check_target(100, "三个宝", force=True)
            with self.assertRaisesRegex(RuntimeError, "无法确认当前微信会话"):
                voice_worker._capture(100, "Ctrl+Alt")


if __name__ == "__main__":
    unittest.main()
