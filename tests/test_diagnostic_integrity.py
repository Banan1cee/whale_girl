"""诊断只读进程令牌，不改权限或目录标签。"""
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch


class DiagnosticIntegrityTests(unittest.TestCase):
    def test_bridge_compares_its_own_token_to_the_verified_client(self):
        from bridge import process_integrity as tokens
        for bridge, wechat, blocked in (
            ('low', 'medium', True), ('medium', 'high', True),
            ('medium', 'medium', False), ('high', 'medium', False),
            ('unknown', 'medium', False), ('medium', 'unknown', False),
        ):
            with self.subTest(bridge=bridge, wechat=wechat), patch.object(
                    tokens, 'integrity', side_effect=[bridge, wechat]) as read:
                self.assertEqual(tokens.bridge_integrity(9876), {
                    'bridge_integrity': bridge, 'wechat_integrity': wechat,
                    'permission_mismatch': blocked,
                })
                self.assertEqual([c.args[0] for c in read.call_args_list], [os.getpid(), 9876])

    def test_invalid_or_missing_pid_does_not_probe_an_unverified_process(self):
        from bridge import process_integrity as tokens
        for pid in (0, -1, False, True, None, '12', 2**32):
            with self.subTest(pid=pid), patch.object(tokens, 'integrity', return_value='low') as read:
                result = tokens.bridge_integrity(pid)
                read.assert_called_once_with(os.getpid())
                self.assertEqual(result['wechat_integrity'], 'unknown')
                self.assertFalse(result['permission_mismatch'])

    def test_denied_token_read_cannot_break_heartbeat(self):
        from bridge import process_integrity as tokens
        with patch.object(tokens, 'integrity', side_effect=[PermissionError(), 'high']):
            result = tokens.bridge_integrity(9876)
        self.assertEqual(result['bridge_integrity'], 'unknown')
        self.assertFalse(result['permission_mismatch'])

    def test_integrity_report_only_contains_classifications(self):
        script = Path(__file__).resolve().parents[1] / 'bridge' / 'process_integrity.py'
        result = subprocess.run(
            [sys.executable, '-I', '-B', str(script), '0'], capture_output=True,
            timeout=8, check=False, encoding='utf-8',
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        status = json.loads(result.stdout)
        self.assertEqual(set(status), {'launcher', 'kernel'})
        self.assertEqual(status['kernel'], 'unknown')
        if os.name == 'nt':
            self.assertIn(status['launcher'], ('low', 'medium', 'high', 'system'))
        else:
            self.assertEqual(status['launcher'], 'unknown')

    def test_mandatory_label_classification_boundaries(self):
        from bridge.process_integrity import classify
        self.assertEqual([classify(value) for value in (0, 4096, 8191, 8192, 8448, 12288, 16384)],
                         ['low', 'low', 'low', 'medium', 'medium', 'high', 'system'])


if __name__ == '__main__':
    unittest.main()
