import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux import version_gate
from bridge_linux import app_control
from bridge_linux.policy import assert_safe, scan_source
from bridge_linux.db import find_accounts, probable_key, scan_buffer


class FakeNode:
    def __init__(self, name="", role="", children=None, editable=False, action=False):
        self.name = name
        self.role = role
        self.children = children or []
        self.editable = editable
        self.action = action
        self.text = ""

    def get_child_count(self):
        return len(self.children)

    def get_child_at_index(self, index):
        return self.children[index]

    def get_role_name(self):
        return self.role

    def get_name(self):
        return self.name

    def get_editable_text_iface(self):
        return self if self.editable else None

    def get_text_iface(self):
        return self if self.editable else None

    def get_action_iface(self):
        return self if self.action else None

    def set_text_contents(self, text):
        self.text = text

    def do_action(self, _):
        self.text += " [sent]"


class BridgeLinuxTests(unittest.TestCase):
    def test_version_gate_accepts_exact_target(self):
        with mock.patch.object(version_gate.shutil, "which", return_value="/usr/bin/wechat"), \
             mock.patch.object(version_gate.os.path, "exists", return_value=True), \
             mock.patch.object(version_gate, "_dpkg_version", return_value="4.1.13.29"):
            self.assertEqual(version_gate.check_client_version().version, "4.1.13.29")

    def test_version_gate_rejects_unknown_version(self):
        with mock.patch.object(version_gate.shutil, "which", return_value="/usr/bin/wechat"), \
             mock.patch.object(version_gate.os.path, "exists", return_value=True), \
             mock.patch.object(version_gate, "_dpkg_version", return_value="4.1.14.1"):
            with self.assertRaises(version_gate.VersionGateError):
                version_gate.check_client_version()

    def test_find_accounts(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-db-"))
        account = root / "wxid_test"
        (account / "db_storage").mkdir(parents=True)
        self.assertEqual([item.account for item in find_accounts(root)], ["wxid_test"])

    def test_launch_wechat_enables_qt_accessibility(self):
        captured = {}

        class Proc:
            pid = 4321

        def fake_popen(args, **kwargs):
            captured["args"] = args
            captured["env"] = kwargs["env"]
            return Proc()

        with mock.patch.object(app_control.shutil, "which", return_value="/usr/bin/wechat"), \
             mock.patch.object(app_control.subprocess, "Popen", side_effect=fake_popen):
            self.assertEqual(app_control.launch_wechat(), 4321)
        self.assertEqual(captured["args"], ["/usr/bin/wechat"])
        self.assertEqual(captured["env"]["QT_LINUX_ACCESSIBILITY_ALWAYS_ON"], "1")
        self.assertEqual(captured["env"]["QT_ACCESSIBILITY"], "1")

    def test_linux_bridge_has_no_memory_or_injection_access(self):
        root = Path(__file__).resolve().parents[1] / "bridge_linux"
        self.assertEqual(scan_source(root), [])
        assert_safe(root)

    def test_read_only_memory_scan_finds_candidate_without_injection(self):
        key = bytes(range(32))
        self.assertTrue(probable_key(key))
        pages = {"message/message_0.db": b"x" * 4096}

        def verifier(candidate, _page):
            return candidate == key

        self.assertEqual(scan_buffer(b"noiseXXX" + key + b"tail", pages, verifier), {"message/message_0.db": key})

    def test_policy_rejects_memory_write_api(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-policy-"))
        (root / "evil.py").write_text("WriteProcessMemory(None, None, None, 0, None)\n", "utf-8")
        self.assertTrue(scan_source(root))


if __name__ == "__main__":
    unittest.main()
