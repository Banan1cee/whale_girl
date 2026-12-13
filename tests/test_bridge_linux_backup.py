import json
import tempfile
import unittest
from pathlib import Path

from bridge_linux.backup import BackupError, BackupManager


class LinuxBackupTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="whale-linux-backup-"))
        self.data = self.root / "data"
        self.config = self.root / "config"
        (self.data / "personas").mkdir(parents=True)
        (self.data / "memory").mkdir()
        (self.data / "plugins" / "demo").mkdir(parents=True)
        (self.data / "runtime-state" / "locks").mkdir(parents=True)
        (self.data / "logs").mkdir()
        self.config.mkdir()
        (self.data / "personas" / "p.json").write_text('{"name":"Alice"}', "utf-8")
        (self.data / "memory" / "m.json").write_text('{"note":"keep"}', "utf-8")
        (self.data / "plugins" / "demo" / "settings.json").write_text('{"enabled":true}', "utf-8")
        (self.data / "runtime-state" / "cursor.json").write_text('{"cursor":1}', "utf-8")
        (self.data / "runtime-state" / "locks" / "old.lock").write_text("lock", "utf-8")
        (self.data / "logs" / "private.log").write_text("secret", "utf-8")
        (self.config / "config.json").write_text(json.dumps({
            "deepseek": {"apiKey": "hidden"},
            "server": {"port": 8787},
        }), "utf-8")
        self.manager = BackupManager(data_root=self.data, config_root=self.config)

    def test_backup_redacts_secrets_and_skips_logs_and_locks(self):
        archive = self.root / "snapshot.tar.gz"
        report = self.manager.create(archive)
        self.assertTrue(report["ok"])
        inspection = self.manager.inspect(archive)
        names = {entry["path"] for entry in inspection["manifest"]["entries"]}
        self.assertIn("config/config.json", names)
        self.assertIn("personas/p.json", names)
        self.assertNotIn("logs/private.log", names)
        self.assertNotIn("runtime-state/locks/old.lock", names)
        self.assertNotIn("hidden", json.dumps(inspection, ensure_ascii=False))

    def test_restore_requires_confirmation_and_keeps_rollback(self):
        archive = self.root / "snapshot.tar.gz"
        self.manager.create(archive)
        with self.assertRaises(BackupError):
            self.manager.restore(archive, self.root / "target")
        config_target = self.root / "restored-config"
        result = self.manager.restore(
            archive,
            self.root / "target",
            confirm=True,
            target_config_root=config_target,
        )
        self.assertTrue(result["ok"])
        self.assertTrue(Path(result["rollback"]).is_dir())
        restored = self.root / "target" / "personas" / "p.json"
        self.assertEqual(restored.read_text("utf-8"), '{"name":"Alice"}')
        restored_config = json.loads((config_target / "config.json").read_text("utf-8"))
        self.assertEqual(restored_config["deepseek"]["apiKey"], "[REDACTED]")


if __name__ == "__main__":
    unittest.main()
