import unittest

from bridge_linux.readback import baseline, confirm_media_send, confirm_send


def message(local_id, text, sender="wxid_self", shard="message_0.db"):
    return {
        "local_id": local_id,
        "sort_seq": local_id,
        "create_time": 1000 + local_id,
        "shard": shard,
        "msg_id": f"{shard}:{local_id}",
        "sender_username": sender,
        "content": text,
        "type": "文本",
    }


class LinuxReadbackTests(unittest.TestCase):
    def test_multiple_bubbles_require_all_new_self_messages_in_order(self):
        rows = [message(11, 'one'), message(12, 'two')]
        result = confirm_send(baseline([]), rows, own_username='wxid_self',
                              bubbles=['one', 'two'], submitted=True)
        self.assertEqual(result['status'], 'confirmed')
        self.assertEqual(len(result['matchedMessageIds']), 2)
        for incomplete in (rows[:1], [message(11, 'two'), message(12, 'one')],
                           [message(11, 'one'), message(12, 'two', sender='other')]):
            result = confirm_send(baseline([]), incomplete, own_username='wxid_self',
                                  bubbles=['one', 'two'], submitted=True)
            self.assertEqual(result['status'], 'uncertain')

    def test_duplicate_bubbles_require_two_distinct_messages(self):
        for count in (1, 2):
            result = confirm_send(baseline([]), [message(i, 'same') for i in range(count)],
                                  own_username='wxid_self', bubbles=['same', 'same'], submitted=True)
            self.assertEqual(result['status'], 'confirmed' if count == 2 else 'uncertain')

    def test_only_new_self_message_confirms_send(self):
        before = baseline([message(10, "old")])
        result = confirm_send(
            before,
            [message(10, "old"), message(11, "new reply")],
            own_username="wxid_self",
            bubbles=["new reply"],
            submitted=True,
        )
        self.assertEqual(result["status"], "confirmed")
        self.assertEqual(result["localId"], 11)
        self.assertFalse(result["bodyLogged"])

    def test_same_text_from_other_sender_is_uncertain(self):
        before = baseline([message(10, "old")])
        result = confirm_send(
            before,
            [message(11, "new reply", sender="wxid_other")],
            own_username="wxid_self",
            bubbles=["new reply"],
            submitted=True,
        )
        self.assertEqual(result["status"], "uncertain")
        self.assertEqual(result["reason"], "no_matching_new_self_message")

    def test_existing_message_is_not_reused_as_evidence(self):
        existing = message(11, "same text")
        before = baseline([existing])
        result = confirm_send(
            before,
            [existing],
            own_username="wxid_self",
            bubbles=["same text"],
            submitted=True,
        )
        self.assertEqual(result["status"], "uncertain")

    def test_not_submitted_never_becomes_confirmed(self):
        result = confirm_send(
            baseline([]),
            [message(1, "unexpected")],
            own_username="wxid_self",
            bubbles=["unexpected"],
            submitted=False,
        )
        self.assertEqual(result["status"], "not_sent")

    def test_media_readback_requires_new_self_media_message(self):
        before = baseline([message(1, "old")])
        result = confirm_media_send(
            before,
            [message(2, "", sender="wxid_self") | {"type": "图片"}],
            own_username="wxid_self",
            kinds=("图片", "动画表情"),
            submitted=True,
        )
        self.assertEqual(result["status"], "confirmed")
        self.assertEqual(result["mediaType"], "图片")


if __name__ == "__main__":
    unittest.main()
