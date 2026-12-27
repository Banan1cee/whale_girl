"""AT-SPI 预留图片必须绑定到原会话，未领取时可以等，领取后不可重放。"""

from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, mock

from bridge_linux import daemon
from bridge_linux.atspi import SendResult


class AtspiStickerTests(TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.file = Path(folder.name) / "outbox.json"
        self.title = "测试会话"
        self.sticker = dict(id="art", generation="first",
                            chatUsername=daemon.atspi_inbound_payload(self.title, "", "")["chat_id"])
        self.claimed = dict(self.sticker, status="sending", path=str(Path(folder.name) / "fixture.png"))
        self.reply = {"ok": True, "sticker": self.sticker, "stickerOnly": True}
        self.state = daemon._state_default()
        self.outbox = daemon._outbox_default()
        self.chat = daemon._safe_label(self.title)
        self.client = mock.Mock()
        self.control = mock.Mock()
        self.control.auto_allowed.return_value = True
        self.client.read_current_chat.return_value = (self.title, ("旧消息",), False)
        self.cleanup = []
        self.process()
        self.before = self.state["atspi"][self.chat]["tail"]
        self.client.read_current_chat.return_value = (self.title, ("旧消息", "新消息"), False)
        self.calls = []
        self.phase = "reserved"
        self.claim_error = False
        self.paused_after_claim = False
        self.sender = self.enterContext(mock.patch.object(daemon.ImageClipboardSender, "send",
                                                        return_value={"status": "submitted"}))
        self.enterContext(mock.patch.object(daemon, "_post", side_effect=self.post))
        self.enterContext(mock.patch.object(daemon, "_get", side_effect=self.get))

    def process(self):
        return daemon.process_atspi_current_chat(
            atspi=self.client, state=self.state, outbox=self.outbox, outbox_path=self.file,
            token="fixture", sender_enabled=True, control=self.control, voice_dir=self.file.parent,
            outbox_cleanup=self.cleanup,
        )

    def get(self, path, **kwargs):
        self.assertEqual(path, "/api/stickers/gate")
        return {"ok": True, "enabled": self.phase != "closed", "generation": "first",
                "jobs": [{"id": "art", "generation": "first", "status": self.phase}]}

    def post(self, path, body, **kwargs):
        self.calls.append((path, dict(body)))
        if path == "/webhook/wechat":
            return self.reply
        if path == "/api/stickers/claim":
            if self.claim_error:
                raise OSError("offline")
            if self.paused_after_claim:
                self.control.auto_allowed.return_value = False
            self.phase = "sending"
            return {"ok": True, "item": self.claimed}
        self.assertEqual(path, "/api/stickers/ack")
        return {"ok": True}

    def assert_pending(self):
        self.assertEqual(self.state["atspi"][self.chat]["tail"], self.before)
        self.assertEqual(self.cleanup, [])
        self.outbox = daemon.load_outbox(self.file)
        self.assertEqual(next(iter(self.outbox["items"].values()))["status"], "sticker_pending")

    def test_pause_then_resume_keeps_reservation_and_commits_only_once(self):
        self.control.auto_allowed.return_value = False
        self.assertFalse(self.process())
        self.assert_pending()
        self.sender.assert_not_called()
        self.control.auto_allowed.return_value = True
        self.assertTrue(self.process())
        self.assertFalse(self.process())
        self.sender.assert_called_once_with(Path(self.claimed["path"]), self.title)
        self.assertEqual([path for path, _ in self.calls],
                         ["/webhook/wechat", "/api/stickers/claim", "/api/stickers/ack"])
        self.assertEqual(self.calls[-1][1]["status"], "unconfirmed")

    def test_mixed_reply_does_not_resend_text_after_takeover(self):
        self.reply.update(stickerOnly=False, bubbles=["回复"])

        def send(*args, **kwargs):
            self.control.auto_allowed.return_value = False
            return SendResult("sent", "composer_cleared", self.title)

        self.client.send_text.side_effect = send
        self.assertFalse(self.process())
        self.assert_pending()
        self.control.auto_allowed.return_value = True
        self.assertTrue(self.process())
        self.client.send_text.assert_called_once()
        self.sender.assert_called_once()

    def test_same_text_echo_must_not_skip_a_pending_sticker_following_text(self):
        self.reply.update(stickerOnly=False, bubbles=["新消息"])
        self.client.send_text.return_value = SendResult("sent", "composer_cleared", self.title)
        with mock.patch.object(daemon, "process_sticker_queue_atspi", return_value=False):
            self.assertFalse(self.process())
        self.assert_pending()
        self.assertTrue(self.process())
        self.sender.assert_called_once()
        self.client.send_text.assert_called_once()

    def test_changed_live_target_after_claim_is_not_pasted(self):
        self.client.read_current_chat.side_effect = [
            (self.title, ("旧消息", "新消息"), False), ("另一会话", (), False),
        ]
        self.assertTrue(self.process())
        self.sender.assert_not_called()
        self.assertEqual(self.calls[-1][1]["status"], "cancelled")

    def test_transient_claim_error_leaves_reference_for_next_gate(self):
        self.claim_error = True
        self.assertFalse(self.process())
        self.assert_pending()
        self.assertEqual([p for p, _ in self.calls], ["/webhook/wechat", "/api/stickers/claim"])
        self.claim_error = False
        self.assertTrue(self.process())
        self.sender.assert_called_once()

    def test_other_chat_reservation_is_never_claimed(self):
        self.sticker["chatUsername"] = "atspi:another"
        self.process()
        self.assertEqual([path for path, _ in self.calls], ["/webhook/wechat"])
        self.sender.assert_not_called()

    def test_changed_claim_is_never_pasted(self):
        self.claimed["generation"] = "changed"
        self.process()
        self.sender.assert_not_called()

    def test_takeover_after_claim_cancels_before_paste(self):
        self.paused_after_claim = True
        self.assertTrue(self.process())
        self.sender.assert_not_called()
        self.assertEqual(self.calls[-1][1]["status"], "cancelled")

    def test_disabled_job_is_not_reclaimed(self):
        self.phase = "closed"
        self.assertTrue(self.process())
        self.assertEqual([path for path, _ in self.calls], ["/webhook/wechat"])
        self.sender.assert_not_called()

    def test_submission_exception_is_not_reported_as_definite_failure(self):
        self.sender.side_effect = OSError("after click")
        self.assertTrue(self.process())
        self.assertFalse(self.process())
        self.sender.assert_called_once()
        self.assertEqual(self.calls[-1][1]["status"], "unconfirmed")
