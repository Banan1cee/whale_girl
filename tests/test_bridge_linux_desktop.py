"""桌面启动器的离线配置和等待客户端回归，不接触本机微信。"""

import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from bridge_linux import cli, daemon, version_gate
from bridge_linux.supervisor import RuntimeLock, load_supervisor

ROOT = Path(__file__).resolve().parents[1]


class DesktopStartupTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        self.config = home / 'config' / 'config.json'
        self.config.parent.mkdir()
        self.config.write_text('{"linux":{"profile":"desktop"}}', encoding='utf-8')
        env = mock.patch.dict(
            os.environ,
            {
                'WHALE_DATA_HOME': str(home / 'user'),
                'WHALE_CONFIG_HOME': str(self.config.parent),
                'XDG_RUNTIME_DIR': str(home / 'run'),
                'WHALE_ROOT': str(ROOT),
                'WHALE_LINUX_PROFILE': 'desktop',
                'WHALE_DESKTOP_IPC': '1',
                'WHALE_BOT_URL': '',
            },
        )
        env.start()
        self.addCleanup(env.stop)

    def save(self, payload):
        stream = io.StringIO()
        with redirect_stdout(stream), mock.patch('sys.stdin', io.StringIO(json.dumps(payload))):
            code = cli.main(['desktop-save'])
        return code, json.loads(stream.getvalue())

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 文件权限')
    def test_first_offline_save_creates_private_runtime_before_the_lock(self):
        previous = os.umask(0o022)
        try:
            code, result = self.save({'path': '/api/config', 'body': {'patch': {'reminder.maxPerDay': 4}}})
        finally:
            os.umask(previous)
        self.assertEqual(code, 0, result)
        runtime = cli.runtime_home()
        for path in (runtime, runtime.parent):
            self.assertEqual(path.stat().st_mode & 0o777, 0o700)

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 文件权限')
    def test_new_desktop_config_is_private_even_with_regular_umask(self):
        directory = self.config.parent.parent / 'new-config'
        request = {'path': '/api/config', 'body': {'patch': {'reminder.maxPerDay': 3}}}
        result = subprocess.run(
            [ROOT / 'linux/bin/whale-linux', 'desktop-save'],
            env={**os.environ, 'WHALE_CONFIG_HOME': str(directory)},
            umask=0o022,
            input=json.dumps(request),
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual((directory / 'config.json').stat().st_mode & 0o777, 0o600)
        self.assertEqual(directory.stat().st_mode & 0o777, 0o700)

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 文件权限')
    def test_save_and_launch_reject_an_existing_public_runtime(self):
        runtime = cli.runtime_home()
        runtime.parent.mkdir(mode=0o700)
        runtime.mkdir()
        runtime.chmod(0o755)
        code, result = self.save({'path': '/api/config', 'body': {'patch': {'reminder.maxPerDay': 4}}})
        self.assertEqual(code, 1)
        self.assertEqual(result['error']['code'], 'PermissionError')
        with (
            mock.patch.object(cli.subprocess, 'Popen', side_effect=AssertionError('unexpected spawn')),
            self.assertRaises(PermissionError),
        ):
            cli._start_detached()
        self.assertEqual(runtime.stat().st_mode & 0o777, 0o755)
        self.assertEqual(list(runtime.iterdir()), [])

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 本地 IPC 路径和权限')
    def test_offline_save_reuses_the_profile_validation_and_data_lock(self):
        initial = self.config.read_bytes()
        self.assertEqual(
            self.save({'path': '/api/config', 'body': {'patch': {'server.allowRemote': True}}})[0], 1
        )
        self.assertEqual(self.save({'path': '/api/bridge/heartbeat', 'body': {}})[0], 1)
        self.assertEqual(initial, self.config.read_bytes())
        request = {
            'path': '/api/config',
            'body': {'patch': {'reminder.maxPerDay': 7}},
            'expectedConfigSource': 'primary',
        }
        if sys.platform.startswith('linux'):
            with RuntimeLock():
                code, result = self.save(request)
                self.assertEqual(code, 1)
                self.assertEqual(result['error']['code'], 'runtime_already_running')
        self.assertEqual(self.save({**request, 'expectedConfigSource': 'legacy'})[0], 1)
        self.assertEqual(initial, self.config.read_bytes())
        code, result = self.save(request)
        self.assertEqual(code, 0, result)
        self.assertEqual(result['configSource'], 'primary')
        self.assertEqual(json.loads(self.config.read_text())['reminder']['maxPerDay'], 7)

    def test_doctor_reports_desktop_prerequisites_as_booleans_when_offline(self):
        with (
            mock.patch.dict(os.environ, {'DISPLAY': '', 'DBUS_SESSION_BUS_ADDRESS': ''}),
            mock.patch('shutil.which', side_effect=lambda name: '/bin/' + name if name == 'paplay' else None),
        ):
            report = cli.command_doctor(None)
        self.assertFalse(report['ok'])
        checks = report['desktopChecks']
        self.assertTrue(all(type(value) is bool for value in checks.values()))
        self.assertTrue(checks['paplay'])
        for key in ['display', 'dbus', 'runtime', 'wechat', 'pactl', 'ffprobe']:
            self.assertFalse(checks[key], key)

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 本地 IPC 路径和权限')
    def test_stopped_kernel_can_load_the_local_sticker_library(self):
        runtime = load_supervisor(ROOT)
        result = runtime.dispatch('config-read', {'path': '/api/stickers/status'})
        self.assertTrue(result['ok'])
        self.assertTrue(result['emotions'])
        comments = runtime.dispatch('config-read', {'path': '/api/moments/auto-comment'})
        self.assertIn('settings', comments)
        self.assertNotIn('status', comments)
        self.assertFalse(runtime._components)

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 本地 IPC 路径和权限')
    def test_start_waits_for_the_kernel_and_bridge_not_only_the_socket(self):
        kernel = {'pid': 12, 'running': True, 'state': 'running'}
        bridge = {'pid': 13, 'running': True, 'state': 'waiting-client'}
        ready = {
            'profile': 'desktop',
            'overall': 'degraded',
            'components': {'kernel': kernel, 'bridge': bridge},
        }
        starting = {**ready, 'components': {'kernel': {**kernel, 'state': 'starting'}}}
        with (
            mock.patch.object(cli.subprocess, 'Popen') as launch,
            mock.patch.object(cli, '_try_status', side_effect=[starting, ready]),
            mock.patch.object(cli.time, 'sleep'),
        ):
            launch.return_value.poll.return_value = None
            self.assertEqual(cli._start_detached(), ready)

    def test_attached_desktop_waits_without_faking_an_online_bridge(self):
        client = version_gate.ClientInfo('/usr/bin/wechat', version_gate.SUPPORTED_WECHAT_VERSION)
        with (
            mock.patch.object(sys, 'argv', ['bridge_linux', '--supervised']),
            mock.patch.object(daemon, 'STOP', False),
            mock.patch.object(
                daemon,
                'check_client_version',
                side_effect=[version_gate.ClientMissingError('missing'), client],
            ) as check,
            mock.patch.object(daemon.time, 'sleep'),
            mock.patch.object(daemon, '_write_private_json') as write,
        ):
            self.assertIs(daemon.wait_for_client({'linux': {'profile': 'desktop'}}), client)
        self.assertEqual(check.call_count, 2)
        marker = write.call_args.args[1]
        self.assertEqual(marker['state'], 'waiting-client')
        self.assertFalse(marker['bridgeReady'])
        self.assertNotIn('account', marker)

    def test_managed_sessions_and_incompatible_clients_still_fail_closed(self):
        for mode, failure in [
            ('managed', version_gate.ClientMissingError('missing')),
            ('attached', version_gate.VersionGateError('unsupported')),
        ]:
            with (
                mock.patch.object(sys, 'argv', ['bridge_linux', '--supervised']),
                mock.patch.object(daemon, 'check_client_version', side_effect=failure),
                mock.patch.object(daemon.time, 'sleep', side_effect=AssertionError('unexpected retry')),
                self.assertRaises(version_gate.VersionGateError),
            ):
                daemon.wait_for_client({'linux': {'profile': 'desktop', 'wechat': {'mode': mode}}})

    def test_stopping_while_waiting_for_wechat_exits_normally(self):
        with (
            mock.patch.object(daemon, 'STOP', True),
            mock.patch.object(daemon.signal, 'signal'),
            mock.patch.object(daemon, 'load_config', return_value={}),
            mock.patch.object(daemon, '_endpoint'),
            mock.patch.object(daemon.KernelEndpoint, 'consume', return_value=object()),
        ):
            self.assertEqual(daemon.run(), 0)
            with mock.patch.object(daemon, 'wait_for_client', return_value=object()):
                self.assertEqual(daemon.run(), 0)
