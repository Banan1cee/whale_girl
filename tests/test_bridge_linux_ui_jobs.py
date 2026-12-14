import tempfile
import unittest
from pathlib import Path

from bridge_linux.ui_jobs import UiJobError, UiJobStore


class Clock:
    def __init__(self):
        self.value = 100.0

    def __call__(self):
        return self.value


class LinuxUiJobTests(unittest.TestCase):
    def test_late_database_confirmation_never_resubmits_uncertain_job(self):
        job = self.store.create(target_id='filehelper', target_title='Target', bubbles=['hello'],
            baseline={'cursor': [1, 1000, 1, 'message_0.db'], 'messageKeys': ['old']},
            idempotency_key='late')
        self.store.claim(job['id'], 'writer')
        self.store.mark_sending(job['id'], 'writer', submit_method='atspi')
        self.store.complete(job['id'], 'writer', status='uncertain', reason='readback_timeout')
        row = {'sort_seq': 2, 'create_time': 1001, 'local_id': 2, 'shard': 'message_0.db',
               'msg_id': 'new', 'sender_username': 'self', 'content': 'hello', 'username': 'filehelper'}
        for rows in ([], [{**row, 'sender_username': 'other'}], [{**row, 'username': 'other'}]):
            result = self.store.reconcile_send(job['id'], target_id='filehelper',
                target_username='filehelper', own_username='self', messages=rows)
            self.assertEqual(result['status'], 'uncertain')
        result = self.store.reconcile_send(job['id'], target_id='filehelper',
            target_username='filehelper', own_username='self', messages=[row])
        self.assertEqual(result['status'], 'confirmed')
        self.assertEqual(result['reason'], 'late_database_confirmation')
        with self.assertRaises(UiJobError):
            self.store.claim(job['id'], 'retry')

    def test_reconciliation_rejects_different_target(self):
        job = self.create()
        with self.assertRaises(UiJobError) as raised:
            self.store.reconcile_send(job['id'], target_id='other', target_username='other',
                                      own_username='self', messages=[])
        self.assertEqual(raised.exception.code, 'job_target_mismatch')

    def test_late_media_confirmation_uses_original_baseline_and_exact_target(self):
        stored_baseline = {'cursor': [1, 1000, 1, 'message_0.db'], 'messageKeys': ['old']}
        job = self.store.create(target_id='filehelper', target_title='Target', bubbles=['media'],
            baseline=stored_baseline, idempotency_key='late-media')
        self.store.claim(job['id'], 'writer', ttl_seconds=300)
        self.store.mark_sending(job['id'], 'writer', submit_method='clipboard')
        self.store.complete(job['id'], 'writer', status='uncertain', reason='readback_timeout',
                            evidence={'status': 'uncertain', 'reason': 'original_timeout'})
        row = {'sort_seq': 2, 'create_time': 1001, 'local_id': 2, 'shard': 'message_0.db',
               'msg_id': 'new-media', 'sender_username': 'self', 'type': '\u56fe\u7247',
               'username': 'filehelper'}
        rejected = [[], [{**row, 'sender_username': 'other'}],
                    [{**row, 'username': 'other'}], [{**row, 'username': ''}],
                    [{key: value for key, value in row.items() if key != 'username'}],
                    [{**row, 'type': '\u8bed\u97f3'}], [{**row, 'msg_id': 'old'}],
                    [{**row, 'sort_seq': 0}]]
        kwargs = dict(target_id='filehelper', target_username='filehelper',
                      own_username='self', kinds=('\u56fe\u7247', '\u52a8\u753b\u8868\u60c5'))
        for rows in rejected:
            with self.subTest(rows=rows):
                result = self.store.reconcile_media_send(job['id'], messages=rows, **kwargs)
                self.assertEqual(result['status'], 'uncertain')
                self.assertEqual(result['evidence']['reason'], 'original_timeout')
                self.assertEqual(result['baseline'], stored_baseline)
        result = self.store.reconcile_media_send(job['id'], messages=[row], **kwargs)
        self.assertEqual(result['status'], 'confirmed')
        self.assertEqual(result['reason'], 'late_database_confirmation')
        self.assertEqual(result['evidence']['matchedMessageIds'], ['new-media'])
        self.assertEqual(result['evidence']['mediaType'], '\u56fe\u7247')
        self.assertEqual(result['baseline'], stored_baseline)
        self.assertEqual(UiJobStore(self.store.path).get(job['id'])['status'], 'confirmed')
        with self.assertRaises(UiJobError):
            self.store.claim(job['id'], 'retry')
        with self.assertRaises(UiJobError) as raised:
            self.store.reconcile_media_send(job['id'], messages=[row], **kwargs)
        self.assertEqual(raised.exception.code, 'job_not_uncertain')

    def test_media_reconciliation_rejects_wrong_target_and_non_uncertain_job(self):
        job = self.create()
        kwargs = dict(target_id='wechat:target', target_username='filehelper',
                      own_username='self', messages=[], kinds=('\u56fe\u7247',))
        with self.assertRaises(UiJobError) as raised:
            self.store.reconcile_media_send(job['id'], **kwargs)
        self.assertEqual(raised.exception.code, 'job_not_uncertain')
        with self.assertRaises(UiJobError) as raised:
            self.store.reconcile_media_send(job['id'], **{**kwargs, 'target_id': 'other'})
        self.assertEqual(raised.exception.code, 'job_target_mismatch')

    def test_media_reconciliation_requires_original_valid_baseline(self):
        for index, stored in enumerate([{}, {'cursor': [1, 2, 3]},
                {'cursor': ['1', 2, 3, 'message_0.db'], 'messageKeys': []},
                {'cursor': [1, 2, 3, 'message_0.db'], 'messageKeys': 'old'}]):
            with self.subTest(baseline=stored):
                job = self.store.create(target_id='filehelper', target_title='Target',
                    bubbles=['media'], baseline=stored, idempotency_key='invalid-media-' + str(index))
                self.store.claim(job['id'], 'writer', ttl_seconds=300)
                self.store.mark_sending(job['id'], 'writer', submit_method='clipboard')
                self.store.complete(job['id'], 'writer', status='uncertain', reason='timeout')
                with self.assertRaises(UiJobError) as raised:
                    self.store.reconcile_media_send(job['id'], target_id='filehelper',
                        target_username='filehelper', own_username='self', messages=[], kinds=('\u56fe\u7247',))
                self.assertEqual(raised.exception.code, 'job_baseline_invalid')

    def test_different_jobs_cannot_claim_the_same_editor_concurrently(self):
        first, second = self.create('first'), self.create('second')
        self.store.claim(first['id'], 'writer-a')
        with self.assertRaises(UiJobError) as raised:
            self.store.claim(second['id'], 'writer-b')
        self.assertEqual(raised.exception.code, 'ui_writer_busy')

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="whale-linux-ui-jobs-"))
        self.clock = Clock()
        self.store = UiJobStore(self.root / "jobs.json", clock=self.clock)

    def create(self, key="idem-1"):
        return self.store.create(
            target_id="wechat:target",
            target_title="Target",
            bubbles=["hello"],
            baseline={"cursor": [1, 2, 3, "message_0.db"]},
            idempotency_key=key,
        )

    def test_idempotent_job_creation(self):
        first = self.create()
        second = self.create()
        self.assertEqual(first["id"], second["id"])
        self.assertEqual(len(self.store.snapshot()["jobs"]), 1)

    def test_pending_and_expired_claims_never_double_write(self):
        job = self.create()
        self.store.claim(job["id"], "writer-a", ttl_seconds=10)
        self.clock.value += 11
        snapshot = self.store.snapshot()
        self.assertEqual(snapshot["jobs"][0]["status"], "pending")
        claimed = self.store.claim(job["id"], "writer-b", ttl_seconds=10)
        self.assertEqual(claimed["owner"], "writer-b")

    def test_expired_sending_becomes_uncertain_and_cannot_retry(self):
        job = self.create()
        self.store.claim(job["id"], "writer", ttl_seconds=10)
        self.store.mark_sending(job["id"], "writer", submit_method="atspi")
        self.clock.value += 11
        snapshot = self.store.snapshot()
        self.assertEqual(snapshot["jobs"][0]["status"], "uncertain")
        with self.assertRaises(UiJobError) as raised:
            self.store.claim(job["id"], "writer", ttl_seconds=10)
        self.assertEqual(raised.exception.code, "job_uncertain")

    def test_pause_blocks_all_new_claims(self):
        job = self.create()
        self.store.pause("manual_control")
        with self.assertRaises(UiJobError) as raised:
            self.store.claim(job["id"], "writer")
        self.assertEqual(raised.exception.code, "ui_paused")
        self.store.resume()
        self.assertEqual(self.store.claim(job["id"], "writer")["status"], "claimed")


if __name__ == "__main__":
    unittest.main()
