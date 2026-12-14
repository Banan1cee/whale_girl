import unittest

from bridge_linux.mentions import (
    format_group_reply,
    mentions_identity,
    parse_group_message,
)


class LinuxMentionTests(unittest.TestCase):
    def test_structured_atuserlist_wins_over_display_name_changes(self):
        message = parse_group_message(
            "wxid_sender:\n@Old Name hello",
            '<msg><atuserlist>wxid_self_1234</atuserlist></msg>',
        )
        self.assertEqual(message.sender, "wxid_sender")
        self.assertTrue(mentions_identity(
            message,
            self_usernames={"wxid_self_1234"},
            self_names={"New Name"},
        ))

    def test_display_name_fallback_is_exact_after_normalization(self):
        message = parse_group_message("wxid_sender:\n@Alice\u2005hello")
        self.assertFalse(mentions_identity(message, self_names={"Bob"}))
        self.assertTrue(mentions_identity(message, self_names={"Alice"}))

    def test_broadcast_mentions_are_not_treated_as_identity(self):
        message = parse_group_message("wxid_sender:\n@所有人 hello")
        self.assertFalse(mentions_identity(message, self_names={"所有人"}))

    def test_reply_format_uses_wechat_at_delimiter(self):
        self.assertEqual(format_group_reply("Alice", "hello"), "@Alice\u2005hello")


if __name__ == "__main__":
    unittest.main()
