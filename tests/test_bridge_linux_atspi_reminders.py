"""纯 AT-SPI 到期提醒的合成回归，不连接微信或内核。"""

from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, mock

from bridge_linux import daemon
from bridge_linux.atspi import SendResult


class AtspiReminderTests(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "state.json"
        self.state = daemon._state_default()
        self.client = mock.Mock()
        self.title = "文件传输助手"
        self.client.read_current_chat.return_value = (self.title, ("旧消息",), False)
        self.client.send_text.return_value = SendResult("sent", "composer_cleared", self.title)
        self.control = mock.Mock()
        self.control.auto_allowed.return_value = True
        self.item = {"id": "fixture-1", "wxid": "filehelper", "name": self.title,
                     "status": "sending", "text": "合成提醒"}
        self.ok = {"id": self.item["id"], "ok": True, "error": ""}
        self.acks = []
        self.permissions = []

    def post(self, path, body, **kwargs):
        if path == "/api/reminders/permission":
            return {"ok": self.permissions.pop(0)}
        self.assertEqual(path, "/api/reminders/ack")
        self.acks.append(dict(body))
        return {"ok": True}

    def poll(self, *, items=None, post=None, **kwargs):
        response = {"ok": True, "items": [self.item] if items is None else items}
        with mock.patch.object(daemon, "_get", return_value=response), \
             mock.patch.object(daemon, "_post", side_effect=post or self.post):
            return daemon.process_due_reminders_atspi(
                atspi=self.client, token="fixture", control=self.control, state=self.state,
                current_chat=self.title, state_path=self.path, **kwargs,
            )

    def fail_ack_once(self, path, body, **kwargs):
        result = self.post(path, body)
        if len(self.acks) == 1:
            raise OSError("synthetic disconnect")
        return result

    def test_success_ack_failure_retries_only_success_even_when_due_is_empty(self):
        self.assertTrue(self.poll(post=self.fail_ack_once))
        self.assertEqual(self.acks, [self.ok])
        self.poll(items=[])
        self.assertEqual(self.acks, [self.ok, self.ok])
        self.client.send_text.assert_called_once()

    def test_lost_ack_reissued_task_is_not_sent_again_after_state_reload(self):
        self.poll(post=self.fail_ack_once)
        self.state = daemon.load_state(self.path)
        self.poll()
        self.assertEqual(self.acks, [self.ok, self.ok])
        self.client.send_text.assert_called_once()
        self.assertNotIn(self.item["text"], self.path.read_text("utf-8"))

    def test_submit_exception_is_uncertain_and_ack_failure_does_not_downgrade(self):
        self.client.send_text.side_effect = OSError("after click")
        self.poll(post=self.fail_ack_once)
        self.poll()
        self.assertEqual(len(self.acks), 2)
        self.assertEqual(self.acks[0], self.acks[1])
        self.assertTrue(self.acks[0]["uncertain"])
        self.assertFalse(self.acks[0]["ok"])
        self.client.send_text.assert_called_once()

    def test_restart_during_submit_keeps_uncertain_receipt_and_never_repeats_click(self):
        self.client.send_text.side_effect = KeyboardInterrupt()
        with self.assertRaises(KeyboardInterrupt):
            self.poll()
        self.state = daemon.load_state(self.path)
        self.poll()
        self.client.send_text.assert_called_once()
        self.assertTrue(self.acks[0]["uncertain"])

    def test_repeated_id_in_batch_only_submits_once_and_does_not_replay_history(self):
        self.poll(items=[self.item, self.item])
        self.client.send_text.assert_called_once()
        entry = self.state["atspi"][daemon._safe_label(self.title)]
        self.assertEqual(entry["tail"], daemon._accessibility_hashes(("旧消息",)))

    def test_name_alone_cannot_authorize_a_different_target_or_chat_type(self):
        for target, group in (("", False), ("atspi:other", False), ("filehelper", True)):
            with self.subTest(target=target, group=group):
                self.item["wxid"] = target
                self.client.read_current_chat.return_value = (self.title, (), group)
                self.poll()
                self.client.send_text.assert_not_called()

    def test_revoked_plugin_and_cancelled_reminders_do_not_submit(self):
        self.item["pluginId"] = "fixture"
        self.permissions = [True, False]
        self.poll()
        self.client.send_text.assert_not_called()
        self.assertFalse(self.permissions)
        self.item.pop("pluginId")
        self.item["status"] = "cancelled"
        self.poll()
        self.client.send_text.assert_not_called()

    def test_matching_atspi_target_rechecks_plugin_permission_before_each_bubble(self):
        self.title = "测试联系人"
        self.client.read_current_chat.return_value = (self.title, (), False)
        self.item.update(name=self.title, wxid=daemon.atspi_inbound_payload(self.title, "", "")["chat_id"],
                         kind="plugin", text="x" * 1801)
        self.permissions = [True, True, False]
        self.poll()
        self.assertEqual(self.permissions, [])
        self.client.send_text.assert_called_once()
        self.assertTrue(self.acks[0]["uncertain"])

    def test_snapshot_failure_never_sends_to_stale_title(self):
        self.client.read_current_chat.side_effect = OSError("unavailable")
        self.poll()
        self.client.send_text.assert_not_called()
        self.assertFalse(self.acks[0]["ok"])

    def test_stop_after_first_bubble_is_uncertain(self):
        self.item["text"] = "x" * 1801

        def stop(*args, **kwargs):
            daemon._stop()
            return SendResult("sent", "composer_cleared", self.title)

        with mock.patch.object(daemon, "STOP", False):
            self.client.send_text.side_effect = stop
            self.poll()
        self.client.send_text.assert_called_once()
        self.assertTrue(self.acks[0]["uncertain"])

    def test_known_rejection_may_retry_without_recording_a_phantom_echo(self):
        self.client.send_text.return_value = SendResult("not_sent", "rejected", self.title)
        self.poll()
        self.assertFalse(self.acks[0]["ok"])
        self.assertNotIn("uncertain", self.acks[0])
        entry = self.state["atspi"].get(daemon._safe_label(self.title))
        self.assertFalse(daemon.consume_atspi_echo(entry, self.item["text"]))
