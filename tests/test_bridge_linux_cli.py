import io
import json
import os
import socket
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from bridge_linux import __main__ as cli
from bridge_linux.cli import build_parser
from bridge_linux import cli as runtime_cli
from bridge_linux.atspi import SendResult
from bridge_linux.version_gate import ClientInfo, VersionGateError


class BridgeLinuxCliTests(unittest.TestCase):
    def init_in(self, folder, *options, root=None):
        env = {
            'WHALE_ROOT': str(root or Path(__file__).resolve().parents[1]),
            'WHALE_CONFIG_HOME': str(folder / 'config'),
            'WHALE_DATA_HOME': str(folder / 'data'),
            'XDG_RUNTIME_DIR': str(folder / 'run'),
        }
        with mock.patch.dict(os.environ, env, clear=True):
            result = runtime_cli.command_init(build_parser().parse_args(['init', *options]))
        target = folder / 'config' / 'config.json'
        self.assertEqual(Path(result['config']), target)
        if os.name == 'posix':
            self.assertEqual(target.stat().st_mode & 0o777, 0o600)
        return json.loads(target.read_text('utf-8'))

    def test_init_seeds_shared_template_before_applying_each_profile(self):
        template = Path(__file__).resolve().parents[1] / 'config' / 'config.example.json'
        defaults = json.loads(template.read_text('utf-8-sig'))
        defaults.pop('linux', None)
        for profile in ('server-headless', 'server-browser', 'desktop'):
            with self.subTest(profile=profile), tempfile.TemporaryDirectory() as folder:
                config = self.init_in(Path(folder), '--profile', profile, '--force')
                linux = config.pop('linux')
                self.assertEqual(linux['profile'], profile)
                self.assertEqual(linux['browserDesktop'], profile == 'server-browser')
                self.assertEqual(linux['web']['enabled'], profile != 'desktop')
                self.assertEqual(config.keys(), defaults.keys())
                self.assertTrue(config == defaults, 'non-Linux settings must match the desktop template')
                self.assertIs(config['wechat']['linuxSendEnabled'], False)

    def test_init_auto_detects_server_without_using_desktop_profile_from_template(self):
        with tempfile.TemporaryDirectory() as folder:
            config = self.init_in(Path(folder))
            self.assertEqual(config['linux']['profile'], 'server-headless')

    def test_init_preserves_existing_partial_or_empty_config_even_with_force(self):
        for previous in ({}, {'chat': {'historyTurns': 37}, 'group': {'cooldownSec': 113}}):
            with self.subTest(keys=tuple(previous)), tempfile.TemporaryDirectory() as folder:
                target = Path(folder) / 'config' / 'config.json'
                target.parent.mkdir()
                target.write_text(json.dumps(previous), encoding='utf-8')
                saved = self.init_in(Path(folder), '--profile', 'server-browser', '--force')
                self.assertEqual(saved.pop('linux')['profile'], 'server-browser')
                self.assertEqual(saved, previous)

    def test_init_does_not_write_an_incomplete_config_on_invalid_template(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder) / 'bundle'
            (root / 'config').mkdir(parents=True)
            (root / 'config' / 'config.example.json').write_text('{', encoding='utf-8')
            with self.assertRaises(runtime_cli.ProfileError) as caught:
                self.init_in(Path(folder), root=root)
            self.assertEqual(caught.exception.code, 'config_invalid_json')
            self.assertFalse((Path(folder) / 'config' / 'config.json').exists())

    def test_desktop_entry_releases_only_a_previous_installation(self):
        client = mock.Mock()
        client.socket_path.is_symlink.return_value = False
        client.socket_path.is_socket.return_value = True
        client.socket_path.exists.side_effect = [True, True, False]
        current = {'profile': 'desktop', 'pid': os.getpid()}
        client.request.side_effect = [current, current, {'stopping': True}]
        with mock.patch.object(runtime_cli, '_runtime_client', return_value=client), \
                mock.patch.object(Path, 'samefile', side_effect=[True, False]):
            self.assertTrue(runtime_cli.command_desktop_prepare(None)['ok'])
            client.request.assert_called_once_with('status')
            self.assertTrue(runtime_cli.command_desktop_prepare(None)['ok'])
        client.request.assert_called_with('retire-desktop', {'pid': os.getpid()})

    def test_desktop_entry_never_falls_back_to_an_unconditional_stop(self):
        client = mock.Mock()
        client.socket_path.is_symlink.return_value = False
        client.socket_path.is_socket.return_value = True
        client.request.side_effect = [
            {'profile': 'desktop', 'pid': os.getpid()},
            runtime_cli.ControlError('control_action_invalid', 'older runtime'),
        ]
        with mock.patch.object(runtime_cli, '_runtime_client', return_value=client), \
                mock.patch.object(Path, 'samefile', return_value=False):
            with self.assertRaises(runtime_cli.ControlError):
                runtime_cli.command_desktop_prepare(None)
        self.assertEqual([call.args[0] for call in client.request.call_args_list], ['status', 'retire-desktop'])

    @unittest.skipUnless(os.name == "posix" and hasattr(socket, "AF_UNIX"), "Unix sockets only")
    def test_desktop_entry_clears_only_the_abandoned_default_socket_under_runtime_lock(self):
        with tempfile.TemporaryDirectory() as folder, \
                mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(Path(folder).resolve())}), \
                mock.patch('bridge_linux.runtime_control.read_private_text', return_value='test'):
            path = runtime_cli.runtime_home() / 'runtime.sock'
            path.parent.mkdir(mode=0o700)
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as old:
                old.bind(str(path))
                path.chmod(0o600)
            client = runtime_cli.ControlClient(socket_path=path)
            with mock.patch.object(runtime_cli, '_runtime_client', return_value=client):
                link = path.with_name('link')
                link.symlink_to(path)
                client.socket_path = link
                with self.assertRaises(runtime_cli.ControlError) as caught:
                    runtime_cli.command_desktop_prepare(None)
                self.assertEqual(caught.exception.code, 'control_socket_invalid')
                custom = path.with_name('custom.sock')
                path.rename(custom)
                client.socket_path = custom
                with self.assertRaises(runtime_cli.ControlError):
                    runtime_cli.command_desktop_prepare(None)
                self.assertTrue(custom.is_socket())
                custom.rename(path)
                client.socket_path = path
                with runtime_cli.RuntimeLock():
                    with self.assertRaises(runtime_cli.SupervisorError):
                        runtime_cli.command_desktop_prepare(None)
                    self.assertTrue(path.is_socket())
                self.assertTrue(runtime_cli.command_desktop_prepare(None)['ok'])
                self.assertFalse(path.exists(), 'Flutter only starts a new runtime when its socket is absent')

    @unittest.skipUnless(os.name == 'posix' and hasattr(socket, 'AF_UNIX'), 'Unix sockets only')
    def test_desktop_entry_never_unlinks_a_replaced_socket(self):
        with tempfile.TemporaryDirectory() as folder, \
                mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(Path(folder).resolve())}):
            path = runtime_cli.runtime_home() / 'runtime.sock'
            path.parent.mkdir(mode=0o700)
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as old:
                old.bind(str(path))
                path.chmod(0o600)
            client = runtime_cli.ControlClient(socket_path=path)

            def replaced(_action):
                path.rename(path.with_name('old'))
                path.write_text('do not touch')
                raise runtime_cli.ControlError('runtime_unavailable', 'refused') from ConnectionRefusedError()

            with mock.patch.object(runtime_cli, '_runtime_client', return_value=client), \
                    mock.patch.object(client, 'request', side_effect=replaced):
                with self.assertRaises(runtime_cli.ControlError):
                    runtime_cli.command_desktop_prepare(None)
            self.assertEqual(path.read_text(), 'do not touch')

    def test_desktop_entry_fails_closed_on_unresponsive_control(self):
        client = mock.Mock()
        client.socket_path.is_symlink.return_value = False
        error = runtime_cli.ControlError('runtime_unavailable', 'timeout')
        error.__cause__ = TimeoutError()
        client.request.side_effect = error
        with mock.patch.object(runtime_cli, '_runtime_client', return_value=client):
            with self.assertRaises(runtime_cli.ControlError) as caught:
                runtime_cli.command_desktop_prepare(None)
        self.assertIs(caught.exception, error)
        client.request.assert_called_once_with('status')

    def test_cli_start_uses_the_new_directory_after_releasing_an_idle_desktop(self):
        current = {'profile': 'desktop', 'pid': os.getpid()}
        client = mock.Mock()
        client.socket_path.exists.return_value = False
        client.socket_path.is_symlink.return_value = False
        client.request.return_value = {'stopping': True}
        with mock.patch.object(runtime_cli, '_runtime_client', return_value=client), \
                mock.patch.object(runtime_cli, '_try_status', return_value=current), \
                mock.patch.object(Path, 'samefile', return_value=False), \
                mock.patch.object(runtime_cli, '_start_detached', return_value={'pid': 789}) as start:
            result = runtime_cli.command_start(build_parser().parse_args(['start']))
        client.request.assert_called_once_with('retire-desktop', {'pid': os.getpid()})
        start.assert_called_once_with()
        self.assertEqual(result['status'], {'pid': 789})

    def test_server_cli_does_not_finish_startup_on_control_socket_alone(self):
        for profile in ('server-headless', 'server-browser'):
            self.assertFalse(runtime_cli._startup_complete({'profile': profile, 'overall': 'degraded'}))
            self.assertTrue(runtime_cli._startup_complete({'profile': profile, 'overall': 'running'}))

    def test_start_does_not_mark_an_incomplete_server_already_healthy(self):
        current = {'overall': 'degraded', 'profile': 'server-headless',
                   'components': {'kernel': {'running': True, 'state': 'starting'}}}
        with mock.patch.object(runtime_cli, '_try_status', return_value=current):
            result = runtime_cli.command_start(build_parser().parse_args(['start']))
        self.assertTrue(result['alreadyRunning'])
        self.assertFalse(result['ok'])

    def test_management_commands_can_wait_for_a_login_probe_without_retrying_a_write(self):
        for argv, action in [(['diagnostics'], 'diagnostics'), (['pairing'], 'pairing-create'),
                             (['pairing', '--revoke'], 'pairing-revoke')]:
            with self.subTest(action=action), mock.patch.object(runtime_cli, '_runtime_client') as factory:
                args = build_parser().parse_args(argv)
                args.func(args)
                self.assertGreaterEqual(factory.call_args.kwargs.get('timeout', 12), 40)
                factory.return_value.request.assert_called_once_with(action)

    def test_manual_control_waits_for_window_inspection_without_replaying_the_command(self):
        for action in ('control-claim', 'control-release', 'control-recover'):
            with self.subTest(action=action), mock.patch.object(runtime_cli, '_runtime_client') as factory:
                args = build_parser().parse_args([action])
                args.func(args)
                self.assertGreaterEqual(factory.call_args.kwargs.get('timeout', 12), 40)
                factory.return_value.request.assert_called_once_with(action, {'owner': 'cli'})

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
