import unittest

from bridge_linux.settings import inbound_token


class BridgeLinuxSettingsTests(unittest.TestCase):
    def test_missing_gateway_uses_local_default(self):
        for config in (
            {},
            {"gateway": {}},
            {"gateway": {"wechat": {}}},
        ):
            self.assertEqual(inbound_token(config), "change-me-wechat")

    def test_custom_token_is_preserved(self):
        token = "fixture-token-123"
        self.assertEqual(
            inbound_token({"gateway": {"wechat": {"inboundToken": token}}}),
            token,
        )

    def test_explicit_empty_token_stays_empty(self):
        for empty in ("", None):
            self.assertEqual(
                inbound_token({"gateway": {"wechat": {"inboundToken": empty}}}),
                "",
            )

    def test_invalid_section_type_is_rejected(self):
        with self.assertRaises(ValueError):
            inbound_token({"gateway": []})
        with self.assertRaises(ValueError):
            inbound_token({"gateway": {"wechat": "not-an-object"}})


if __name__ == "__main__":
    unittest.main()
