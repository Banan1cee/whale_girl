"""诊断只读进程令牌，不改权限或目录标签。"""
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest


class DiagnosticIntegrityTests(unittest.TestCase):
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
