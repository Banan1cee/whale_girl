"""未读切换、首次入站与游标提交使用同一会话的证据。"""

import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, mock

from bridge_linux import daemon


def row(title, preview, unread=1):
    return {"title": title, "preview": preview, "unread": unread}


class AtspiInboxTests(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.outbox = daemon._outbox_default()
        self.state = daemon._state_default()
        self.client = mock.Mock()
        self.control = mock.Mock()
        self.control.auto_allowed.return_value = True
        self.preview = "这是一条合成预览"
        self.rows = [row("甲", self.preview)]
        self.assertIsNone(self.plan([row("甲", "旧记录", 0)])[0])

    def plan(self, rows, current="其他会话"):
        return daemon.plan_atspi_sidebar_switch(self.state, rows, current)

    def process(self, title, messages, **kwargs):
        self.client.read_current_chat.return_value = (title, tuple(messages), False)
        return daemon.process_atspi_current_chat(
            atspi=self.client, state=self.state, outbox=self.outbox,
            outbox_path=self.folder / "outbox.json", token="fixture", sender_enabled=True,
            control=self.control, voice_dir=self.folder, **kwargs,
        )

    def reload(self):
        path = self.folder / "state.json"
        daemon.write_state(self.state, path)
        self.state = daemon.load_state(path)

    def test_account_roundtrip_restores_only_its_own_unread_and_receipts(self):
        daemon._bind_atspi_account(self.state, "synthetic-owner-a")
        self.plan([row("甲", "旧记录", 0)])
        self.plan(self.rows)
        self.state["atspi_reminder_acks"] = {"fixture": "sent"}
        daemon._bind_atspi_account(self.state, "synthetic-owner-b")
        self.assertEqual(self.state["sidebar"], {})
        self.assertEqual(self.state["atspi_reminder_acks"], {})
        self.reload()
        daemon._bind_atspi_account(self.state, "synthetic-owner-a")
        self.assertEqual(self.plan(self.rows)[0], "甲")
        self.assertEqual(self.state["atspi_reminder_acks"], {"fixture": "sent"})
        self.assertNotIn("synthetic-owner", json.dumps(self.state))

    def test_live_send_switch_and_account_changes_are_checked_before_delivery(self):
        config = {"wechat": {"account": "fixture-a", "linuxSendEnabled": True}}
        guard = daemon._AtspiDeliveryControl(self.control, config)
        with mock.patch.dict("os.environ", {}, clear=True), mock.patch.object(
            daemon, "load_config", side_effect=[
                config, {"wechat": {"account": "fixture-a", "linuxSendEnabled": False}},
                {"wechat": {"account": "fixture-b", "linuxSendEnabled": True}}, ValueError("invalid"),
            ],
        ):
            self.assertTrue(guard.auto_allowed())
            self.assertFalse(guard.auto_allowed())
            self.assertFalse(guard.auto_allowed())
            self.assertFalse(guard.auto_allowed())

    def test_outbox_cannot_cross_accounts(self):
        self.state["atspiAccount"] = "account-one"
        self.process("甲", ["历史"])
        self.control.auto_allowed.return_value = False
        with mock.patch.object(daemon, "_post", return_value={"ok": True, "bubbles": ["合成回复"]}):
            self.process("甲", ["历史", "原消息"])
        self.outbox = daemon.load_outbox(self.folder / "outbox.json")
        self.control.auto_allowed.return_value = True
        self.state["atspiAccount"] = "account-two"
        with mock.patch.object(daemon, "_post", return_value={"ok": True}):
            self.process("甲", ["历史", "原消息"])
        self.client.send_text.assert_not_called()

    def test_changed_inbound_cannot_inherit_previous_pending_reply(self):
        self.process("甲", ["历史"])
        self.control.auto_allowed.return_value = False
        with mock.patch.object(daemon, "_post", return_value={"ok": True, "bubbles": ["合成回复"]}):
            self.process("甲", ["历史", "原消息"])
        self.outbox = daemon.load_outbox(self.folder / "outbox.json")
        self.control.auto_allowed.return_value = True
        with mock.patch.object(daemon, "_post") as post:
            self.process("甲", ["历史", "不同的消息"])
            post.assert_not_called()
        self.client.send_text.assert_not_called()
        self.assertNotIn("原消息", (self.folder / "outbox.json").read_text("utf-8"))

    def test_private_reply_cannot_be_pasted_into_same_named_group_after_webhook(self):
        self.process("甲", ["历史"])
        self.client.read_current_chat.side_effect = [
            ("甲", ("历史", "原消息"), False), ("甲", ("历史", "原消息"), True),
        ]
        with mock.patch.object(daemon, "_post", return_value={"ok": True, "bubbles": ["合成回复"]}):
            self.process("甲", ["历史", "原消息"])
        self.client.send_text.assert_not_called()

    def test_shutdown_does_not_start_another_webhook(self):
        self.process("甲", ["历史"])
        with mock.patch.object(daemon, "STOP", True), mock.patch.object(daemon, "_post") as post:
            self.process("甲", ["历史", "新消息"])
            post.assert_not_called()

    def test_failed_activation_is_retried_while_badge_is_unchanged(self):
        self.assertEqual(self.plan(self.rows)[0], "甲")
        self.reload()
        self.assertEqual(self.plan(self.rows)[0], "甲")
        self.assertNotIn(self.preview, json.dumps(self.state, ensure_ascii=False))

    def test_first_webhook_failure_survives_read_badge_clear_and_restart(self):
        self.plan(self.rows)
        messages = ["早期消息", self.preview]
        with mock.patch.object(daemon, "_post", side_effect=[OSError("offline"), {"ok": True}]) as post:
            with self.assertRaises(OSError):
                self.process("甲", messages, bootstrap_unread_preview=self.preview)
            self.reload()
            self.plan([row("甲", "", 0)], current="甲")
            self.assertTrue(self.process("甲", messages))
            self.assertFalse(self.process("甲", messages))
        self.assertEqual(post.call_count, 2)
        first, second = [call.args[1] for call in post.call_args_list]
        self.assertEqual(first["msg_id"], second["msg_id"])
        self.assertEqual(second["text"], self.preview)
        self.assertIsNone(self.plan([row("甲", "", 0)])[0])

    def test_multiple_unreads_do_not_consume_unselected_rows(self):
        rows = [*self.rows, row("乙", "第二个会话")]
        self.assertEqual(self.plan(rows)[0], "甲")
        with mock.patch.object(daemon, "_post", return_value={"ok": True}) as post:
            self.process("甲", [self.preview], bootstrap_unread_preview=self.preview)
            self.assertEqual(self.plan(rows, current="甲")[0], "乙")
            self.process("乙", ["第二个会话"])
            self.assertIsNone(self.plan(rows)[0])
        self.assertEqual([c.args[1]["text"] for c in post.call_args_list], [self.preview, "第二个会话"])

    def test_late_snapshots_do_not_reply_to_unrelated_history(self):
        self.plan(self.rows)
        with mock.patch.object(daemon, "_post", return_value={"ok": True}) as post:
            self.process("乙", ["别的会话"])
            self.process("甲", ["过期记录"], bootstrap_unread_preview=self.preview)
            post.assert_not_called()
            self.process("甲", ["过期记录", self.preview])
        self.assertEqual(post.call_args.args[1]["text"], self.preview)
        post.assert_called_once()

    def test_business_failure_does_not_commit_or_drop_first_unread(self):
        self.plan(self.rows)
        with mock.patch.object(daemon, "_post", side_effect=[{"ok": False}, {"ok": True}]) as post:
            self.assertFalse(self.process("甲", [self.preview], bootstrap_unread_preview=self.preview))
            self.assertTrue(self.process("甲", [self.preview]))
            self.assertFalse(self.process("甲", [self.preview]))
        self.assertEqual(post.call_count, 2)

    def test_full_history_longer_than_saved_tail_still_delivers_next_text_once(self):
        history = [f"旧消息 {index}" for index in range(96)]
        with mock.patch.object(daemon, "_post", return_value={"ok": True}) as post:
            self.process("甲", history)
            self.process("甲", [*history, self.preview])
            self.process("甲", [*history, self.preview])
        post.assert_called_once()
        self.assertEqual(post.call_args.args[1]["text"], self.preview)

    def test_failed_row_does_not_starve_another_new_unread(self):
        rows = [*self.rows, row("乙", "第二个会话")]
        self.assertEqual([self.plan(rows)[0] for _ in range(3)], ["甲", "乙", "甲"])

    def test_tied_display_titles_are_never_chosen_for_automatic_activation(self):
        self.assertIsNone(self.plan([*self.rows, row("甲", "同名联系人")])[0])
