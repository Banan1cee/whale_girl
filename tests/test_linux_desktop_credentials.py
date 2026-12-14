"""Verify internal streaming credentials against the actual startup shell."""

import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest


@unittest.skipUnless(os.name == 'posix' and shutil.which('sh'), 'requires POSIX shell')
class DesktopCredentialsTest(unittest.TestCase):
    def test_generated_password_overrides_base_image_default(self):
        script = Path(__file__).resolve().parents[1] / 'installer/linux/selkies/start.sh'
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            executable = root / 'selkies'
            executable.write_text('#!/bin/sh\n'
                                  'test -z "${PASSWD:-}" || exit 9\n'
                                  'test -s "$SELKIES_BASIC_AUTH_PASSWORD_FILE" || exit 10\n'
                                  'test "$SELKIES_BASIC_AUTH_USER" = whale || exit 11\n'
                                  'printf "%s\\n" "$@"\n')
            executable.chmod(0o700)
            env = {key: value for key, value in os.environ.items()
                   if not key.startswith('SELKIES_') and key not in {'PASSWORD', 'PASSWD'}}
            env.update(PATH=str(root) + os.pathsep + env['PATH'], DISPLAY=':99',
                       XDG_RUNTIME_DIR=str(root), PASSWD='base-image-default')
            result = subprocess.run(['sh', str(script)], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            password = root / 'whale-girl/selkies.password'
            self.assertEqual(stat.S_IMODE(password.stat().st_mode), 0o600)
            self.assertRegex(password.read_text(), r'^[a-f0-9]{64}\n$')
            self.assertNotIn(password.read_text().strip(), result.stdout)
            self.assertIn('--addr=127.0.0.1', result.stdout)
            self.assertIn('--subfolder=console/desktop', result.stdout)
            first = password.read_text()
            subprocess.run(['sh', str(script)], env=env, check=True, capture_output=True)
            self.assertNotEqual(password.read_text(), first)


if __name__ == '__main__':
    unittest.main()
