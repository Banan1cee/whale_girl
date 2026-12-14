import tempfile
import unittest
from pathlib import Path
import sqlite3

from bridge_linux.catalog import ChatCatalog, contacts_from_workdir
from bridge_linux.navigator import Navigator
from bridge_linux.runtime_control import ControlLease


class FakeAdapter:
    def __init__(self):
        self.current = "Other"
        self.selected = "Other"
        self.visible = ["Other", "Target"]
        self.searched = []

    def current_title(self):
        return self.current

    def selected_row(self):
        return self.selected

    def visible_titles(self):
        return list(self.visible)

    def search(self, title):
        self.searched.append(title)
        if title == "Target":
            self.current = "Target"
            self.selected = "Target"
            return ["Target"]
        return []

    def scroll(self):
        return False


class LinuxNavigationTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="whale-linux-navigation-"))
        self.catalog = ChatCatalog.from_rows(
            [
                {"username": "wxid_target", "title": "Target"},
                {"username": "wxid_other", "title": "Other"},
            ],
            account="wxid_self",
        )
        self.target = self.catalog.resolve_username("wxid_target")

    def test_navigation_requires_current_title_and_selected_row(self):
        adapter = FakeAdapter()
        navigator = Navigator(
            self.catalog,
            adapter=adapter,
            control=ControlLease(self.root / "lease.json"),
        )
        result = navigator.select(self.target.stable_id)
        self.assertEqual(result.title, "Target")
        self.assertTrue(result.searched)
        self.assertEqual(adapter.searched, ["Target"])

    def test_duplicate_display_title_is_rejected(self):
        adapter = FakeAdapter()
        catalog = ChatCatalog.from_rows(
            [
                {"username": "wxid_one", "title": "Same"},
                {"username": "wxid_two", "title": "Same"},
            ],
            account="wxid_self",
        )
        navigator = Navigator(
            catalog,
            adapter=adapter,
            control=ControlLease(self.root / "lease.json"),
        )
        target = catalog.resolve_username("wxid_one")
        with self.assertRaises(Exception) as raised:
            navigator.select(target.stable_id)
        self.assertEqual(getattr(raised.exception, "code", ""), "target_ambiguous")

    def test_target_identifier_never_accepts_display_name(self):
        adapter = FakeAdapter()
        navigator = Navigator(
            self.catalog,
            adapter=adapter,
            control=ControlLease(self.root / "lease.json"),
        )
        with self.assertRaises(Exception) as raised:
            navigator.select("Target")
        self.assertEqual(getattr(raised.exception, "code", ""), "target_unknown")

    def test_contact_projection_is_read_only_and_deduplicated(self):
        contact_dir = self.root / "contact"
        contact_dir.mkdir()
        db = contact_dir / "contact.db"
        connection = sqlite3.connect(db)
        connection.execute("CREATE TABLE contact (username TEXT, remark TEXT, alias TEXT)")
        connection.executemany(
            "INSERT INTO contact VALUES (?, ?, ?)",
            [("wxid_a", "Alice", "a"), ("wxid_a", "Alice", "a"), ("wxid_b", "Bob", "")],
        )
        connection.commit()
        connection.close()
        rows = contacts_from_workdir(self.root)
        self.assertEqual([row["username"] for row in rows], ["wxid_a", "wxid_b"])
        self.assertEqual(rows[0]["title"], "Alice")


if __name__ == "__main__":
    unittest.main()
