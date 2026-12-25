import io
import json
import unittest
from contextlib import redirect_stdout
from unittest import mock

from bridge_linux import __main__ as cli
from bridge_linux.cli import build_parser
from bridge_linux import cli as runtime_cli
from bridge_linux.atspi import SendResult
from bridge_linux.version_gate import ClientInfo, VersionGateError


class BridgeLinuxCliTests(unittest.TestCase):
    def test_control_recover_does_not_fabricate_checks(self):
        client = mock.Mock()
        with mock.patch.object(runtime_cli, '_runtime_client', return_value=client):
            args = build_parser().parse_args(['control-recover'])
            runtime_cli.command_control(args)
        self.assertNotIn('checks', client.request.call_args.args[1])

    def test_runtime_status_returns_failure_when_wechat_has_exited(self):
        with mock.patch.object(runtime_cli, "_try_status", return_value={"ok": False, "overall": "degraded"}):
            out = io.StringIO()
            with redirect_stdout(out):
                code = runtime_cli.main(["status"])
        self.assertEqual(code, 1)
        self.assertFalse(json.loads(out.getvalue())["ok"])

    def test_runtime_cli_has_reload_command(self):
        self.assertEqual(build_parser().parse_args(["reload"]).command, "reload")

    def test_atspi_commands_cannot_bypass_version_gate(self):
        with mock.patch.object(
            cli,
            "check_client_version",
            side_effect=VersionGateError("wrong version"),
        ), mock.patch.object(cli, "AtspiWechat") as atspi_type:
            out = io.StringIO()
            with redirect_stdout(out):
                code = cli.main(["--atspi-status", "--atspi-chat", "文件传输助手"])
        self.assertEqual(code, 2)
        atspi_type.assert_not_called()
        self.assertFalse(json.loads(out.getvalue())["ok"])

    def test_self_check_separates_version_from_bridge_ready(self):
        info = ClientInfo(executable="/usr/bin/wechat", version="4.1.13.29")
        with mock.patch.object(cli, "check_client_version", return_value=info), \
             mock.patch.object(cli, "AtspiWechat") as atspi_type:
            atspi_type.return_value.inspect.return_value = {
                "ok": False,
                "ready": False,
                "reason": "application_missing",
            }
            out = io.StringIO()
            with redirect_stdout(out):
                code = cli.main(["--self-check"])
        payload = json.loads(out.getvalue())
        self.assertEqual(code, 3)
        self.assertTrue(payload["versionSupported"])
        self.assertFalse(payload["bridgeReady"])
        self.assertFalse(payload["supported"])
        self.assertEqual(payload["reason"], "application_missing")

    def test_uncertain_send_is_not_reported_as_success(self):
        info = ClientInfo(executable="/usr/bin/wechat", version="4.1.13.29")
        with mock.patch.object(cli, "check_client_version", return_value=info), \
             mock.patch.object(cli, "AtspiWechat") as atspi_type:
            atspi_type.return_value.send_text.return_value = SendResult(
                status="uncertain",
                reason="composer_not_clear",
                target="文件传输助手",
            )
            out = io.StringIO()
            with redirect_stdout(out):
                code = cli.main([
                    "--atspi-send", "marker",
                    "--atspi-chat", "文件传输助手",
                    "--confirm-send",
                    "--submit-method", "mouse",
                ])
        payload = json.loads(out.getvalue())
        self.assertEqual(code, 3)
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["status"], "uncertain")


if __name__ == "__main__":
    unittest.main()
