import tempfile
import unittest
from pathlib import Path

from bridge_linux.backup import BackupManager
from bridge_linux.migration import MigrationError, MigrationManager


class LinuxMigrationTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="whale-linux-migration-"))
        self.data = self.root / "data"
        self.config = self.root / "config"
        (self.data / "personas").mkdir(parents=True)
        (self.data / "personas" / "p.json").write_text("{}", "utf-8")
        self.config.mkdir()
        self.backup = BackupManager(data_root=self.data, config_root=self.config)
        self.archive = self.root / "source.tar.gz"
        self.backup.create(self.archive, platform="windows")
        self.manager = MigrationManager(self.backup)

    def test_all_required_round_trip_paths_are_recognized(self):
        routes = [
            ("windows", "ubuntu-desktop"),
            ("windows", "docker"),
            ("ubuntu-desktop", "docker"),
            ("docker", "native-server"),
            ("native-server", "docker"),
            ("docker-headless", "docker-browser"),
            ("docker-browser", "docker-headless"),
        ]
        for source, target in routes:
            report = self.manager.preflight(self.archive, source=source, target=target)
            self.assertEqual(report["route"]["source"], source)
            self.assertEqual(report["route"]["target"], target)
            self.assertTrue(report["requiresReauthorization"])
            self.assertFalse(report["autoSend"])

    def test_running_source_or_unknown_route_is_rejected(self):
        with self.assertRaises(MigrationError):
            self.manager.preflight(
                self.archive,
                source="windows",
                target="docker",
                running_instances=1,
            )
        with self.assertRaises(MigrationError):
            self.manager.preflight(self.archive, source="windows", target="unknown")


if __name__ == "__main__":
    unittest.main()
