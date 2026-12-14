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
