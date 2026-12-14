import importlib.util
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch


path = Path(__file__).resolve().parents[1] / "installer" / "linux" / "verify-runtime.py"
spec = importlib.util.spec_from_file_location("deployment_verify", path)
verifier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verifier)


class DeploymentVerifyTests(unittest.TestCase):
    def status(self):
        return {
            "overall": "running", "profile": "server-headless", "webEnabled": False,
            "session": {"backend": "xvfb", "wechat": "running", "components": {"audio": "running"}},
            "environment": {"checks": {"display": {"ok": True}, "dbus": {"ok": True}}},
        }

    def verify(self, status, **options):
        client = Mock()
        client.request.side_effect = lambda action: status if action == "diagnostics" else {"status": "awaiting_scan"}
        with patch.object(verifier, "_runtime_client", return_value=client), \
                patch.object(verifier, "check_client_version", return_value=SimpleNamespace(version="4.1.13.29")):
            return verifier.verify(**options)

    def test_disabled_web_does_not_require_a_console_port(self):
        result = self.verify(self.status(), expect_profile="server-headless")
        self.assertTrue(result["ok"])
        self.assertNotIn("console", [item["name"] for item in result["checks"]])

    def test_remembered_account_is_a_valid_login_wait_state(self):
        client = Mock()
        client.request.side_effect = lambda action: self.status() if action == 'diagnostics' else {'status': 'awaiting_login'}
        with patch.object(verifier, '_runtime_client', return_value=client), \
             patch.object(verifier, 'check_client_version', return_value=SimpleNamespace(version='4.1.13.29')):
            self.assertTrue(verifier.verify()['ok'])

    def test_degraded_runtime_and_wrong_profile_fail_acceptance(self):
        status = self.status()
        status["overall"] = "degraded"
        result = self.verify(status, expect_profile="server-browser", require_login=True)
        failed = {item["name"] for item in result["checks"] if not item["ok"]}
        self.assertEqual(failed, {"runtime", "profile", "logged-in"})


if __name__ == "__main__":
    unittest.main()
