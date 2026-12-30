import tempfile
import unittest
from pathlib import Path
from bridge_linux.daemon import reconcile_db_outbox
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
