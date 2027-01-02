import argparse
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from bridge_linux import cli
from bridge_linux.atspi import AtspiWechat

ROOT = Path(__file__).resolve().parents[1]


class DesktopDiagnosticsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.data = root / 'data'
        self.config = root / 'config'
        self.config.mkdir(mode=0o700)
        self.data.mkdir(mode=0o700)
        (self.config / 'config.json').write_text('{"linux":{"profile":"desktop"}}')
        env = patch.dict(
            os.environ,
            WHALE_DATA_HOME=str(self.data),
            WHALE_CONFIG_HOME=str(self.config),
            XDG_RUNTIME_DIR=str(root / 'runtime'),
            WHALE_ROOT=str(ROOT),
            WHALE_LINUX_PROFILE='desktop',
            WHALE_DESKTOP_IPC='0',
        )
        env.start()
        self.addCleanup(env.stop)

    def test_read_only_atspi_inspection_is_bound_to_one_process_and_does_not_expose_text(self):
        app = Mock()
        app.get_process_id.return_value = 42
        tree = Mock(title='private-chat', messages=['private-text'], search_inputs=())
        with (
            patch.object(AtspiWechat, 'find_application', return_value=app),
            patch('bridge_linux.atspi.inspect_wechat_tree', return_value=tree) as inspect,
            patch.object(AtspiWechat, 'send_text', side_effect=AssertionError('write')),
        ):
            self.assertEqual(cli._inspect_window(99), 'pid_changed')
            self.assertEqual(cli._inspect_window(-1), 'unconfirmed')
            inspect.assert_not_called()
            self.assertEqual(cli._inspect_window(42), 'ready')
            inspect.assert_called_once_with(app)
            app.get_process_id.side_effect = (42, 55)
            self.assertEqual(cli._inspect_window(42), 'pid_changed')

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux 进程锁和 shell 启动脚本')
    def test_reset_requires_confirmation_idle_supervisor_and_isolated_data(self):
        current = self.data / 'settings.json'
        current.write_text('{"model":"old"}')
        self.assertFalse(cli.command_desktop_reset(argparse.Namespace(confirm=False))['ok'])
        self.assertTrue(current.exists())
        cli._prepare_runtime()
        with cli.RuntimeLock():
            with self.assertRaises(cli.SupervisorError):
                cli.command_desktop_reset(argparse.Namespace(confirm=True))
        self.assertTrue(current.exists())
        p = subprocess.run(
            [ROOT / 'linux/bin/whale-linux', 'desktop-reset', '--confirm'],
            capture_output=True,
            text=True,
            timeout=16,
        )
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertTrue(json.loads(p.stdout)['ok'])
        self.assertFalse(current.exists())
        self.assertNotIn('old', p.stdout)

    def test_missing_audio_and_node_report_separately(self):
        with patch.object(cli, '_node_version', return_value=(False, 'v24.22.3')):
            self.assertFalse(cli._desktop_checks(False)['node'])
        with patch.object(cli, '_node_version', return_value=(True, 'v24.24.0')):
            self.assertTrue(cli._desktop_checks(False)['node'])
