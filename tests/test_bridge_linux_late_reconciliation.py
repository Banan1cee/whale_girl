import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock
from bridge_linux import daemon
from bridge_linux.daemon import reconcile_db_outbox
from bridge_linux.state_store import write_json
from bridge_linux.ui_jobs import UiJobStore

class LateReconciliationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.jobs = UiJobStore(Path(self.temp.name)/"jobs.json", clock=lambda: 100)
        self.baseline = {"cursor": [1,1,1,""], "messageKeys": ["old"]}
        self.job = self.jobs.create(target_id="target", target_title="owner", bubbles=["hello"], baseline=self.baseline, idempotency_key="inbound")
        jid = self.job["id"]
        self.jobs.claim(jid,"worker")
        self.jobs.mark_sending(jid,"worker",submit_method="atspi")
        self.jobs.complete(jid,"worker",status="uncertain",reason="no_matching_new_self_message")
        self.record = {"status":"uncertain","source":"db","targetId":"target","baseline":self.baseline,"reply":{"bubbles":["hello"]}}
        self.row = {"username":"owner","sender_username":"bot","sort_seq":2,"create_time":105,"local_id":2,"msg_id":"new","content":"hello"}
    def reconcile(self, **kw):
        args = dict(msg_id="inbound",target_id="target",username="owner",own_username="bot",rows=[self.row],jobs=self.jobs)
        args.update(kw)
        return reconcile_db_outbox(self.record,**args)
    def test_late_exact_match_and_replay(self):
        self.assertEqual(self.reconcile(),"confirmed")
        self.assertEqual(self.jobs.get(self.job["id"])["status"],"confirmed")
        self.assertEqual(self.reconcile(),"confirmed")
    def test_no_rows_blocks(self):
        self.assertIsNone(self.reconcile(rows=[]))
        self.assertEqual(self.jobs.get(self.job["id"])["status"],"uncertain")
    def test_wrong_sender_blocks(self):
        self.assertIsNone(self.reconcile(rows=[dict(self.row,sender_username="other")]))
    def test_wrong_target_blocks(self):
        self.assertIsNone(self.reconcile(rows=[dict(self.row,username="other")]))
        self.assertIsNone(self.reconcile(target_id="other"))
    def test_old_message_blocks(self):
        self.assertIsNone(self.reconcile(rows=[dict(self.row,msg_id="old",sort_seq=1,create_time=1,local_id=1)]))
    def test_wrong_text_blocks(self):
        self.assertIsNone(self.reconcile(rows=[dict(self.row,content="different")]))
    def test_baseline_disagreement_blocks(self):
        self.record["baseline"] = {"cursor":[0,0,0,""],"messageKeys":[]}
        self.assertIsNone(self.reconcile())
    def test_sticker_only_after_text_confirmation(self):
        self.record["reply"]["sticker"] = {"id":"1","generation":"1","chatUsername":"owner"}
        self.assertEqual(self.reconcile(),"sticker_pending")
    def test_late_wrong_time_blocks(self):
        self.assertIsNone(self.reconcile(rows=[dict(self.row,create_time=300)]))
    def test_already_claimed_evidence_blocks(self):
        self.assertEqual(self.reconcile(),"confirmed")
        another = self.jobs.create(target_id="target", target_title="owner", bubbles=["hello"], baseline=self.baseline, idempotency_key="other")
        jid = another["id"]
        self.jobs.claim(jid,"worker")
        self.jobs.mark_sending(jid,"worker",submit_method="atspi")
        self.jobs.complete(jid,"worker",status="uncertain",reason="timeout")
        self.assertIsNone(self.reconcile(msg_id="other"))
    def test_failed_text_placeholder_blocks(self):
        self.assertIsNone(self.reconcile(rows=[dict(self.row,content="[文本]")]))

    def test_local_clock_thirty_seconds_fast(self):
        self.assertEqual(self.reconcile(rows=[dict(self.row, create_time=70)]), "confirmed")

    def test_local_clock_window_still_bounded(self):
        self.assertIsNone(self.reconcile(rows=[dict(self.row, create_time=39)]))

    def test_missing_target_or_message_identity_cannot_confirm(self):
        for row in (dict(self.row, username=""), dict(self.row, msg_id=""),
                    {k: v for k, v in self.row.items() if k != "username"}):
            with self.subTest(row=row):
                self.assertIsNone(self.reconcile(rows=[row]))
        self.assertEqual(self.jobs.get(self.job["id"])["status"], "uncertain")

    def test_corrupt_baseline_and_timestamp_do_not_escape_the_job(self):
        state = self.jobs._load()
        job = state["jobs"][self.job["id"]]
        for key, value in (("cursor", [None, 1, 1, ""]), ("messageKeys", [["old"]])):
            with self.subTest(key=key):
                job["baseline"] = self.record["baseline"] = dict(self.baseline, **{key: value})
                write_json(self.jobs.path, state)
                self.assertIsNone(self.reconcile())
        job["baseline"] = self.record["baseline"] = self.baseline
        job["submittedAt"] = "broken"
        write_json(self.jobs.path, state)
        self.assertIsNone(self.reconcile())

    def test_partial_submission_cannot_be_completed_by_a_later_manual_message(self):
        state = self.jobs._load()
        job = state["jobs"][self.job["id"]]
        job["bubbles"] = self.record["reply"]["bubbles"] = ["hello", "later"]
        job["submittedBubbles"] = 1
        write_json(self.jobs.path, state)
        later = dict(self.row, content="later", msg_id="later", local_id=3, sort_seq=3)
        self.assertIsNone(self.reconcile(rows=[self.row, later]))


class OutboxPollingTests(unittest.TestCase):
    """Run one daemon poll using only synthetic account, UI, database and kernel inputs."""
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.now = 100
        self.jobs = UiJobStore(self.root / 'jobs.json', clock=lambda: self.now)
        self.account = SimpleNamespace(account='bot_01')
        self.active = [self.account]
        self.config = {}
        self.state, self.outbox = daemon._state_default(), daemon._outbox_default()
        daemon._commit_db_entry(self.state, 'owner', {'sort_seq': 1})
        self.incoming = dict(username='owner', sender_username='owner', type='文本',
                             msg_id='incoming', sort_seq=2, local_id=2, create_time=99, content='question')
        self.reply = dict(self.incoming, sender_username='bot', msg_id='reply', sort_seq=3,
                          create_time=101, local_id=3, content='answer')
        self.key = daemon.put_outbox(self.outbox, source='db', msg_id='incoming', target='Owner',
                                     target_id='target', result={'bubbles': ['answer']})
        self.rows = [self.incoming]
        self.ui, self.nav = mock.Mock(), mock.Mock()
        self.ui.find_application.return_value.get_process_id.return_value = 123
        self.ui.inspect.return_value = {'ok': True, 'sendReady': True}
        self.ui.send_text.return_value = SimpleNamespace(status='sent')

    def poll(self):
        catalog = mock.Mock()
        catalog.resolve_username.return_value = SimpleNamespace(
            stable_id='target', username='owner', title='Owner', chat_type='private', account=self.account.account)
        clock = mock.Mock()
        clock.monotonic.side_effect = range(0, 2000, 30)
        clock.sleep.side_effect = lambda _: setattr(daemon, 'STOP', True)
        keys = {'session/session.db': b'', 'message/message_0.db': b''}
        with mock.patch.multiple(
            daemon, STOP=False, _endpoint=None, signal=mock.Mock(), time=clock,
            check_client_version=mock.Mock(), load_config=lambda: self.config, inbound_token=lambda _: 'fixture',
            wait_for_account=lambda _: (123, self.account), _pid_is_wechat=lambda _: True,
            find_accounts=lambda _: self.active, configured_db_root=mock.Mock(), _active_accounts=lambda *_: self.active,
            sending_enabled=lambda _: True, bridge_ready_file=mock.Mock(), _write_private_json=mock.Mock(),
            bridge_state_file=mock.Mock(), bridge_outbox_file=mock.Mock(),
            load_state=lambda _: self.state, load_outbox=lambda _: self.outbox,
            write_state=mock.Mock(), write_outbox=mock.Mock(), AtspiWechat=lambda: self.ui,
            control_paths=lambda *a, **k: (self.root / 'control', None), ControlLease=mock.Mock(),
            UiJobStore=lambda: self.jobs, scan_process_memory=mock.Mock(), bridge_snapshot_keys=lambda _: keys,
            decrypt_account=lambda *_: self.root, ChatCatalog=mock.Mock(), Navigator=lambda *a, **k: self.nav,
            _heartbeat=mock.Mock(return_value={}), sync_contacts=mock.Mock(), refresh_account=mock.Mock(),
            read_sessions=lambda *a, **k: [{'username': 'owner'}], read_messages=lambda *a, **k: list(self.rows),
            poll_moments=mock.Mock(), process_due_reminders=mock.Mock(return_value=False),
            process_sticker_queue=mock.Mock(return_value=False), _post=mock.Mock(), _get=mock.Mock(),
        ), mock.patch.dict(daemon.os.environ, {}, clear=True):
            daemon.ChatCatalog.from_workdir.return_value = catalog
            self.assertEqual(daemon.run(), 0)
            daemon._post.assert_not_called()

    def test_slow_navigation_uses_submit_time_and_reconciles_without_resending(self):
        self.nav.select.side_effect = lambda _: setattr(self, 'now', 160)
        self.poll()
        self.assertEqual(self.outbox["items"][self.key]["status"], "uncertain")
        self.rows.append(dict(self.reply, create_time=162))
        self.poll()
        self.assertNotIn(self.key, self.outbox["items"])
        self.ui.send_text.assert_called_once()

    def test_same_text_during_navigation_cannot_confirm_a_later_submission(self):
        self.nav.select.side_effect = lambda _: self.rows.append(self.reply)
        self.poll()
        self.poll()
        self.assertEqual(self.jobs.snapshot()["jobs"][0]["status"], "uncertain")
        self.ui.send_text.assert_called_once()

    def test_changed_account_after_navigation_blocks_text(self):
        self.nav.select.side_effect = lambda _: self.active.clear()
        self.poll()
        self.ui.send_text.assert_not_called()
        self.assertEqual(self.outbox["items"][self.key]["status"], "pending")

    def test_other_ui_process_cannot_receive_the_database_reply(self):
        self.ui.find_application.return_value.get_process_id.return_value = 124
        self.poll()
        self.ui.send_text.assert_not_called()
        self.nav.select.assert_not_called()

    def test_reconfigured_account_cannot_confirm_the_previous_accounts_message(self):
        self.poll()
        self.rows.append(self.reply)
        self.config = {"wechat": {"account": "other_02"}}
        self.poll()
        self.assertEqual(self.jobs.snapshot()["jobs"][0]["status"], "uncertain")
        self.ui.send_text.assert_called_once()

    def test_unbound_saved_reply_is_not_adopted_by_current_account(self):
        del self.outbox["items"][self.key]["targetId"]
        self.poll()
        self.ui.send_text.assert_not_called()
        self.assertEqual(self.outbox["items"][self.key]["status"], "uncertain")

    def test_complete_two_bubble_reply_survives_restart_without_resend(self):
        self.outbox["items"][self.key]["reply"]["bubbles"].append("next")
        self.poll()
        self.assertEqual(self.jobs.snapshot()["jobs"][0]["submittedBubbles"], 2)
        self.rows.append(self.reply)
        self.poll()
        self.assertIn(self.key, self.outbox["items"])
        self.rows.append(dict(self.reply, local_id=4, sort_seq=4, msg_id="next", content="next"))
        self.poll()
        self.assertNotIn(self.key, self.outbox["items"])
        self.assertEqual(self.ui.send_text.call_count, 2)

    def test_account_switch_after_first_bubble_never_sends_the_next_one(self):
        self.outbox["items"][self.key]["reply"]["bubbles"].append("next")
        def submit(*args, **kwargs):
            self.active.clear()
            return SimpleNamespace(status='sent')
        self.ui.send_text.side_effect = submit
        self.poll()
        self.ui.send_text.assert_called_once()
        self.assertEqual(self.jobs.snapshot()["jobs"][0]["submittedBubbles"], 1)
        self.assertEqual(self.outbox["items"][self.key]["status"], "uncertain")

    def test_failed_preflight_retry_refreshes_baseline_in_both_stores(self):
        self.nav.select.side_effect = daemon.AtspiBridgeError('session_changed', 'moved')
        self.poll()
        self.nav.select.side_effect = None
        self.rows.append(dict(self.reply, content='another message', msg_id='interim'))
        self.poll()
        self.assertEqual(self.jobs.snapshot()["jobs"][0]["baseline"], self.outbox["items"][self.key]["baseline"])
        self.rows.append(dict(self.reply, local_id=4, sort_seq=4))
        self.poll()
        self.assertNotIn(self.key, self.outbox["items"])
        self.ui.send_text.assert_called_once()
