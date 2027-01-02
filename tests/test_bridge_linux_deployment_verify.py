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

    def test_login_timeout_preserves_runtime_checks_and_fails_without_requesting_a_qr(self):
        client = Mock()
        client.request.side_effect = [
            self.status(), verifier.ControlError('ui_probe_timeout', 'private worker log')
        ]
        with patch.object(verifier, '_runtime_client', return_value=client), \
                patch.object(verifier, 'check_client_version', return_value=SimpleNamespace(version='4.1.13.29')):
            result = verifier.verify(require_login=True, require_qr=True)
        self.assertFalse(result['ok'])
        self.assertEqual(result['error'], 'ui_probe_timeout')
        checks = {c['name']: c for c in result['checks']}
        self.assertTrue(checks['runtime']['ok'])
        self.assertTrue(checks['wechat-version']['ok'])
        self.assertFalse(checks['login-probe']['ok'])
        self.assertEqual(checks['login-probe']['reason'], 'ui_probe_timeout')
        self.assertFalse(checks['logged-in']['ok'])
        self.assertFalse(checks['login-qr']['ok'])
        self.assertNotIn('private', str(result))
        self.assertEqual(client.request.call_count, 2)

    def test_missing_qr_preserves_other_checks_and_never_prints_payload(self):
        client = Mock()
        login = {'status': 'verification_required', 'reason': 'login_network_unavailable'}
        for qr, reason in ((verifier.ControlError('qr_not_visible', 'private'), 'qr_not_visible'),
                           ({'mime': 'image/png', 'data': 'private!'}, 'invalid_qr')):
            with self.subTest(reason=reason):
                client.request.side_effect = [self.status(), login, qr]
                with patch.object(verifier, '_runtime_client', return_value=client) as factory, \
                        patch.object(verifier, 'check_client_version', return_value=SimpleNamespace(version='4.1.13.29')):
                    result = verifier.verify(require_qr=True)
                self.assertGreaterEqual(factory.call_args.kwargs['timeout'], 20)
                self.assertFalse(result['ok'])
                self.assertTrue(result['checks'][0]['ok'])
                self.assertEqual(result['checks'][-2]['reason'], login['reason'])
                self.assertEqual(result['checks'][-1], {'name': 'login-qr', 'ok': False, 'reason': reason})
                self.assertNotIn('private', str(result))

    def test_degraded_runtime_and_wrong_profile_fail_acceptance(self):
        status = self.status()
        status["overall"] = "degraded"
        result = self.verify(status, expect_profile="server-browser", require_login=True)
        failed = {item["name"] for item in result["checks"] if not item["ok"]}
        self.assertEqual(failed, {"runtime", "profile", "logged-in"})


if __name__ == "__main__":
    unittest.main()
