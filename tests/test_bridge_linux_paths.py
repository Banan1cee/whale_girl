import os
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux import paths


ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / "artifacts" / "bridge-linux-tests"


@unittest.skipUnless(sys.platform == "linux", "requires Linux file permissions")
class BridgeLinuxPathTests(unittest.TestCase):
    def test_port_file_is_read_from_xdg_data_home(self):
        work = ARTIFACTS / f"port-{time.time_ns()}"
        work.mkdir(parents=True)
        (work / "server-port.txt").write_text("4567", "utf-8")
        with mock.patch.dict(os.environ, {
            "WHALE_DATA_HOME": str(work),
            "WHALE_CONFIG_HOME": str(work / "config"),
        }, clear=False):
            os.environ.pop("WHALE_BOT_URL", None)
            os.environ.pop("WHALE_KERNEL_PORT", None)
            os.environ.pop("WHALE_KERNEL_PORT_FILE", None)
            self.assertEqual(paths.kernel_base_url(), "http://127.0.0.1:4567")

    def test_explicit_kernel_port_wins_over_port_file(self):
        work = ARTIFACTS / f"port-env-{time.time_ns()}"
        work.mkdir(parents=True)
        (work / "server-port.txt").write_text("4567", "utf-8")
        with mock.patch.dict(os.environ, {
            "WHALE_DATA_HOME": str(work),
            "WHALE_CONFIG_HOME": str(work / "config"),
            "WHALE_KERNEL_PORT": "4899",
        }, clear=False):
            os.environ.pop("WHALE_BOT_URL", None)
            os.environ.pop("WHALE_KERNEL_PORT_FILE", None)
            self.assertEqual(paths.kernel_base_url(), "http://127.0.0.1:4899")

    def test_db_cache_is_private_under_xdg_runtime_dir(self):
        work = ARTIFACTS / f"runtime-{time.time_ns()}"
        work.mkdir(parents=True)
        with mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(work)}, clear=False):
            root = paths.db_cache_root()
        self.assertEqual(root.stat().st_mode & 0o777, 0o700)
        self.assertTrue(str(root).startswith(str(work)))

    def test_outbox_lives_under_xdg_data_home(self):
        work = ARTIFACTS / f"outbox-path-{time.time_ns()}"
        work.mkdir(parents=True)
        with mock.patch.dict(os.environ, {"WHALE_DATA_HOME": str(work)}, clear=False):
            path = paths.bridge_outbox_file()
        self.assertEqual(path.parent, work)
        self.assertEqual(path.parent.stat().st_mode & 0o777, 0o700)

    def test_non_loopback_kernel_url_is_rejected(self):
        with mock.patch.dict(os.environ, {
            "WHALE_BOT_URL": "http://192.168.1.2:8787",
        }, clear=False):
            with self.assertRaises(ValueError):
                paths.kernel_base_url()


if __name__ == "__main__":
    unittest.main()
