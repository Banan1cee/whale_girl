import tempfile
import unittest
from pathlib import Path
import sqlite3
from unittest import mock
from types import SimpleNamespace

from bridge_linux.catalog import ChatCatalog, contacts_from_workdir
from bridge_linux.navigator import Navigator, AtspiNavigationAdapter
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
    def test_slow_ui_submission_retains_job_ownership_for_readback(self):
        from bridge_linux.ui_jobs import UiJobStore
        from bridge_linux.readback import baseline
        now = [1000.0]
        jobs = UiJobStore(self.root / 'slow-jobs.json', clock=lambda: now[0])
        nav = Navigator(self.catalog, adapter=FakeAdapter(), jobs=jobs,
                        control=ControlLease(self.root / 'slow-lease.json'), clock=lambda: now[0])
        def submit(text, title):
            now[0] += 40
            self.assertEqual(jobs.snapshot()['jobs'][0]['status'], 'sending')
            return SimpleNamespace(status='sent')
        row = {'sort_seq':1,'create_time':1,'local_id':1,'shard':'message_0.db',
               'content':'hello','sender_username':'self','username':self.target.username}
        result = nav.send_once(stable_id=self.target.stable_id, bubbles=['hello'], own_username='self',
            idempotency_key='slow-ui', capture_baseline=lambda:baseline([]),
            read_after=lambda:[row], submit=submit)
        self.assertEqual(result['job']['status'], 'confirmed')

    def test_repeated_uncertain_request_only_reads_database_and_never_submits(self):
        from bridge_linux.ui_jobs import UiJobStore
        from bridge_linux.readback import baseline
        jobs = UiJobStore(self.root / 'retry-jobs.json')
        target = self.target
        job = jobs.create(target_id=target.stable_id, target_title=target.title, bubbles=['hello'],
            baseline={'cursor':[0,0,0,''],'messageKeys':[]}, idempotency_key='uncertain')
        jobs.claim(job['id'],'writer')
        jobs.mark_sending(job['id'],'writer',submit_method='atspi')
        jobs.complete(job['id'],'writer',status='uncertain',reason='timeout')
        adapter = mock.Mock()
        nav = Navigator(self.catalog,adapter=adapter,jobs=jobs,control=ControlLease(self.root/'retry-lease.json'))
        row = {'sort_seq':1,'create_time':1,'local_id':1,'shard':'message_0.db',
               'content':'hello','sender_username':'self','username':target.username}
        submit = mock.Mock()
        result = nav.send_once(stable_id=target.stable_id,bubbles=['hello'],own_username='self',
            idempotency_key='uncertain',capture_baseline=lambda:baseline([]),read_after=lambda:[row],submit=submit)
        self.assertEqual(result['job']['status'],'confirmed')
        submit.assert_not_called()
        adapter.search.assert_not_called()

    def test_row_without_click_action_uses_verified_foreground_geometry(self):
        client = mock.Mock()
        application = client.find_application.return_value
        application.get_process_id.return_value = 123
        row = SimpleNamespace(path=(0, 1, 0), node=object(), role='list item', name='Target\npreview')
        frame = SimpleNamespace(path=(0,), node=object(), role='frame')
        adapter = AtspiNavigationAdapter(client)
        with mock.patch.object(adapter, '_rows', return_value=[row]), \
             mock.patch('bridge_linux.atspi._click_action_index', return_value=None), \
             mock.patch('bridge_linux.atspi._walk', return_value=[frame]), \
             mock.patch('bridge_linux.login._visible', return_value=True), \
             mock.patch('bridge_linux.atspi._bounds', side_effect=[(0, 0, 800, 600), (0, 0, 800, 600), (10, 30, 100, 40)]), \
             mock.patch('bridge_linux.x11.X11WindowController', autospec=True) as controller, \
             mock.patch('bridge_linux.x11.map_atspi_bounds', return_value=(20, 60, 200, 80)) as mapped, \
             mock.patch('bridge_linux.atspi._mouse_click', return_value=True) as click, \
             mock.patch('bridge_linux.navigator.time.sleep'):
            self.assertTrue(adapter._activate('Target'))
        controller.return_value.find_main_window.assert_called_once_with(123, frame_bounds=(0, 0, 800, 600))
        controller.return_value.assert_foreground.assert_called_once()
        mapped.assert_called_once()
        click.assert_called_once_with((20, 60, 200, 80))

    def test_duplicate_rows_never_activate(self):
        adapter = AtspiNavigationAdapter(mock.Mock())
        row = SimpleNamespace(name='Target\npreview')
        with mock.patch.object(adapter, '_rows', return_value=[row, row]), \
             mock.patch('bridge_linux.atspi._mouse_click') as click:
            with self.assertRaises(Exception) as raised:
                adapter._activate('Target')
        self.assertEqual(raised.exception.code, 'search_ambiguous')
        click.assert_not_called()

    def test_same_named_row_moving_to_another_frame_does_not_trigger_click(self):
        client = mock.Mock()
        client.find_application.return_value.get_process_id.return_value = 123
        adapter = AtspiNavigationAdapter(client)
        rows = [SimpleNamespace(path=(i, 1, 0), name='Target', node=object()) for i in (0, 1)]
        frames = [SimpleNamespace(path=(i,), node=object(), role='frame') for i in (0, 1)]
        with mock.patch.object(adapter, '_rows', side_effect=[[rows[0]], [rows[1]]]), \
             mock.patch('bridge_linux.atspi._click_action_index', return_value=None), \
             mock.patch('bridge_linux.atspi._walk', return_value=frames), \
             mock.patch('bridge_linux.login._visible', return_value=True), \
             mock.patch('bridge_linux.atspi._bounds', side_effect=[(0, 0, 800, 600), (900, 0, 800, 600), (910, 30, 100, 40)]), \
             mock.patch('bridge_linux.x11.X11WindowController', autospec=True) as controller, \
             mock.patch('bridge_linux.atspi._mouse_click') as click, \
             mock.patch('bridge_linux.navigator.time.sleep'):
            controller.return_value.activate.return_value.bounds = (0, 0, 800, 600)
            with self.assertRaises(Exception) as error:
                adapter._activate('Target')
        self.assertEqual(error.exception.code, 'session_changed')
        click.assert_not_called()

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

    def test_no_selected_row_still_activates_exact_target(self):
        adapter = FakeAdapter()
        adapter.current = ''
        adapter.selected = ''
        navigator = Navigator(self.catalog, adapter=adapter,
                              control=ControlLease(self.root / 'empty-lease.json'))
        self.assertEqual(navigator.select(self.target.stable_id).title, 'Target')
        self.assertEqual(adapter.searched, ['Target'])

    def test_matching_header_does_not_skip_mismatched_selection(self):
        adapter = FakeAdapter()
        adapter.current = 'Target'
        navigator = Navigator(self.catalog, adapter=adapter,
                              control=ControlLease(self.root / 'mismatch-lease.json'))
        navigator.select(self.target.stable_id)
        self.assertEqual(adapter.searched, ['Target'])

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
