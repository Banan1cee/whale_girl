import json
import tempfile
import unittest
import tarfile
import io
from unittest import mock
from pathlib import Path

from bridge_linux.backup import BackupError, BackupManager


class LinuxBackupTests(unittest.TestCase):
    def test_failed_restore_rolls_back_both_config_and_data(self):
        import shutil
        archive = self.root / 'snapshot.tar.gz'
        self.manager.create(archive)
        (self.config / 'config.json').write_text('{"before":true}', 'utf-8')
        (self.data / 'personas' / 'p.json').write_text('{"old":true}', 'utf-8')
        original = shutil.copy2
        def copy(source, destination, *args, **kwargs):
            if 'whale-restore-' in str(source) and Path(destination) == self.data / 'personas' / 'p.json':
                raise OSError('fixture write failure')
            return original(source, destination, *args, **kwargs)
        with mock.patch('bridge_linux.backup.shutil.copy2', side_effect=copy):
            with self.assertRaises(OSError):
                self.manager.restore(archive, self.data, confirm=True, target_config_root=self.config)
        self.assertEqual((self.config / 'config.json').read_text('utf-8'), '{"before":true}')
        self.assertEqual((self.data / 'personas' / 'p.json').read_text('utf-8'), '{"old":true}')

    def test_real_layout_files_are_exported_and_queue_is_same_machine_only(self):
        for name in ('persona.json', 'settings.json', 'store.json', 'wechat-linux-ui-jobs.json'):
            (self.data / name).write_text('{"apiKey":"secret","value":1}', 'utf-8')
        for same_machine in (False, True):
            archive = self.root / ('local.tar.gz' if same_machine else 'portable.tar.gz')
            self.manager.create(archive, same_machine=same_machine)
            names = {entry['path'] for entry in self.manager.inspect(archive)['manifest']['entries']}
            self.assertTrue({'persona.json', 'settings.json', 'store.json'} <= names)
            self.assertEqual('wechat-linux-ui-jobs.json' in names, same_machine)
            with tarfile.open(archive) as packed:
                self.assertNotIn(b'secret', packed.extractfile('payload/settings.json').read())

    def test_tampered_content_fails_preflight_before_restore(self):
        original = self.root / 'original.tar.gz'
        broken = self.root / 'broken.tar.gz'
        self.manager.create(original)
        with tarfile.open(original) as source, tarfile.open(broken, 'w:gz') as target:
            for entry in source:
                data = source.extractfile(entry).read() if entry.isfile() else None
                if entry.name == 'payload/memory/m.json':
                    data = b'corrupt'
                    entry.size = len(data)
                target.addfile(entry, io.BytesIO(data) if data is not None else None)
        with self.assertRaises(BackupError) as raised:
            self.manager.preflight(broken)
        self.assertEqual(raised.exception.code, 'backup_checksum_mismatch')

    def test_restore_does_not_rename_between_config_and_data_volumes(self):
        archive = self.root / 'snapshot.tar.gz'
        self.manager.create(archive)
        with mock.patch.object(Path, 'replace', side_effect=OSError('cross-device link')):
            result = self.manager.restore(archive, self.data, confirm=True, target_config_root=self.config)
        self.assertTrue(result['ok'])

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
        self.assertEqual(restored_config["deepseek"]["apiKey"], "")

    def test_portable_restore_leaves_no_placeholder_credentials(self):
        settings = self.data / 'settings.json'
        settings.write_text(json.dumps({'providers': [{'apiKey': 'fixture-key'}],
            'token': 'fixture-token', 'name': 'keep'}), 'utf-8')
        archive = self.root / 'portable.tar.gz'
        self.manager.create(archive)
        self.manager.restore(archive, confirm=True)
        restored = json.loads(settings.read_text('utf-8'))
        self.assertFalse(restored['providers'][0]['apiKey'])
        self.assertFalse(restored['token'])
        self.assertEqual(restored['name'], 'keep')


if __name__ == "__main__":
    unittest.main()
